import AVFoundation
import Darwin
import UIKit
import ImageIO

private let proCameraID = "hdrer/pro-camera"

final class ProCameraFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    init(_ messenger: FlutterBinaryMessenger) { self.messenger = messenger; super.init() }
    static func install(_ registry: FlutterPluginRegistry) {
        guard let registrar = registry.registrar(forPlugin: "HDRerProCamera") else { return }
        let resources = FlutterMethodChannel(name: "hdrer/resources", binaryMessenger: registrar.messenger())
        resources.setMethodCallHandler { call, reply in
            guard call.method == "sample" else { reply(FlutterMethodNotImplemented); return }
            var sample: [String: Any] = ["totalRam": ProcessInfo.processInfo.physicalMemory]
            var usage = rusage()
            if getrusage(RUSAGE_SELF, &usage) == 0 {
                let userMs = Int64(usage.ru_utime.tv_sec)*1000 + Int64(usage.ru_utime.tv_usec)/1000
                let systemMs = Int64(usage.ru_stime.tv_sec)*1000 + Int64(usage.ru_stime.tv_usec)/1000
                sample["cpuMs"] = userMs + systemMs
            }
            if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
               let values = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]) {
                if let free = values.volumeAvailableCapacity { sample["freeBytes"] = free }
                if let total = values.volumeTotalCapacity { sample["totalBytes"] = total }
            }
            reply(sample)
        }
        registrar.register(ProCameraFactory(registrar.messenger()), withId: proCameraID)
        registrar.register(ProVideoFactory(registrar.messenger()), withId: "hdrer/pro-video")
        registrar.register(VideoReviewFactory(registrar.messenger()), withId: "hdrer/video-review")
    }
    func create(withFrame frame: CGRect, viewIdentifier id: Int64,
                arguments args: Any?) -> FlutterPlatformView {
        ProCameraView(frame, FlutterMethodChannel(name: "\(proCameraID)/\(id)", binaryMessenger: messenger))
    }
}

private final class Finder: UIView {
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
        if let conn = preview.connection, conn.isVideoOrientationSupported {
            conn.videoOrientation = rotation
        }
    }
}

