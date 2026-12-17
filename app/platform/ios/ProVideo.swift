import AVFoundation
import UIKit
import CoreMedia
import CoreVideo

private let proVideoID = "hdrer/pro-video"

final class ProVideoFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    init(_ messenger: FlutterBinaryMessenger) { self.messenger = messenger; super.init() }
    func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments args: Any?) -> FlutterPlatformView {
        ProVideoView(frame, FlutterMethodChannel(name: "\(proVideoID)/\(id)", binaryMessenger: messenger))
    }
}

private final class VideoFinder: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var rotation: AVCaptureVideoOrientation {
        switch window?.windowScene?.interfaceOrientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .portraitUpsideDown
        default: return .portrait
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let conn = preview.connection, conn.isVideoOrientationSupported { conn.videoOrientation = rotation }
    }
}

private final class ProVideoView: NSObject, FlutterPlatformView, AVCaptureFileOutputRecordingDelegate {
    private struct Profile {
        let id: String
        let device: AVCaptureDevice
        let format: AVCaptureDevice.Format
        let width: Int
        let height: Int
        let fps: Int
        var map: [String: Any] {
            ["id": id, "camera": device.localizedName,
             "label": "\(device.localizedName) · \(width)×\(height) · \(fps) fps",
             "width": width, "height": height, "fps": fps,
             "audio": true, "stabilization": false, "container": "mov"]
        }
    }
    private let finder: VideoFinder
    private let channel: FlutterMethodChannel
    private let session = AVCaptureSession()
    private let movie = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "hdrer.video")
    private var profiles: [Profile] = []
    private var selected: Profile?
    private var startReply: FlutterResult?
    private var stopReply: FlutterResult?
    private var closed = false
    private var started = false
    private var target: URL?
    private var audioInput: AVCaptureDeviceInput?
    private var audio = false
    private var codec: AVVideoCodecType?
    private var stabilize = false
    private var manualIso: Float?
    private var manualNs: Int64?

    init(_ frame: CGRect, _ channel: FlutterMethodChannel) {
        finder = VideoFinder(frame: frame)
        self.channel = channel
        super.init()
        finder.preview.videoGravity = .resizeAspect
        finder.preview.session = session
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let self = self else { reply(FlutterError(code: "closed", message: "Video camera closed.", details: nil)); return }
            let args = call.arguments as? [String: Any] ?? [:]
            let rotation = self.finder.rotation
            switch call.method {
            case "monitor": reply(previewMonitorTelemetry())
            case "profiles":
                self.queue.async {
                    self.profiles = self.discover()
                    reply(self.profiles.map { $0.map })
                }
            case "open":
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    self.queue.async {
                        if granted { self.open(args["id"] as? String, reply) }
                        else { self.error(reply, "Camera permission denied.") }
                    }
                }
            case "start":
                let wantsAudio = args["audio"] as? Bool ?? false
                if wantsAudio {
                    AVCaptureDevice.requestAccess(for: .audio) { granted in
                        self.queue.async {
                            if granted { self.record(args, rotation, reply) }
                            else { self.error(reply, "Microphone permission denied; recording not started.") }
                        }
                    }
                } else { self.queue.async { self.record(args, rotation, reply) } }
            case "stop":
                self.queue.async {
                    guard self.started, self.movie.isRecording, self.stopReply == nil else {
                        self.error(reply, "Not recording."); return
                    }
                    self.stopReply = reply
                    self.movie.stopRecording()
                }
            case "adjust":
                self.queue.async { self.adjust(args, reply) }
            case "metrics":
                self.queue.async {
                    var values: [String: Any] = [:]
                    if let folder = self.target?.deletingLastPathComponent(),
                       let bytes = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
                        values["storageBytes"] = bytes
                    }
                    if self.started, self.audio, let channels = self.movie.connection(with: .audio)?.audioChannels,
                       let level = channels.map({ $0.averagePowerLevel }).max(), level.isFinite {
                        values["audioLevel"] = level
                        values["audioKind"] = "db"
                    }
                    reply(values)
                }
            case "close":
                self.queue.async { self.close(); reply(nil) }
            default: reply(FlutterMethodNotImplemented)
            }
        }
    }

    func view() -> UIView { finder }
    deinit {
        channel.setMethodCallHandler(nil)
        let active = session
        queue.async { if active.isRunning { active.stopRunning() } }
    }
    private func error(_ reply: FlutterResult, _ message: String) {
        reply(FlutterError(code: "video", message: message, details: nil))
    }
    private func discover() -> [Profile] {
        var result: [Profile] = []
        let cameras = AVCaptureDevice.DiscoverySession(deviceTypes: [
            .builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera
        ], mediaType: .video, position: .back).devices
        for device in cameras {
            for (i, format) in device.formats.enumerated() {
                let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                // Explicit SDR-compatible 8-bit camera formats only in this increment.
                guard subtype == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
                      subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                      format.supportedColorSpaces.contains(.sRGB) else { continue }
                let dim = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                guard dim.width >= 640, dim.height >= 480 else { continue }
                for fps in [24, 25, 30, 50, 60, 120, 240] {
                    guard format.videoSupportedFrameRateRanges.contains(where: {
                        $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps)
                    }) else { continue }
                    if result.contains(where: { $0.device.uniqueID == device.uniqueID &&
                        $0.width == Int(dim.width) && $0.height == Int(dim.height) && $0.fps == fps }) { continue }
                    result.append(Profile(id: "\(device.uniqueID):\(i):\(fps)", device: device,
                        format: format, width: Int(dim.width), height: Int(dim.height), fps: fps))
                }
            }
        }
        return result.sorted {
            let a = $0.width*$0.height, b = $1.width*$1.height
            return a == b ? $0.fps > $1.fps : a > b
        }
    }
    private func open(_ id: String?, _ reply: @escaping FlutterResult) {
        guard !closed, selected == nil, let p = profiles.first(where: { $0.id == id }),
              let input = try? AVCaptureDeviceInput(device: p.device), session.canAddInput(input) else {
            error(reply, "Invalid or unavailable video profile."); return
        }
        session.beginConfiguration()
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        session.sessionPreset = .inputPriority
        session.addInput(input)
        guard session.canAddOutput(movie) else {
            session.commitConfiguration(); error(reply, "Movie output unavailable."); return
        }
        session.addOutput(movie)
        do {
            try p.device.lockForConfiguration()
            p.device.activeFormat = p.format
            let duration = CMTime(value: 1, timescale: CMTimeScale(p.fps))
            p.device.activeVideoMinFrameDuration = duration
            p.device.activeVideoMaxFrameDuration = duration
            p.device.activeColorSpace = .sRGB
            p.device.automaticallyAdjustsVideoHDREnabled = false
            if p.format.isVideoHDRSupported { p.device.isVideoHDREnabled = false }
            if p.device.isFocusModeSupported(.continuousAutoFocus) { p.device.focusMode = .continuousAutoFocus }
            if p.device.isExposureModeSupported(.continuousAutoExposure) { p.device.exposureMode = .continuousAutoExposure }
            p.device.unlockForConfiguration()
        } catch {
            session.commitConfiguration(); self.error(reply, error.localizedDescription); return
        }
        session.commitConfiguration()
        session.startRunning()
        guard session.isRunning, p.device.activeFormat == p.format,
              let connection = movie.connection(with: .video) else {
            close(); error(reply, "Requested format could not be activated."); return
        }
        let codecs = movie.availableVideoCodecTypes.filter { $0 == .h264 || $0 == .hevc ||
            $0 == .proRes422 || $0 == .proRes422HQ || $0 == .proRes422LT || $0 == .proRes422Proxy }
        guard !codecs.isEmpty, movie.supportedOutputSettingsKeys(for: connection).contains(AVVideoCodecKey) else {
            close(); error(reply, "No supported movie codec for the chosen format."); return
        }
        selected = p
        var result = p.map
        result["codecs"] = codecs.map { $0.rawValue }
        result["stabilization"] = connection.isVideoStabilizationSupported
        for (key, value) in manualLimits(p) { result[key] = value }
        DispatchQueue.main.async { self.finder.setNeedsLayout() }
        reply(result)
    }

    private func manualLimits(_ p: Profile) -> [String: Any] {
        guard p.device.isExposureModeSupported(.custom),
              p.device.isExposureModeSupported(.continuousAutoExposure) else { return [:] }
        let minimum = p.format.minExposureDuration.seconds
        let maximum = p.format.maxExposureDuration.seconds
        guard minimum.isFinite, maximum.isFinite, minimum > 0, maximum < Double(Int64.max)/1e9 else { return [:] }
        let minNs = Int64(ceil(minimum*1e9))
        let maxNs = min(Int64(floor(maximum*1e9)), 1_000_000_000/Int64(p.fps))
        let minISO = Int(ceil(p.format.minISO)), maxISO = Int(floor(p.format.maxISO))
        guard minNs > 0, maxNs >= minNs, minISO > 0, maxISO >= minISO else { return [:] }
        return ["minIso":minISO,"maxIso":maxISO,"minNs":minNs,"maxNs":maxNs]
    }
    private func adjust(_ args: [String: Any], _ reply: @escaping FlutterResult) {
        guard !closed, let p = selected, !movie.isRecording, startReply == nil else {
            error(reply,"Video exposure unavailable."); return
        }
        let iso = (args["iso"] as? NSNumber)?.floatValue
        let time = (args["ns"] as? NSNumber)?.int64Value
        guard (iso == nil) == (time == nil) else { error(reply,"Specify both ISO and exposure."); return }
        do {
            try p.device.lockForConfiguration()
            defer { p.device.unlockForConfiguration() }
            if let iso = iso, let ns = time {
                let duration = CMTime(value:ns,timescale:1_000_000_000)
                guard p.device.isExposureModeSupported(.custom), iso >= p.format.minISO, iso <= p.format.maxISO,
                      duration >= p.format.minExposureDuration, duration <= p.format.maxExposureDuration,
                      ns <= 1_000_000_000/Int64(p.fps) else { error(reply,"Exposure exceeds video frame budget."); return }
                p.device.setExposureModeCustom(duration:duration,iso:iso,completionHandler:nil)
            } else {
                guard p.device.isExposureModeSupported(.continuousAutoExposure) else { error(reply,"Automatic exposure unavailable."); return }
                p.device.exposureMode = .continuousAutoExposure
            }
            manualIso = iso; manualNs = time
            reply(nil)
        } catch { self.error(reply,error.localizedDescription) }
    }

    private func record(_ args: [String: Any], _ rotation: AVCaptureVideoOrientation, _ reply: @escaping FlutterResult) {
        guard !closed, let p = selected, session.isRunning, !movie.isRecording, startReply == nil,
              let rawCodec = args["codec"] as? String,
              let path = args["path"] as? String,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            error(reply, "Recording configuration unavailable."); return
        }
        let requested = AVVideoCodecType(rawValue: rawCodec)
        let wantsAudio = args["audio"] as? Bool ?? false
        let wantsStabilize = args["stabilization"] as? Bool ?? false
        let file = URL(fileURLWithPath: path)
        let folder = file.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = documents.appendingPathComponent("videos").resolvingSymlinksInPath()
        guard file.lastPathComponent == "video.mov", folder.lastPathComponent.hasPrefix("clip-"),
              folder.deletingLastPathComponent().path == root.path,
              !FileManager.default.fileExists(atPath: file.path) else { error(reply, "Invalid video destination."); return }
        let partial = folder.appendingPathComponent("recording.part.mov")
        guard !FileManager.default.fileExists(atPath: partial.path) else { error(reply, "Recording exists."); return }

        if wantsAudio && audioInput == nil {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                  let microphone = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: microphone) else {
                error(reply, "Microphone unavailable."); return
            }
            session.beginConfiguration()
            guard session.canAddInput(input) else {
                session.commitConfiguration(); error(reply, "Audio and video session combination unsupported."); return
            }
            session.addInput(input); audioInput = input
            session.commitConfiguration()
        } else if !wantsAudio, let input = audioInput {
            session.beginConfiguration()
            session.removeInput(input); audioInput = nil
            session.commitConfiguration()
        }
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(p.fps))
        guard p.device.activeFormat == p.format,
              p.device.activeVideoMinFrameDuration == frameDuration,
              p.device.activeVideoMaxFrameDuration == frameDuration,
              let conn = movie.connection(with: .video),
              movie.availableVideoCodecTypes.contains(requested),
              movie.supportedOutputSettingsKeys(for: conn).contains(AVVideoCodecKey),
              !wantsStabilize || conn.isVideoStabilizationSupported else {
            error(reply, "Selected codec, format, audio or stabilization combination is unsupported."); return
        }
        // Only the requested codec is passed; no unadvertised encoder tuning.
        movie.setOutputSettings([AVVideoCodecKey: requested], for: conn)
        if conn.isVideoOrientationSupported { conn.videoOrientation = rotation }
        if conn.isVideoStabilizationSupported { conn.preferredVideoStabilizationMode = wantsStabilize ? .standard : .off }
        target = file
        codec = requested
        audio = wantsAudio
        stabilize = wantsStabilize
        startReply = reply
        movie.startRecording(to: partial, recordingDelegate: self)
    }

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        queue.async {
            self.started = true
            self.startReply?(nil); self.startReply = nil
            if self.closed { self.movie.stopRecording() }
        }
    }

    private func inspect(_ url: URL, _ p: Profile, _ codec: AVVideoCodecType) throws -> [String: Any] {
        let asset = AVURLAsset(url: url)
        guard let video = asset.tracks(withMediaType: .video).first,
              let rawDescription = video.formatDescriptions.first else {
            throw NSError(domain: "HDRer", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track."])
        }
        // AVAssetTrack provides CMFormatDescription objects in this array.
        // Check the CF type before casting; Swift rejects conditional CF downcasts.
        guard CFGetTypeID(rawDescription as CFTypeRef) == CMFormatDescriptionGetTypeID() else {
            throw NSError(domain: "HDRer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid video format description."])
        }
        let desc = rawDescription as! CMFormatDescription
        let format = CMFormatDescriptionGetMediaSubType(desc)
        let fourcc = String(bytes: [UInt8((format >> 24) & 255), UInt8((format >> 16) & 255),
            UInt8((format >> 8) & 255), UInt8(format & 255)], encoding: .ascii) ?? ""
        let dim = CMVideoFormatDescriptionGetDimensions(desc)
        let hasAudio = !asset.tracks(withMediaType: .audio).isEmpty
        let sizeMatches = (Int(dim.width) == p.width && Int(dim.height) == p.height) ||
                          (Int(dim.height) == p.width && Int(dim.width) == p.height)
        let codecMatches = fourcc == codec.rawValue || (codec == .hevc && fourcc == "hev1")
        guard sizeMatches, codecMatches, hasAudio == audio, asset.duration.seconds.isFinite,
              asset.duration.seconds > 0 else {
            throw NSError(domain: "HDRer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Recorded size, codec or audio differs from selection. Original retained."])
        }
        return ["schema": 1, "codec": fourcc, "width": Int(dim.width), "height": Int(dim.height),
            "requestedFps": p.fps, "reportedFps": video.nominalFrameRate, "audio": hasAudio,
            "durationSeconds": asset.duration.seconds, "camera": p.device.uniqueID,
            "stabilizationRequested": stabilize, "estimatedBitrate": video.estimatedDataRate,
            "requestedIso": manualIso.map { $0 as Any } ?? NSNull(),
            "requestedExposureNs": manualNs.map { $0 as Any } ?? NSNull()]
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        queue.async {
            let reply = self.stopReply ?? self.startReply
            self.stopReply = nil; self.startReply = nil; self.started = false
            do {
                if let failure = error as NSError?, failure.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool != true { throw failure }
                guard let p = self.selected, let codec = self.codec, let target = self.target else {
                    throw NSError(domain: "HDRer", code: 3, userInfo: [NSLocalizedDescriptionKey: "No active recording."])
                }
                let info = try self.inspect(url,p,codec)
                try FileManager.default.moveItem(at: url, to: target)
                let json = try JSONSerialization.data(withJSONObject: info)
                try json.write(to: target.deletingPathExtension().appendingPathExtension("json"), options: .withoutOverwriting)
                if let reply = reply { reply(target.path) }
                else { DispatchQueue.main.async { self.channel.invokeMethod("failed", arguments: "Recording ended; verified original saved.") } }
            } catch {
                if let reply = reply { self.error(reply, error.localizedDescription) }
                else { DispatchQueue.main.async { self.channel.invokeMethod("failed", arguments: error.localizedDescription) } }
            }
            self.target = nil
            if self.closed && self.session.isRunning { self.session.stopRunning() }
        }
    }

    private func close() {
        if closed { return }
        closed = true
        if movie.isRecording { movie.stopRecording() }
        else if startReply == nil && session.isRunning { session.stopRunning() }
    }
}

