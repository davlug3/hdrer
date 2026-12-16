import AVFoundation
import UIKit

private let proCameraID = "hdrer/pro-camera"

final class ProCameraFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    init(_ messenger: FlutterBinaryMessenger) { self.messenger = messenger; super.init() }
    static func install(_ registry: FlutterPluginRegistry) {
        guard let registrar = registry.registrar(forPlugin: "HDRerProCamera") else { return }
        registrar.register(ProCameraFactory(registrar.messenger()), withId: proCameraID)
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

private final class ProCameraView: NSObject, FlutterPlatformView, AVCapturePhotoCaptureDelegate {
    private let finder: Finder
    private let channel: FlutterMethodChannel
    private let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "hdrer.camera")
    private var camera: AVCaptureDevice?
    private var raw: OSType?
    private var closed = false
    private var completion: FlutterResult?
    private var folder: URL?
    private var files: [String] = []
    private var expected = 0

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
            case "start":
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    self.queue.async {
                        if granted { self.start(result) }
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
        if session.isRunning { session.stopRunning() }
    }
    private func start(_ reply: @escaping FlutterResult) {
        guard !closed, camera == nil,
              let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            error(reply, "Rear camera unavailable."); return
        }
        session.sessionPreset = .photo
        session.addInput(input)
        guard session.canAddOutput(output) else { error(reply, "Photo output unavailable."); return }
        session.addOutput(output)
        let format = device.activeFormat
        if #available(iOS 16.0, *) {
            if let largest = format.supportedMaxPhotoDimensions.max(by: {
                Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
            }) { output.maxPhotoDimensions = largest }
        }
        session.startRunning()
        guard session.isRunning, device.isExposureModeSupported(.custom),
              let pixel = output.availableRawPhotoPixelFormatTypes.first(where: {
                  AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
              }), output.maxBracketedCapturePhotoCount >= 2 else {
            stop()
            error(reply, "Manual Bayer RAW capture unavailable. You can still import files."); return
        }
        camera = device
        raw = pixel
        DispatchQueue.main.async { self.finder.setNeedsLayout() }
        let values: [String: Any] = [
            "minIso": Int(ceil(format.minISO)), "maxIso": Int(floor(format.maxISO)),
            "minNs": Int64(ceil(format.minExposureDuration.seconds * 1e9)),
            "maxNs": Int64(floor(format.maxExposureDuration.seconds * 1e9)),
            "maxFrames": min(7, output.maxBracketedCapturePhotoCount),
            "focus": device.isLockingFocusWithCustomLensPositionSupported,
            "camera": device.localizedName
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
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if call.method == "adjust" {
                device.setExposureModeCustom(duration: duration(ns), iso: iso, completionHandler: nil)
                if let pos = args["focus"] as? NSNumber, device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: min(1, max(0, pos.floatValue)), completionHandler: nil)
                } else if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                reply(nil)
                return
            }
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        } catch { self.error(reply, error.localizedDescription); return }
        guard let times = args["times"] as? [NSNumber], times.count >= 2,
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
        let bracket: [AVCaptureBracketedStillImageSettings] = times.map {
            AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                exposureDuration: duration($0.int64Value), iso: iso)
        }
        let settings = AVCapturePhotoBracketSettings(rawPixelFormatType: pixel,
            processedFormat: nil, bracketedSettings: bracket)
        if #available(iOS 16.0, *) {
            settings.maxPhotoDimensions = output.maxPhotoDimensions
        }
        if let conn = output.connection(with: .video), conn.isVideoOrientationSupported {
            conn.videoOrientation = rotation
        }
        completion = reply
        expected = times.count
        folder = target
        output.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        queue.async {
            guard let reply = self.completion, let dest = self.folder else { return }
            guard error == nil, photo.isRawPhoto, let data = photo.fileDataRepresentation() else {
                self.completion = nil
                self.error(reply, error?.localizedDescription ?? "Missing Bayer RAW exposure.")
                return
            }
            let url = dest.appendingPathComponent("frame-\(self.files.count + 1).dng")
            do {
                try data.write(to: url, options: .withoutOverwriting)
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
