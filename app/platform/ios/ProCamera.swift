import AVFoundation
import CoreMedia
import CoreMotion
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
    private var writtenURLs: [URL] = []
    private var usedSlots = Set<Int>()
    private var usedResolvedIDs = Set<Int64>()
    private var expected = 0
    private var captureFormat = "dng"
    private var automaticExposure = false
    private var requestedZoom: CGFloat = 1
    private var requestedOis = false
    private var lensStabilizationSupported = false
    private var lensStabilizationEnabled = false
    private struct PlannedFrame {
        let durationNs: Int64
        let iso: Float
        let biasing: Float
        let bracketEv: Double?
    }
    private var plannedFrames: [PlannedFrame] = []

    // Gyroscope ring in seconds/rad-s (CoreMotion hardware timestamps), exposed
    // per capture as nanosecond samples on the same uptime clock as photo.timestamp.
    private let motion = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "hdrer.camera.gyro"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()
    private let gyroLock = NSLock()
    private var gyroTimes = [Double](repeating: 0, count: 4096)
    private var gyroRates = [Double](repeating: 0, count: 4096 * 3)
    private var gyroHead = 0
    private var gyroZeroSec: Double = -1
    private var tapPoint: CGPoint?
    private var gyroCount = 0
    private var gyroRunning = false
    private func maxZoom(_ device: AVCaptureDevice) -> CGFloat {
        guard captureFormat == "jpg", device.minAvailableVideoZoomFactor <= 1 else { return 1 }
        return max(1, min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor))
    }
    private func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
            mediaType: .video, position: .back).devices
    }

    private func startGyro() {
        guard motion.isGyroAvailable, !gyroRunning else { return }
        gyroRunning = true
        motion.gyroUpdateInterval = 1.0 / 200.0
        motion.startGyroUpdates(to: motionQueue) { [weak self] data, _ in
            guard let self = self, let data = data else { return }
            let t = data.timestamp
            let rate = data.rotationRate
            self.gyroLock.lock()
            self.gyroTimes[self.gyroHead] = t
            self.gyroRates[self.gyroHead * 3] = rate.x
            self.gyroRates[self.gyroHead * 3 + 1] = rate.y
            self.gyroRates[self.gyroHead * 3 + 2] = rate.z
            self.gyroHead = (self.gyroHead + 1) % self.gyroTimes.count
            if self.gyroCount < self.gyroTimes.count { self.gyroCount += 1 }
            self.gyroLock.unlock()
        }
    }

    private func stopGyro() {
        guard gyroRunning else { return }
        gyroRunning = false
        motion.stopGyroUpdates()
    }

    private func gyroWindow(startNs: Int64, endNs: Int64) -> [String: Any] {
        var samples: [[Any]] = []
        gyroLock.lock()
        let capacity = gyroTimes.count
        let oldest = (gyroHead - gyroCount + capacity) % capacity
        for i in 0..<gyroCount {
            let idx = (oldest + i) % capacity
            let tNs = Int64((gyroTimes[idx] * 1_000_000_000.0).rounded())
            if tNs >= startNs && tNs <= endNs {
                if samples.count >= 512 { break }
                samples.append([tNs, gyroRates[idx * 3], gyroRates[idx * 3 + 1], gyroRates[idx * 3 + 2]])
            }
        }
        gyroLock.unlock()
        return [
            "available": motion.isGyroAvailable && gyroRunning,
            "source": "core-motion-gyro",
            "windowStartNs": startNs,
            "windowEndNs": endNs,
            "samples": samples
        ]
    }

    private func latestGyroSec() -> Double {
        gyroLock.lock()
        defer { gyroLock.unlock() }
        if gyroCount == 0 { return 0 }
        let capacity = gyroTimes.count
        return gyroTimes[(gyroHead - 1 + capacity) % capacity]
    }

    private func gyroPose() -> [String: Any] {
        guard motion.isGyroAvailable else {
            return ["available": false, "yawDeg": 0.0, "pitchDeg": 0.0, "rollDeg": 0.0]
        }
        var qw = 1.0, qx = 0.0, qy = 0.0, qz = 0.0
        let zero = gyroZeroSec
        gyroLock.lock()
        if gyroCount > 0 && zero >= 0 {
            let capacity = gyroTimes.count
            let oldest = (gyroHead - gyroCount + capacity) % capacity
            var prev = zero
            for i in 0..<gyroCount {
                let idx = (oldest + i) % capacity
                let t = gyroTimes[idx]
                if t < zero { continue }
                let dt = min(max(t - prev, 0), 0.1)
                prev = t
                if dt <= 0 { continue }
                let wx = gyroRates[idx * 3], wy = gyroRates[idx * 3 + 1], wz = gyroRates[idx * 3 + 2]
                let norm = sqrt(wx * wx + wy * wy + wz * wz)
                if norm < 1e-12 { continue }
                let half = norm * dt / 2
                let scale = sin(half) / norm
                let dx = wx * scale, dy = wy * scale, dz = wz * scale, dw = cos(half)
                let nqx = qw * dx + qx * dw + qy * dz - qz * dy
                let nqy = qw * dy - qx * dz + qy * dw + qz * dx
                let nqz = qw * dz + qx * dy - qy * dx + qz * dw
                let nqw = qw * dw - qx * dx - qy * dy - qz * dz
                let len = sqrt(nqw * nqw + nqx * nqx + nqy * nqy + nqz * nqz)
                if len < 1e-12 { continue }
                qw = nqw / len; qx = nqx / len; qy = nqy / len; qz = nqz / len
            }
        }
        gyroLock.unlock()
        let yaw = atan2(2.0 * (qw * qz + qx * qy), 1.0 - 2.0 * (qy * qy + qz * qz))
        let pitch = asin(min(1.0, max(-1.0, 2.0 * (qw * qy - qz * qx))))
        let roll = atan2(2.0 * (qw * qx + qy * qz), 1.0 - 2.0 * (qx * qx + qy * qy))
        let rad2deg = 180.0 / Double.pi
        return ["available": true, "yawDeg": yaw * rad2deg,
                "pitchDeg": pitch * rad2deg, "rollDeg": roll * rad2deg]
    }

    private func jsonSafe(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict { out[key] = jsonSafe(item) }
            return out
        }
        if let dict = value as? [AnyHashable: Any] {
            var out: [String: Any] = [:]
            for (key, item) in dict { out[String(describing: key)] = jsonSafe(item) }
            return out
        }
        if let array = value as? [Any] { return array.map { jsonSafe($0) } }
        if let data = value as? Data {
            return ["bytes": data.count, "base64": data.base64EncodedString()]
        }
        if let number = value as? NSNumber {
            let d = number.doubleValue
            return d.isFinite ? number : String(describing: d)
        }
        if let string = value as? String { return string }
        if value is NSNull { return NSNull() }
        if let date = value as? Date {
            let formatter = ISO8601DateFormatter()
            return formatter.string(from: date)
        }
        return String(describing: value)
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
            case "aeSnapshot":
                self.queue.async {
                    guard let device = self.camera else {
                        self.error(result, "Camera unavailable."); return
                    }
                    result([
                        "exposureNs": Int64(device.exposureDuration.seconds * 1_000_000_000.0),
                        "iso": Int(device.iso.rounded()),
                        "converged": device.exposureMode == .continuousAutoExposure && !device.isAdjustingExposure,
                    ])
                }
            case "gyroReset":
                self.gyroZeroSec = self.latestGyroSec()
                result(nil)
            case "gyro":
                result(self.gyroPose())
            case "close":
                self.queue.async { self.stop(); result(nil) }
            default: result(FlutterMethodNotImplemented)
            }
        }
    }
    func view() -> UIView { finder }
    deinit {
        channel.setMethodCallHandler(nil)
        motion.stopGyroUpdates()
        let active = session
        queue.async { if active.isRunning { active.stopRunning() } }
    }
    private func error(_ reply: FlutterResult, _ text: String) {
        reply(FlutterError(code: "camera", message: text, details: nil))
    }
    private func stop() {
        closed = true
        stopGyro()
        if let reply = completion {
            completion = nil
            cleanupCaptureFiles()
            error(reply, "Capture interrupted.")
        }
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
        startGyro()
        lensStabilizationSupported = output.isLensStabilizationDuringBracketedCaptureSupported
        camera = device
        raw = captureFormat == "dng" ? pixel : 0
        DispatchQueue.main.async { self.finder.setNeedsLayout() }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let values: [String: Any] = [
            "schemaVersion": 1,
            "sidecarSchema": 2,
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
            "focusBracket": false,
            "rawBurst": pixel != nil && output.maxBracketedCapturePhotoCount >= 2,
            "zeroShutterLag": false,
            "tapMetering": device.isFocusPointOfInterestSupported,
            "ois": lensStabilizationSupported,
            "gyro": motion.isGyroAvailable,
            "rollingShutterSkewNs": NSNull(),
            "maxZoom": Double(maxZoom(device)),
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
        // AVFoundation has no true Av/Tv split: priority modes degrade to
        // continuous AE with the requested bias (documented limitation).
        let modeArg = args["exposureMode"] as? String ?? "manual"
        let automatic = (args["autoExposure"] as? Bool ?? false) ||
            modeArg == "auto" || modeArg == "av" || modeArg == "tv"
        let biasIndex = (args["evIndex"] as? NSNumber)?.intValue ?? 0
        let bias = Float(biasIndex) / 10
        let wantOis = args["ois"] as? Bool ?? false
        guard (!automatic || device.isExposureModeSupported(.continuousAutoExposure)),
              bias >= device.minExposureTargetBias, bias <= device.maxExposureTargetBias,
              automatic || bias == 0 else { error(reply, "Invalid automatic exposure configuration."); return }
        guard !wantOis || lensStabilizationSupported else {
            error(reply, "Optical stabilization is unavailable for this capture format."); return
        }
        let kelvin = (args["kelvin"] as? NSNumber)?.floatValue
        let tint = (args["tint"] as? NSNumber)?.floatValue ?? 0
        let wbLock = args["awbLock"] as? Bool ?? false
        let torch = args["torch"] as? Bool ?? false
        let zoom = CGFloat((args["zoom"] as? NSNumber)?.doubleValue ?? 1)
        guard zoom.isFinite, zoom >= 1, zoom <= maxZoom(device),
              args["focusPositions"] == nil else {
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
            } else if call.method == "capture", (args["afMode"] as? String) == "afs",
                      device.isFocusModeSupported(.autoFocus) {
                device.focusMode = .autoFocus
            } else if call.method == "capture", device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            }
            // Tap metering: point-of-interest is in device coordinates with
            // a bottom-left origin, hence the Y flip from UIKit top-left.
            if let tapX = args["tapX"] as? NSNumber, let tapY = args["tapY"] as? NSNumber,
               (0...1).contains(tapX.floatValue), (0...1).contains(tapY.floatValue) {
                let point = CGPoint(x: CGFloat(tapX.floatValue), y: 1 - CGFloat(tapY.floatValue))
                tapPoint = point
                if args["focus"] == nil, device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }
                if automatic, device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                }
            } else if automatic, device.isExposurePointOfInterestSupported,
                      ((args["metering"] as? String) == "center" || (args["metering"] as? String) == "spot") {
                // No dedicated metering-size API on iOS: center/spot both
                // point metering at frame center (spot size is HAL-chosen).
                device.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5)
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
        let evs = (args["bracketEv"] as? [NSNumber])?.map { $0.doubleValue }
        guard evs == nil || (evs!.count == times.count && evs!.allSatisfy { $0.isFinite }) else {
            error(reply, "Bracket EV count mismatch."); return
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
        if wantOis && automatic {
            error(reply, "Optical stabilization requires a manual exposure bracket; automatic exposure captures cannot enable it.")
            return
        }
        var stabilizationEnabled = false
        if wantOis, let bracketSettings = settings as? AVCapturePhotoBracketSettings {
            // Only enable lens stabilization when the caller requested it and
            // the active format supports it (validated above).
            bracketSettings.isLensStabilizationEnabled = true
            stabilizationEnabled = bracketSettings.isLensStabilizationEnabled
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
        requestedOis = wantOis
        lensStabilizationEnabled = stabilizationEnabled
        plannedFrames = times.enumerated().map { index, value in
            PlannedFrame(durationNs: value.int64Value, iso: isos[index], biasing: bias,
                         bracketEv: evs?[index] ?? (times.count > 1 ? log2(Double(value.int64Value) / Double(times[0].int64Value)) : nil))
        }
        files.removeAll()
        writtenURLs.removeAll()
        usedSlots.removeAll()
        usedResolvedIDs.removeAll()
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

    private func cleanupCaptureFiles() {
        let fm = FileManager.default
        for url in writtenURLs {
            try? fm.removeItem(at: url)
            try? fm.removeItem(at: url.deletingPathExtension().appendingPathExtension("json"))
        }
        writtenURLs.removeAll()
        files.removeAll()
        usedSlots.removeAll()
        usedResolvedIDs.removeAll()
    }

    private func writeDurableAtomic(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else {
            throw NSError(domain: "HDRer", code: 17,
                          userInfo: [NSLocalizedDescriptionKey: "Capture already exists; refusing to overwrite."])
        }
        let part = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: part) }
        try data.write(to: part, options: [])
        let handle = try FileHandle(forWritingTo: part)
        try handle.synchronize()
        try handle.close()
        guard !fm.fileExists(atPath: url.path) else {
            throw NSError(domain: "HDRer", code: 17,
                          userInfo: [NSLocalizedDescriptionKey: "Capture already exists; refusing to overwrite."])
        }
        try fm.moveItem(at: part, to: url)
    }

    private func slotIndex(for photo: AVCapturePhoto) -> Int? {
        if expected <= 1 { return usedSlots.contains(0) ? nil : 0 }
        let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any]
        var actualSeconds: Double?
        if let t = exif?[kCGImagePropertyExifExposureTime as String] as? NSNumber, t.doubleValue > 0 {
            actualSeconds = t.doubleValue
        }
        var actualIso: Float?
        if let arr = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = arr.first {
            actualIso = first.floatValue
        }
        var candidates: [(Int, Double)] = []
        if candidates.isEmpty, let seconds = actualSeconds {
            for (i, plan) in plannedFrames.enumerated() where !usedSlots.contains(i) {
                let dt = abs(Double(plan.durationNs) / 1e9 - seconds)
                let isoPenalty = actualIso.map { Double(abs(plan.iso - $0)) * 1e-6 } ?? 0
                candidates.append((i, dt + isoPenalty))
            }
        }
        let best: (Int, Double)? = candidates.min(by: { $0.1 < $1.1 }) ??
            plannedFrames.indices.first(where: { !usedSlots.contains($0) }).map { ($0, 0.0) }
        return best?.0
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        queue.async {
            guard let reply = self.completion, let dest = self.folder else { return }
            guard error == nil, photo.isRawPhoto == (self.captureFormat == "dng"),
                  let data = photo.fileDataRepresentation(), !data.isEmpty else {
                self.completion = nil
                self.cleanupCaptureFiles()
                self.error(reply, error?.localizedDescription ?? "Missing requested photo output.")
                return
            }
            let resolvedID = photo.resolvedSettings.uniqueID
            guard !self.usedResolvedIDs.contains(resolvedID) else {
                self.completion = nil
                self.cleanupCaptureFiles()
                self.error(reply, "Duplicate resolved photo identifier in bracket.")
                return
            }
            guard let slot = self.slotIndex(for: photo) else {
                self.completion = nil
                self.cleanupCaptureFiles()
                self.error(reply, "Could not map bracket photo to a deterministic slot.")
                return
            }
            self.usedResolvedIDs.insert(resolvedID)
            self.usedSlots.insert(slot)
            let url = dest.appendingPathComponent("frame-\(slot + 1).\(self.captureFormat)")
            do {
                try self.writeDurableAtomic(data, to: url)
                self.writtenURLs.append(url)
                let plan: PlannedFrame? = self.plannedFrames.indices.contains(slot) ? self.plannedFrames[slot] : nil
                let timestampNs: Int64? = photo.timestamp.isValid && photo.timestamp.seconds.isFinite
                    ? Int64((photo.timestamp.seconds * 1_000_000_000.0).rounded()) : nil
                let skewNs: Int64 = 0
                let gyroStart = (timestampNs ?? 0) - 5_000_000
                let gyroEnd = (timestampNs ?? 0) + skewNs + 5_000_000
                var resolved: [String: Any] = [
                    "uniqueID": Int(photo.resolvedSettings.uniqueID),
                    "expectedPhotoCount": photo.resolvedSettings.expectedPhotoCount
                ]
                if #available(iOS 16.0, *) {
                    resolved["width"] = Int(photo.resolvedSettings.photoDimensions.width)
                    resolved["height"] = Int(photo.resolvedSettings.photoDimensions.height)
                }
                let bracketsJson: [[String: Any]] = self.plannedFrames.map { planned in
                    ["type": self.automaticExposure ? "auto" : "manual",
                     "exposureSeconds": Double(planned.durationNs) / 1e9,
                     "iso": Double(planned.iso),
                     "exposureTargetBias": Double(planned.biasing)]
                }
                var record: [String: Any] = [
                    "schema": 2,
                    "file": url.lastPathComponent,
                    "format": self.captureFormat,
                    "bracketIndex": slot,
                    "bracketEv": plan?.bracketEv.map { $0 as Any } ?? NSNull(),
                    "plannedExposureSeconds": plan.map { Double($0.durationNs) / 1e9 as Any } ?? NSNull(),
                    "plannedIso": plan.map { Double($0.iso) as Any } ?? NSNull(),
                    "automaticExposure": self.automaticExposure,
                    "requestedZoom": Double(self.requestedZoom),
                    "requestedOis": self.requestedOis,
                    "lensStabilizationSupported": self.lensStabilizationSupported,
                    "lensStabilizationEnabled": self.lensStabilizationEnabled,
                    "isRawPhoto": photo.isRawPhoto,
                    "sensorTimestampNs": timestampNs.map { $0 as Any } ?? NSNull(),
                    "photoTimestampSeconds": (photo.timestamp.isValid ? photo.timestamp.seconds as Any : NSNull()),
                    "rollingShutterSkewNs": NSNull(),
                    "tapPoint": self.tapPoint.map { ["x": Double($0.x), "y": Double($0.y)] as Any } ?? NSNull(),
                    "resolvedSettings": resolved,
                    "bracketedSettings": bracketsJson,
                    "gyro": self.gyroWindow(startNs: gyroStart, endNs: gyroEnd)
                ]
                if let device = self.camera {
                    record["cameraId"] = device.uniqueID
                    record["deviceZoomAtCompletion"] = Double(device.videoZoomFactor)
                    record["focusLensPosition"] = Double(device.lensPosition)
                    record["actualWhiteBalanceGains"] = [
                        Double(device.deviceWhiteBalanceGains.redGain),
                        Double(device.deviceWhiteBalanceGains.greenGain),
                        Double(device.deviceWhiteBalanceGains.blueGain)
                    ]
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
                    if let focal = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber {
                        record["focalLength35mm"] = focal
                    }
                }
                if let dng = photo.metadata[kCGImagePropertyDNGDictionary as String] as? [String: Any] {
                    record["dng"] = self.jsonSafe(dng)
                }
                let metaURL = url.deletingPathExtension().appendingPathExtension("json")
                let meta = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
                try self.writeDurableAtomic(meta, to: metaURL)
                self.files.append(url.path)
            } catch {
                self.completion = nil
                self.cleanupCaptureFiles()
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
            else {
                self.cleanupCaptureFiles()
                self.error(reply, error?.localizedDescription ?? "Incomplete RAW sequence.")
            }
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