private final class ProCameraView: NSObject, FlutterPlatformView, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let finder: Finder
    private let channel: FlutterMethodChannel
    private let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let analysisOutput = AVCaptureVideoDataOutput()
    private let analysisQueue = DispatchQueue(label: "hdrer.camera.analysis", qos: .userInitiated)
    private let analysisLock = NSLock()
    private var analysisStats: [String: Any] = [:]
    private var analysisEnabled = false
    private let queue = DispatchQueue(label: "hdrer.camera")
    private var camera: AVCaptureDevice?
    private var raw: OSType?
    private var closed = false
    private var completion: FlutterResult?
    private var folder: URL?
    private var files: [String] = []
    private var expected = 0
    private var captureFormat = "dng"
    private var automaticExposure = false
    private var requestedZoom: CGFloat = 1
    private func maxZoom(_ device: AVCaptureDevice) -> CGFloat {
        guard captureFormat == "jpg", device.minAvailableVideoZoomFactor <= 1 else { return 1 }
        return max(1, min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor))
    }
    private func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back).devices
    }

    init(_ frame: CGRect, _ channel: FlutterMethodChannel) {
        finder = Finder(frame: frame)
        self.channel = channel
        super.init()
        finder.preview.videoGravity = .resizeAspect
        finder.preview.session = session
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else {
                result(FlutterError(code: "closed", message: "Camera closed", details: nil))
                return
            }
            let rotation = self.finder.rotation
            switch call.method {
            case "monitor": result(previewMonitorTelemetry().merging(self.analysisTelemetry()) { _, new in new })
            case "cameras":
                let format = (call.arguments as? [String: Any])?["format"] as? String ?? "dng"
                self.queue.async {
                    guard self.camera == nil, ["dng", "jpg"].contains(format) else {
                        self.error(result, "Unsupported format."); return
                    }
                    self.captureFormat = format
                    result(self.cameras().filter { $0.isExposureModeSupported(.custom) }.map { device in
                        let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
                        let rates = device.activeFormat.videoSupportedFrameRateRanges
                        let type = device.deviceType.rawValue
                        let lensLabel: String
                        switch device.deviceType {
                        case .builtInUltraWideCamera: lensLabel = "Ultra-wide"
                        case .builtInTelephotoCamera: lensLabel = "Telephoto"
                        case .builtInWideAngleCamera: lensLabel = "Wide"
                        default: lensLabel = device.localizedName
                        }
                        return [
                            "id": device.uniqueID,
                            "label": "\(lensLabel) · \(device.localizedName)",
                            "facing": "back",
                            "deviceType": type,
                            "constituentDevices": device.constituentDevices.map { $0.uniqueID },
                            "aperture": Double(device.lensAperture),
                            "minimumFocusDiopters": Double(device.minimumFocusDistance),
                            "minIso": Double(device.activeFormat.minISO),
                            "maxIso": Double(device.activeFormat.maxISO),
                            "minExposureSeconds": device.activeFormat.minExposureDuration.seconds,
                            "maxExposureSeconds": device.activeFormat.maxExposureDuration.seconds,
                            "activeWidth": Int(dimensions.width),
                            "activeHeight": Int(dimensions.height),
                            "minFrameRate": rates.map { $0.minFrameRate }.min() ?? 0,
                            "maxFrameRate": rates.map { $0.maxFrameRate }.max() ?? 0,
                            "supportsCustomWhiteBalance": device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                            "supportsTorch": device.hasTorch
                        ] as [String : Any]
                    })
                }
            case "start":
                let selected = (call.arguments as? [String: Any])?["cameraId"] as? String
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    self.queue.async {
                        if granted { self.start(selected, result) }
                        else { self.error(result, "Camera permission denied. Enable it in Settings.") }
                    }
                }
            case "adjust", "capture":
                self.queue.async {
                    self.configure(call, rotation, result)
                }
            case "close":
                self.queue.async { self.stop(); result(nil) }
            default: result(FlutterMethodNotImplemented)
            }
        }
    }
    func view() -> UIView { finder }
    deinit {
        channel.setMethodCallHandler(nil)
        let active = session
        queue.async { if active.isRunning { active.stopRunning() } }
    }
    private func error(_ reply: FlutterResult, _ text: String) {
        reply(FlutterError(code: "camera", message: text, details: nil))
    }
    private func stop() {
        closed = true
        if let reply = completion { completion = nil; error(reply, "Capture interrupted.") }
        analysisOutput.setSampleBufferDelegate(nil, queue: nil)
        if session.isRunning { session.stopRunning() }
    }
    private func start(_ selected: String?, _ reply: @escaping FlutterResult) {
        guard !closed, camera == nil,
              let device = (selected == nil ? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) : cameras().first(where: { $0.uniqueID == selected })),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            error(reply, "Rear camera unavailable."); return
        }
        session.sessionPreset = .photo
        session.addInput(input)
        guard session.canAddOutput(output) else { error(reply, "Photo output unavailable."); return }
        session.addOutput(output)
        let format = device.activeFormat
        // Ask AVFoundation to add a low-latency YUV analysis output to this
        // exact still-capture session. Keep photo capture available if the
        // device rejects the additional stream.
        analysisOutput.alwaysDiscardsLateVideoFrames = true
        analysisOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        if session.canAddOutput(analysisOutput) {
            session.addOutput(analysisOutput)
            analysisOutput.setSampleBufferDelegate(self, queue: analysisQueue)
            analysisEnabled = true
        } else {
            analysisEnabled = false
        }
        if #available(iOS 16.0, *) {
            if let largest = format.supportedMaxPhotoDimensions.max(by: {
                Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
            }) { output.maxPhotoDimensions = largest }
        }
        session.startRunning()
        let pixel = output.availableRawPhotoPixelFormatTypes.first(where: {
            AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
        })
        guard session.isRunning, device.isExposureModeSupported(.custom),
              (captureFormat == "dng" ? pixel != nil : output.availablePhotoCodecTypes.contains(.jpeg)),
              output.maxBracketedCapturePhotoCount >= 1 else {
            stop()
            error(reply, "Selected lens cannot capture the requested manual format. You can still import files."); return
        }
        camera = device
        raw = captureFormat == "dng" ? pixel : 0
        DispatchQueue.main.async { self.finder.setNeedsLayout() }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let values: [String: Any] = [
            "schemaVersion": 1,
            "platform": "ios",
            "captureFormat": captureFormat,
            "session": [
                "kind": captureFormat == "dng" ? "still-raw" : "still-jpeg",
                "previewWidth": Int(dimensions.width),
                "previewHeight": Int(dimensions.height),
                "captureWidth": Int(dimensions.width),
                "captureHeight": Int(dimensions.height),
                "maxFrames": min(7, output.maxBracketedCapturePhotoCount),
                "analysis": [
                    "enabled": analysisEnabled,
                    "width": analysisEnabled ? Int(dimensions.width) : 0,
                    "height": analysisEnabled ? Int(dimensions.height) : 0
                ]
            ],
            "minIso": Int(ceil(format.minISO)), "maxIso": Int(floor(format.maxISO)),
            "minNs": Int64(ceil(format.minExposureDuration.seconds * 1e9)),
            "maxNs": Int64(floor(format.maxExposureDuration.seconds * 1e9)),
            "maxFrames": min(7, output.maxBracketedCapturePhotoCount),
            "focus": device.isLockingFocusWithCustomLensPositionSupported,
            "focusBracket": false, "ois": false, "maxZoom": Double(maxZoom(device)),
            "camera": device.localizedName,
            "autoExposure": device.isExposureModeSupported(.continuousAutoExposure),
            "evMin": Int(ceil(device.minExposureTargetBias * 10)),
            "evMax": Int(floor(device.maxExposureTargetBias * 10)),
            "evStep": 0.1,
            "awbModes": [1],
            "awbLock": device.isWhiteBalanceModeSupported(.locked),
            "kelvin": device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
            "apertures": [device.lensAperture],
            "torch": device.hasTorch && device.isTorchModeSupported(.on)
        ]
        reply(values)
    }

    private func configure(_ call: FlutterMethodCall, _ rotation: AVCaptureVideoOrientation,
                           _ reply: @escaping FlutterResult) {
        guard !closed, let device = camera, let pixel = raw, completion == nil,
              let args = call.arguments as? [String: Any],
              let iso = (args["iso"] as? NSNumber)?.floatValue,
              let ns = (args["ns"] as? NSNumber)?.int64Value,
              iso >= device.activeFormat.minISO, iso <= device.activeFormat.maxISO else {
            error(reply, "Camera settings unavailable."); return
        }
        func duration(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 1_000_000_000) }
        func valid(_ value: Int64) -> Bool {
            duration(value) >= device.activeFormat.minExposureDuration &&
            duration(value) <= device.activeFormat.maxExposureDuration
        }
        guard valid(ns) else { error(reply, "Invalid exposure."); return }
        let automatic = args["autoExposure"] as? Bool ?? false
        let bias = Float((args["evIndex"] as? NSNumber)?.intValue ?? 0) / 10
        guard (!automatic || device.isExposureModeSupported(.continuousAutoExposure)),
              bias >= device.minExposureTargetBias, bias <= device.maxExposureTargetBias,
              automatic || bias == 0 else { error(reply, "Invalid automatic exposure configuration."); return }
        let kelvin = (args["kelvin"] as? NSNumber)?.floatValue
        let tint = (args["tint"] as? NSNumber)?.floatValue ?? 0
        let wbLock = args["awbLock"] as? Bool ?? false
        let torch = args["torch"] as? Bool ?? false
        let zoom = CGFloat((args["zoom"] as? NSNumber)?.doubleValue ?? 1)
        guard zoom.isFinite, zoom >= 1, zoom <= maxZoom(device),
              args["focusPositions"] == nil, args["ois"] as? Bool != true else {
            error(reply, "Requested zoom, focus bracket or OIS setting is unsupported."); return
        }
        guard !torch || (device.hasTorch && device.isTorchAvailable && device.isTorchModeSupported(.on)),
              !wbLock || device.isWhiteBalanceModeSupported(.locked) else {
            error(reply, "Requested lock or torch is unavailable."); return
        }
        var gains: AVCaptureDevice.WhiteBalanceGains?
        if let temp = kelvin {
            guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
                  temp.isFinite, tint.isFinite, (2500...10000).contains(temp), (-100...100).contains(tint) else {
                error(reply, "Unsupported manual white balance."); return
            }
            let g = device.deviceWhiteBalanceGains(for: .init(temperature: temp, tint: tint))
            guard [g.redGain, g.greenGain, g.blueGain].allSatisfy({ $0.isFinite && $0 >= 1 && $0 <= device.maxWhiteBalanceGain }) else {
                error(reply, "Temperature/tint is outside the camera's gain range."); return
            }
            gains = g
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            guard zoom >= device.minAvailableVideoZoomFactor, zoom <= device.maxAvailableVideoZoomFactor else {
                error(reply, "Zoom is outside the active camera configuration."); return
            }
            device.videoZoomFactor = zoom
            if automatic {
                device.exposureMode = .continuousAutoExposure
                device.setExposureTargetBias(bias, completionHandler: nil)
            } else {
                device.setExposureModeCustom(duration: duration(ns), iso: iso, completionHandler: nil)
            }
            if let pos = args["focus"] as? NSNumber {
                guard device.isLockingFocusWithCustomLensPositionSupported,
                      (0...1).contains(pos.floatValue) else { error(reply, "Invalid manual focus."); return }
                device.setFocusModeLocked(lensPosition: pos.floatValue, completionHandler: nil)
            } else if call.method == "adjust", device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            } else if call.method == "capture", device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            }
            if let g = gains {
                device.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            } else if (wbLock || call.method == "capture") && device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
            } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if device.hasTorch && device.isTorchModeSupported(.off) {
                device.torchMode = torch ? .on : .off
            }
            if call.method == "adjust" { reply(nil); return }
        } catch { self.error(reply, error.localizedDescription); return }
        guard let times = args["times"] as? [NSNumber], times.count >= 1, (!automatic || times.count == 1),
              (times.count == 1 || gains != nil || device.isWhiteBalanceModeSupported(.locked)),
              times.count <= output.maxBracketedCapturePhotoCount,
              times.allSatisfy({ valid($0.int64Value) }),
              let path = args["directory"] as? String,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { error(reply, "Unsupported exposure sequence."); return }
        let target = URL(fileURLWithPath: path, isDirectory: true)
        guard target.deletingLastPathComponent().resolvingSymlinksInPath().path ==
              documents.appendingPathComponent("captures").resolvingSymlinksInPath().path else {
            error(reply, "Invalid capture folder."); return
        }
        let isos = (args["isos"] as? [NSNumber])?.map { $0.floatValue } ?? Array(repeating: iso, count: times.count)
        guard isos.count == times.count,
              isos.allSatisfy({ $0 >= device.activeFormat.minISO && $0 <= device.activeFormat.maxISO }) else {
            error(reply, "ISO sequence outside camera range."); return
        }
        let settings: AVCapturePhotoSettings
        if automatic {
            settings = captureFormat == "dng" ? AVCapturePhotoSettings(rawPixelFormatType: pixel) : AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else {
            let bracket: [AVCaptureBracketedStillImageSettings] = zip(times, isos).map { pair in
                AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                    exposureDuration: duration(pair.0.int64Value), iso: pair.1)
            }
            settings = AVCapturePhotoBracketSettings(rawPixelFormatType: pixel,
                processedFormat: captureFormat == "dng" ? nil : [AVVideoCodecKey: AVVideoCodecType.jpeg], bracketedSettings: bracket)
        }
        if #available(iOS 16.0, *) {
            settings.maxPhotoDimensions = output.maxPhotoDimensions
        }
        if let conn = output.connection(with: .video), conn.isVideoOrientationSupported {
            conn.videoOrientation = rotation
        }
        completion = reply
        expected = times.count
        automaticExposure = automatic
        requestedZoom = zoom
        files.removeAll()
        folder = target
        output.capturePhoto(with: settings, delegate: self)
    }

    private func analysisTelemetry() -> [String: Any] {
        analysisLock.lock()
        defer { analysisLock.unlock() }
        return ["analysisStream": [
            "enabled": analysisEnabled,
            "width": analysisStats["width"] ?? 0,
            "height": analysisStats["height"] ?? 0,
            "meanLuma": analysisStats["meanLuma"] ?? 0,
            "lumaHistogram": analysisStats["lumaHistogram"] ?? [Int](repeating: 0, count: 16)
        ]]
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === analysisOutput,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, width / 128)
        let stepY = max(1, height / 96)
        var histogram = [Int](repeating: 0, count: 16)
        var total = 0
        var count = 0
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let value = Int(bytes[y * stride + x])
                histogram[min(15, value / 16)] += 1
                total += value
                count += 1
                x += stepX
            }
            y += stepY
        }
        analysisLock.lock()
        analysisStats = [
            "width": width, "height": height,
            "meanLuma": count == 0 ? 0 : Double(total) / Double(count),
            "lumaHistogram": histogram
        ]
        analysisLock.unlock()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        queue.async {
            guard let reply = self.completion, let dest = self.folder else { return }
            guard error == nil, photo.isRawPhoto == (self.captureFormat == "dng"), let data = photo.fileDataRepresentation(), !data.isEmpty else {
                self.completion = nil
                self.error(reply, error?.localizedDescription ?? "Missing requested photo output.")
                return
            }
            let url = dest.appendingPathComponent("frame-\(self.files.count + 1).\(self.captureFormat)")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                var record: [String: Any] = [
                    "schema": 1, "file": url.lastPathComponent,
                    "automaticExposure": self.automaticExposure,
                    "requestedZoom": Double(self.requestedZoom)
                ]
                if let device = self.camera {
                    record["cameraId"] = device.uniqueID
                    record["deviceZoomAtCompletion"] = Double(device.videoZoomFactor)
                }
                if let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                    if let exposure = exif[kCGImagePropertyExifExposureTime as String] as? NSNumber {
                        record["actualExposureSeconds"] = exposure
                    }
                    if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber] {
                        record["actualIsoRatings"] = iso
                    }
                    if let aperture = exif[kCGImagePropertyExifFNumber as String] as? NSNumber {
                        record["actualAperture"] = aperture
                    }
                    if let timestamp = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String {
                        record["dateTimeOriginal"] = timestamp
                    }
                }
                let meta = try JSONSerialization.data(withJSONObject: record)
                try meta.write(to: url.deletingPathExtension().appendingPathExtension("json"), options: .withoutOverwriting)
                self.files.append(url.path)
            } catch {
                self.completion = nil
                self.error(reply, error.localizedDescription)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        queue.async {
            guard let reply = self.completion else { return }
            self.completion = nil
            if error == nil && self.files.count == self.expected { reply(self.files) }
            else { self.error(reply, error?.localizedDescription ?? "Incomplete RAW sequence.") }
        }
    }
}

/// Preview telemetry only. Do not attach an analysis stream to a still/movie session
/// until that exact capture combination has been verified on hardware.
func previewMonitorTelemetry() -> [String: Any] {
    var result: [String: Any] = [
        "scopeAvailable": false,
        "reason": "Live pixel scopes require a verified iOS analysis-stream configuration."
    ]
    let device = UIDevice.current
    let prior = device.isBatteryMonitoringEnabled
    device.isBatteryMonitoringEnabled = true
    let level = device.batteryLevel
    if level >= 0 && level <= 1 { result["batteryPercent"] = Int((level*100).rounded()) }
    device.isBatteryMonitoringEnabled = prior
    let thermal: String
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: thermal = "Nominal"
    case .fair: thermal = "Fair"
    case .serious: thermal = "Serious"
    case .critical: thermal = "Critical"
    @unknown default: thermal = "Unknown"
    }
    result["thermal"] = thermal
    if let docs = FileManager.default.urls(for: .documentDirectory,in:.userDomainMask).first,
       let bytes = try? docs.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
        result["storageBytes"] = bytes
    }
    return result
}