final class VideoReviewFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    init(_ messenger: FlutterBinaryMessenger) { self.messenger = messenger; super.init() }
    func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments args: Any?) -> FlutterPlatformView {
        VideoReviewView(frame, FlutterMethodChannel(name: "hdrer/video-review/\(id)", binaryMessenger: messenger))
    }
}
private final class PlayerSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
private final class VideoReviewView: NSObject, FlutterPlatformView {
    private let surface: PlayerSurface
    private let channel: FlutterMethodChannel
    private var player: AVPlayer?
    private var closed = false
    init(_ frame: CGRect, _ channel: FlutterMethodChannel) {
        surface = PlayerSurface(frame: frame)
        self.channel = channel
        super.init()
        surface.playerLayer.videoGravity = .resizeAspect
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let self = self else { reply(FlutterError(code:"closed",message:"Review closed.",details:nil)); return }
            switch call.method {
            case "open":
                guard !self.closed, self.player == nil,
                      let args = call.arguments as? [String: Any], let path = args["path"] as? String,
                      let docs = FileManager.default.urls(for: .documentDirectory,in:.userDomainMask).first else {
                    self.error(reply,"Invalid review."); return
                }
                let file = URL(fileURLWithPath:path).resolvingSymlinksInPath()
                let folder = file.deletingLastPathComponent()
                guard folder.lastPathComponent.hasPrefix("clip-"),
                      folder.deletingLastPathComponent().path == docs.appendingPathComponent("videos").resolvingSymlinksInPath().path,
                      ["mp4","mov"].contains(file.pathExtension),
                      FileManager.default.fileExists(atPath:file.path) else {
                    self.error(reply,"Invalid app-owned clip."); return
                }
                let asset = AVURLAsset(url:file)
                asset.loadValuesAsynchronously(forKeys:["playable","duration"]) {
                    DispatchQueue.main.async {
                        guard !self.closed, asset.isPlayable, asset.duration.seconds.isFinite, asset.duration.seconds > 0 else {
                            self.error(reply,"Clip cannot be played."); return
                        }
                        let player = AVPlayer(playerItem: AVPlayerItem(asset:asset))
                        self.player = player
                        self.surface.playerLayer.player = player
                        reply(nil)
                    }
                }
            case "state":
                if let p = self.player {
                    if let failure = p.currentItem?.error { self.error(reply,failure.localizedDescription); return }
                    let duration = p.currentItem?.duration.seconds ?? 0
                    let position = p.currentTime().seconds
                    reply(["duration": duration.isFinite ? max(0,Int64(duration*1000)) : 0,
                           "position": position.isFinite ? max(0,Int64(position*1000)) : 0,
                           "playing": p.rate > 0])
                } else { self.error(reply,"No active player.") }
            case "play": self.player?.play(); reply(nil)
            case "pause": self.player?.pause(); reply(nil)
            case "seek":
                let ms = ((call.arguments as? [String: Any])?["position"] as? NSNumber)?.int64Value ?? 0
                self.player?.seek(to: CMTime(value:max(0,ms),timescale:1000)); reply(nil)
            case "close": self.close(); reply(nil)
            default: reply(FlutterMethodNotImplemented)
            }
        }
    }
    func view() -> UIView { surface }
    private func error(_ reply: FlutterResult,_ message: String) {
        reply(FlutterError(code:"review",message:message,details:nil))
    }
    private func close() {
        closed = true
        player?.pause()
        surface.playerLayer.player = nil
        player = nil
    }
    deinit { player?.pause(); channel.setMethodCallHandler(nil) }
}
