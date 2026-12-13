import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

// MARK: - Value types exchanged between the UI controller and the session core

struct CameraCapabilities: Sendable {
    var lenses: [CameraLensOption]
    var supportsVariableAperture: Bool
    var apertureStops: [Float]
    var defaultAperture: Float
    var shutterStops: [Double]
    var minISO: Float
    var maxISO: Float
    var proRAWAvailable: Bool
    var maxPhotoMegapixels: Double
    var supportsFocusTracking: Bool
}

struct CameraTelemetry: Sendable, Equatable {
    var aperture: Float
    var shutterSeconds: Double
    var iso: Float
    var kelvin: Int
    var ev100: Double
}

struct ExposureRequest: Sendable {
    var mode: ExposureControlMode
    var aperture: Float
    var shutterSeconds: Double
    var iso: Float
    var biasEV: Float
}

struct CapturedPhotoPayload: Sendable {
    let data: Data
    let isRAW: Bool
}

/// Owns every AVFoundation object and runs all session/device work on a private serial queue.
/// Focused purely on low-latency 60 FPS live preview + 12/24/48 MP ProRAW/HEIC still capture,
/// focal lengths **13 / 24 / 28 / 35 / 48 / 120mm**, iOS 27 physical variable aperture,
/// iOS 18+ hardware Camera Control sliders/pickers, and Portrait/Horizontal rotation.
final class CameraSessionCore: NSObject, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.filmic.camera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "com.filmic.camera.video", qos: .userInteractive)
    private let metadataQueue = DispatchQueue(label: "com.filmic.camera.metadata", qos: .utility)

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()

    // Queue-confined state
    private var currentInput: AVCaptureDeviceInput?
    private var currentDevice: AVCaptureDevice?
    private var isConfigured = false
    private var currentLens: CameraLensOption = .mm24
    private var currentRotationAngle: CGFloat = 90
    private var desiredMaxPhotoMP: Int = 24
    private var telemetryTimer: DispatchSourceTimer?
    private var lastTelemetry: CameraTelemetry?
    private var inFlightCaptures: [Int64: PhotoCaptureProcessor] = [:]
    private var lastFaceEmit: CFAbsoluteTime = 0
    private var hadTrackedSubject: Bool = false

    // Hardware Camera Control state (iOS 18+)
    private var recipeTitles: [String] = []
    private var currentRecipeIndex: Int = 0
    private var currentGlowIndex: Int = 1 // Subtle
    private var currentApertureStops: [Float] = []
    private var filmControlRef: AnyObject?
    private var apertureControlRef: AnyObject?
    private var glowControlRef: AnyObject?

    // Callbacks (set once before `start`; invoked on background queues)
    var onFrame: (@Sendable (CVPixelBuffer) -> Void)?
    var onCapabilities: (@Sendable (CameraCapabilities) -> Void)?
    var onTelemetry: (@Sendable (CameraTelemetry) -> Void)?
    var onFaces: (@Sendable ([CGRect]) -> Void)?
    var onTrackedSubject: (@Sendable (CGRect?) -> Void)?
    var onRunningChanged: (@Sendable (Bool) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    // Hardware Camera Control callbacks
    var onControlRecipeSelected: (@Sendable (Int) -> Void)?
    var onControlApertureSelected: (@Sendable (Float?) -> Void)? // nil = Auto
    var onControlGlowSelected: (@Sendable (Int) -> Void)?
    var onControlExposureBiasChanged: (@Sendable (Float) -> Void)?
    var onControlFullscreenChanged: (@Sendable (Bool) -> Void)?

    // MARK: Lifecycle

    func configureRecipeList(_ shortNames: [String], selectedIndex: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.recipeTitles = shortNames
            self.currentRecipeIndex = selectedIndex
            if self.isConfigured, let device = self.currentDevice {
                self.session.beginConfiguration()
                self.installHardwareControls(for: device)
                self.session.commitConfiguration()
            }
        }
    }

    func syncHardwareControlSelection(recipeIndex: Int? = nil, glowIndex: Int? = nil, apertureStop: Float? = nil, isAutoAperture: Bool? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            if let recipeIndex {
                self.currentRecipeIndex = recipeIndex
                if #available(iOS 18.0, *), let picker = self.filmControlRef as? AVCaptureIndexPicker,
                   recipeIndex >= 0 && recipeIndex < picker.numberOfIndexes {
                    picker.selectedIndex = recipeIndex
                }
            }
            if let glowIndex {
                self.currentGlowIndex = glowIndex
                if #available(iOS 18.0, *), let picker = self.glowControlRef as? AVCaptureIndexPicker,
                   glowIndex >= 0 && glowIndex < picker.numberOfIndexes {
                    picker.selectedIndex = glowIndex
                }
            }
            if #available(iOS 18.0, *), let picker = self.apertureControlRef as? AVCaptureIndexPicker {
                if isAutoAperture == true {
                    picker.selectedIndex = 0
                } else if let f = apertureStop,
                          let idx = self.currentApertureStops.firstIndex(where: { abs($0 - f) < 0.05 }) {
                    let targetIdx = idx + 1 // index 0 is "Auto"
                    if targetIdx < picker.numberOfIndexes {
                        picker.selectedIndex = targetIdx
                    }
                }
            }
        }
    }

    func start(initialLens: CameraLensOption, initialRotationAngle: CGFloat) {
        queue.async { [weak self] in
            guard let self else { return }
            self.currentRotationAngle = initialRotationAngle
            if !self.isConfigured {
                self.currentLens = initialLens
                self.configureSession()
            } else {
                self.applyRotationAngleOnQueue(initialRotationAngle)
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            self.startTelemetryTimer()
            self.onRunningChanged?(self.session.isRunning)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.telemetryTimer?.cancel()
            self.telemetryTimer = nil
            if self.session.isRunning {
                self.session.stopRunning()
            }
            self.onRunningChanged?(false)
        }
    }

    func updateVideoRotationAngle(_ angle: CGFloat) {
        queue.async { [weak self] in
            guard let self, self.currentRotationAngle != angle else { return }
            self.currentRotationAngle = angle
            self.applyRotationAngleOnQueue(angle)
        }
    }

    private func applyRotationAngleOnQueue(_ angle: CGFloat) {
        if let conn = videoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
            conn.videoRotationAngle = angle
        }
        if let conn = photoOutput.connection(with: .video), conn.isVideoRotationAngleSupported(angle) {
            conn.videoRotationAngle = angle
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = .photo

        guard let device = Self.device(for: currentLens) ?? Self.device(for: .mm24) ?? AVCaptureDevice.default(for: .video) else {
            session.commitConfiguration()
            onError?("No back camera available on this device.")
            return
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) {
                session.addInput(input)
                currentInput = input
                currentDevice = device
            }
        } catch {
            session.commitConfiguration()
            onError?("Camera input failed: \(error.localizedDescription)")
            return
        }

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.maxPhotoQualityPrioritization = .quality
        }

        if session.canAddOutput(metadataOutput) {
            session.addOutput(metadataOutput)
            metadataOutput.setMetadataObjectsDelegate(self, queue: metadataQueue)
            if metadataOutput.availableMetadataObjectTypes.contains(.face) {
                metadataOutput.metadataObjectTypes = [.face]
            }
        }

        configureOutputsForCurrentDevice()
        installHardwareControls(for: device)
        session.commitConfiguration()
        isConfigured = true

        applyPreferredFrameRate(device)
        applyZoomOnQueue(for: currentLens)
        publishCapabilities(for: device)
    }

    func setPreferredPhotoMegapixels(_ mp: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.desiredMaxPhotoMP = mp
            guard self.isConfigured, let device = self.currentDevice else { return }
            self.session.beginConfiguration()
            self.applyPhotoDimensionsForCurrentDevice()
            self.session.commitConfiguration()
            self.publishCapabilities(for: device)
        }
    }

    private func configureOutputsForCurrentDevice() {
        applyRotationAngleOnQueue(currentRotationAngle)
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
        }
        applyPhotoDimensionsForCurrentDevice()
        configureMetadataTypesForCurrentDevice()
    }

    private func configureMetadataTypesForCurrentDevice() {
        let available = metadataOutput.availableMetadataObjectTypes
        var desired: [AVMetadataObject.ObjectType] = []
        if available.contains(.face) {
            desired.append(.face)
        }
        if #available(iOS 27.0, *),
           let device = currentDevice,
           device.activeFormat.isContinuousAutoFocusTrackingSupported,
           available.contains(.focusTrackedObject) {
            desired.append(.focusTrackedObject)
        }
        metadataOutput.metadataObjectTypes = desired
    }

    private func applyPhotoDimensionsForCurrentDevice() {
        guard let device = currentDevice else { return }
        let supported = device.activeFormat.supportedMaxPhotoDimensions
            .sorted { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }
        guard !supported.isEmpty else { return }

        let targetPixels = desiredMaxPhotoMP * 1_000_000
        let chosen = supported.first(where: { Int($0.width) * Int($0.height) >= Int(Double(targetPixels) * 0.90) })
            ?? supported.last!
        photoOutput.maxPhotoDimensions = chosen
    }

    /// Installs native iPhone Camera Control bezel pickers & sliders (iOS 18+).
    private func installHardwareControls(for device: AVCaptureDevice) {
        if #available(iOS 18.0, *) {
            guard session.supportsControls else { return }
            for existing in session.controls {
                session.removeControl(existing)
            }
            filmControlRef = nil
            apertureControlRef = nil
            glowControlRef = nil

            session.setControlsDelegate(self, queue: queue)

            var controlsToAdd: [AVCaptureControl] = []

            if !recipeTitles.isEmpty {
                let filmPicker = AVCaptureIndexPicker("Film Stock", symbolName: "film.stack", localizedIndexTitles: recipeTitles)
                filmPicker.selectedIndex = min(max(currentRecipeIndex, 0), recipeTitles.count - 1)
                filmPicker.setActionQueue(queue) { [weak self] idx in
                    self?.currentRecipeIndex = idx
                    self?.onControlRecipeSelected?(idx)
                }
                filmControlRef = filmPicker
                controlsToAdd.append(filmPicker)
            }

            let stops = Self.extractApertureStops(for: device)
            currentApertureStops = stops.stops
            if stops.isVariable {
                let titles = ["Auto"] + stops.stops.map { String(format: "ƒ/%.1f", $0) }
                let apPicker = AVCaptureIndexPicker("Aperture", symbolName: "camera.aperture", localizedIndexTitles: titles)
                apPicker.selectedIndex = 0
                apPicker.setActionQueue(queue) { [weak self] idx in
                    guard let self else { return }
                    if idx == 0 {
                        self.onControlApertureSelected?(nil)
                    } else if idx - 1 < self.currentApertureStops.count {
                        self.onControlApertureSelected?(self.currentApertureStops[idx - 1])
                    }
                }
                apertureControlRef = apPicker
                controlsToAdd.append(apPicker)
            } else {
                let zoomSlider = AVCaptureSystemZoomSlider(device: device)
                controlsToAdd.append(zoomSlider)
            }

            let evSlider = AVCaptureSystemExposureBiasSlider(device: device) { [weak self] bias in
                self?.onControlExposureBiasChanged?(bias)
            }
            controlsToAdd.append(evSlider)

            let glowPicker = AVCaptureIndexPicker("Optical Glow", symbolName: "sparkles", localizedIndexTitles: ["Crisp", "Subtle", "Dreamy"])
            glowPicker.selectedIndex = min(max(currentGlowIndex, 0), 2)
            glowPicker.setActionQueue(queue) { [weak self] idx in
                self?.currentGlowIndex = idx
                self?.onControlGlowSelected?(idx)
            }
            glowControlRef = glowPicker
            controlsToAdd.append(glowPicker)

            let limit = session.maxControlsCount
            for ctrl in controlsToAdd.prefix(limit) where session.canAddControl(ctrl) {
                session.addControl(ctrl)
            }
        }
    }

    private func applyPreferredFrameRate(_ device: AVCaptureDevice) {
        let supports60 = device.activeFormat.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 59.9 }
        guard supports60 else { return }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
            device.unlockForConfiguration()
        } catch {}
    }

    // MARK: Capabilities & telemetry

    private static func extractApertureStops(for device: AVCaptureDevice) -> (isVariable: Bool, stops: [Float], defaultF: Float) {
        let fmt = device.activeFormat
        var varAperture = false
        var stops: [Float] = [device.lensAperture]
        var defaultF = device.lensAperture
        if #available(iOS 27.0, *) {
            let recommended = fmt.recommendedLensApertureStops
            if recommended.count > 1 {
                varAperture = true
                stops = recommended
                defaultF = fmt.defaultLensAperture
            } else if fmt.maxLensAperture - fmt.minLensAperture > 0.05 {
                varAperture = true
                let standard: [Float] = [1.4, 1.6, 1.8, 2.0, 2.2, 2.5, 2.8, 3.2, 3.5, 4.0, 4.5, 5.0, 5.6, 6.3, 7.1, 8.0]
                let filtered = standard.filter { $0 >= fmt.minLensAperture - 0.02 && $0 <= fmt.maxLensAperture + 0.02 }
                stops = filtered.count > 1 ? filtered : [fmt.minLensAperture, fmt.maxLensAperture]
                defaultF = fmt.defaultLensAperture
            }
        }
        return (varAperture, stops, defaultF)
    }

    private func publishCapabilities(for device: AVCaptureDevice) {
        let fmt = device.activeFormat
        let minDur = CMTimeGetSeconds(fmt.minExposureDuration)
        let maxDur = min(1.0, CMTimeGetSeconds(fmt.maxExposureDuration))
        let shutterStops = ProCameraController.standardShutterDenominators
            .map { 1.0 / $0 }
            .filter { $0 >= minDur * 0.95 && $0 <= maxDur * 1.05 }

        let apInfo = Self.extractApertureStops(for: device)
        let dims = photoOutput.maxPhotoDimensions
        var trackingSupported = false
        if #available(iOS 27.0, *) {
            trackingSupported = fmt.isContinuousAutoFocusTrackingSupported
        }
        let caps = CameraCapabilities(
            lenses: Self.discoverLenses(),
            supportsVariableAperture: apInfo.isVariable,
            apertureStops: apInfo.stops,
            defaultAperture: apInfo.defaultF,
            shutterStops: shutterStops.isEmpty ? [1.0 / 125.0] : shutterStops,
            minISO: fmt.minISO,
            maxISO: min(fmt.maxISO, 6400),
            proRAWAvailable: photoOutput.isAppleProRAWSupported,
            maxPhotoMegapixels: Double(dims.width) * Double(dims.height) / 1_000_000.0,
            supportsFocusTracking: trackingSupported
        )
        onCapabilities?(caps)
    }

    private func startTelemetryTimer() {
        telemetryTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(125), leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            self?.emitTelemetryIfChanged()
        }
        timer.resume()
        telemetryTimer = timer
    }

    private func emitTelemetryIfChanged() {
        guard let device = currentDevice else { return }
        let dur = device.exposureDuration
        guard dur.isValid, dur.isNumeric, !dur.isIndefinite else { return }
        let t = CMTimeGetSeconds(dur)
        let f = device.lensAperture
        let iso = device.iso
        guard t.isFinite, t > 1e-6, t < 60.0,
              f.isFinite, f > 0.1, f < 64.0,
              iso.isFinite, iso >= 1.0 else { return }

        var kelvin = lastTelemetry?.kelvin ?? 5500
        let gains = device.deviceWhiteBalanceGains
        let maxG = device.maxWhiteBalanceGain
        if maxG.isFinite, maxG >= 1.0,
           gains.redGain.isFinite, gains.greenGain.isFinite, gains.blueGain.isFinite,
           gains.redGain >= 1.0, gains.redGain <= maxG,
           gains.greenGain >= 1.0, gains.greenGain <= maxG,
           gains.blueGain >= 1.0, gains.blueGain <= maxG {
            let tt = device.temperatureAndTintValues(for: gains)
            if tt.temperature.isFinite && tt.temperature > 1500 && tt.temperature < 15000 {
                kelvin = Int((tt.temperature / 50.0).rounded() * 50.0)
            }
        }

        let rawEV100 = log2((Double(f) * Double(f)) / t) - log2(Double(iso) / 100.0)
        guard rawEV100.isFinite else { return }
        let telemetry = CameraTelemetry(
            aperture: (f * 10).rounded() / 10,
            shutterSeconds: t,
            iso: iso.rounded(),
            kelvin: kelvin,
            ev100: (rawEV100 * 10).rounded() / 10
        )
        if let last = lastTelemetry,
           last.aperture == telemetry.aperture,
           last.iso == telemetry.iso,
           last.kelvin == telemetry.kelvin,
           last.ev100 == telemetry.ev100,
           abs(last.shutterSeconds - telemetry.shutterSeconds) < telemetry.shutterSeconds * 0.03 {
            return
        }
        lastTelemetry = telemetry
        onTelemetry?(telemetry)
    }

    // MARK: Lens switching (13mm / 24mm / 28mm / 35mm / 48mm / 120mm)

    func selectLens(_ lens: CameraLensOption, exposure: ExposureRequest, whiteBalanceKelvin: Float?) {
        queue.async { [weak self] in
            guard let self, let target = Self.device(for: lens) else { return }
            self.currentLens = lens

            if target.uniqueID != self.currentDevice?.uniqueID {
                self.session.beginConfiguration()
                let oldInput = self.currentInput
                if let oldInput { self.session.removeInput(oldInput) }
                do {
                    let newInput = try AVCaptureDeviceInput(device: target)
                    if self.session.canAddInput(newInput) {
                        self.session.addInput(newInput)
                        self.currentInput = newInput
                        self.currentDevice = target
                    } else if let oldInput, self.session.canAddInput(oldInput) {
                        self.session.addInput(oldInput)
                    }
                } catch {
                    if let oldInput, self.session.canAddInput(oldInput) {
                        self.session.addInput(oldInput)
                    }
                }
                self.configureOutputsForCurrentDevice()
                if let device = self.currentDevice {
                    self.installHardwareControls(for: device)
                }
                self.session.commitConfiguration()
                self.hadTrackedSubject = false
                self.onTrackedSubject?(nil)
                if let device = self.currentDevice {
                    self.applyPreferredFrameRate(device)
                    self.publishCapabilities(for: device)
                }
            }

            self.applyZoomOnQueue(for: lens)
            self.applyExposureOnQueue(exposure)
            self.applyWhiteBalanceOnQueue(kelvin: whiteBalanceKelvin)
        }
    }

    private func applyZoomOnQueue(for lens: CameraLensOption) {
        guard let device = currentDevice else { return }
        let zoom = min(max(lens.zoomFactor, 1.0), device.activeFormat.videoMaxZoomFactor)
        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = zoom
            device.unlockForConfiguration()
        } catch {}
    }

    // MARK: Exposure (P / Av / Tv / M with iOS 27 variable aperture)

    func applyExposure(_ request: ExposureRequest) {
        queue.async { [weak self] in
            self?.applyExposureOnQueue(request)
        }
    }

    func setExposureBias(_ ev: Float) {
        queue.async { [weak self] in
            guard let device = self?.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(min(max(ev, device.minExposureTargetBias), device.maxExposureTargetBias), completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    private func applyExposureOnQueue(_ req: ExposureRequest) {
        guard let device = currentDevice else { return }
        let fmt = device.activeFormat
        let duration = CMTime(
            seconds: min(max(req.shutterSeconds, CMTimeGetSeconds(fmt.minExposureDuration)),
                         min(1.0, CMTimeGetSeconds(fmt.maxExposureDuration))),
            preferredTimescale: 1_000_000_000
        )
        let iso = min(max(req.iso, fmt.minISO), fmt.maxISO)

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setExposureTargetBias(
                min(max(req.biasEV, device.minExposureTargetBias), device.maxExposureTargetBias),
                completionHandler: nil
            )

            switch req.mode {
            case .auto:
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }

            case .aperturePriority:
                if #available(iOS 27.0, *) {
                    let f = min(max(req.aperture, fmt.minLensAperture), fmt.maxLensAperture)
                    let candidates: [(CMTime, Float)] = [
                        (AVCaptureDevice.autoExposureDuration, AVCaptureDevice.autoISO),
                        (AVCaptureDevice.currentExposureDuration, AVCaptureDevice.autoISO),
                        (AVCaptureDevice.currentExposureDuration, AVCaptureDevice.currentISO)
                    ]
                    for (dur, isoValue) in candidates where fmt.supportsExposureModeCustom(lensAperture: f, duration: dur, iso: isoValue) {
                        device.setExposureModeCustom(lensAperture: f, duration: dur, iso: isoValue, completionHandler: nil)
                        break
                    }
                }

            case .shutterPriority:
                if #available(iOS 27.0, *),
                   fmt.supportsExposureModeCustom(lensAperture: AVCaptureDevice.autoLensAperture, duration: duration, iso: AVCaptureDevice.autoISO) {
                    device.setExposureModeCustom(
                        lensAperture: AVCaptureDevice.autoLensAperture,
                        duration: duration,
                        iso: AVCaptureDevice.autoISO,
                        completionHandler: nil
                    )
                } else {
                    device.setExposureModeCustom(duration: duration, iso: AVCaptureDevice.currentISO, completionHandler: nil)
                }

            case .manual:
                if #available(iOS 27.0, *), fmt.maxLensAperture - fmt.minLensAperture > 0.05 {
                    let f = min(max(req.aperture, fmt.minLensAperture), fmt.maxLensAperture)
                    if fmt.supportsExposureModeCustom(lensAperture: f, duration: duration, iso: iso) {
                        device.setExposureModeCustom(lensAperture: f, duration: duration, iso: iso, completionHandler: nil)
                        return
                    }
                }
                device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
            }
        } catch {
            onError?("Exposure setting error: \(error.localizedDescription)")
        }
    }

    // MARK: White balance & focus

    func applyWhiteBalance(kelvin: Float?) {
        queue.async { [weak self] in
            self?.applyWhiteBalanceOnQueue(kelvin: kelvin)
        }
    }

    private func applyWhiteBalanceOnQueue(kelvin: Float?) {
        guard let device = currentDevice else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if let kelvin {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0)
                var gains = device.deviceWhiteBalanceGains(for: tt)
                let maxG = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1.0), maxG)
                gains.greenGain = min(max(gains.greenGain, 1.0), maxG)
                gains.blueGain = min(max(gains.blueGain, 1.0), maxG)
                if device.isWhiteBalanceModeSupported(.locked) {
                    device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                }
            } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        } catch {}
    }

    func focus(at sensorPoint: CGPoint, alsoMeterExposure: Bool, enableTracking: Bool = true) {
        queue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = sensorPoint
                    if #available(iOS 27.0, *),
                       enableTracking,
                       device.activeFormat.isContinuousAutoFocusTrackingSupported,
                       device.isFocusModeSupported(.continuousAutoFocus) {
                        device.isContinuousAutoFocusTrackingEnabled = true
                        device.focusMode = .continuousAutoFocus
                    } else {
                        if #available(iOS 27.0, *), device.isContinuousAutoFocusTrackingEnabled {
                            device.continuousAutoFocusTrackingLensPositionBias = 0
                            device.isContinuousAutoFocusTrackingEnabled = false
                        }
                        if device.isFocusModeSupported(.autoFocus) {
                            device.focusMode = .autoFocus
                        }
                    }
                }
                if alsoMeterExposure && device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = sensorPoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func meterExposure(at sensorPoint: CGPoint) {
        queue.async { [weak self] in
            guard let device = self?.currentDevice, device.exposureMode == .continuousAutoExposure else { return }
            do {
                try device.lockForConfiguration()
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = sensorPoint
                    device.exposureMode = .continuousAutoExposure
                }
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func setManualFocus(_ lensPosition: Float) {
        queue.async { [weak self] in
            guard let device = self?.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                if #available(iOS 27.0, *), device.isContinuousAutoFocusTrackingEnabled {
                    device.continuousAutoFocusTrackingLensPositionBias = 0
                    device.isContinuousAutoFocusTrackingEnabled = false
                }
                if device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: lensPosition, completionHandler: nil)
                }
                device.unlockForConfiguration()
            } catch {}
            self?.hadTrackedSubject = false
            self?.onTrackedSubject?(nil)
        }
    }

    func resetAutoFocus() {
        queue.async { [weak self] in
            guard let device = self?.currentDevice else { return }
            do {
                try device.lockForConfiguration()
                if #available(iOS 27.0, *), device.isContinuousAutoFocusTrackingEnabled {
                    device.continuousAutoFocusTrackingLensPositionBias = 0
                    device.isContinuousAutoFocusTrackingEnabled = false
                }
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                device.unlockForConfiguration()
            } catch {}
            self?.hadTrackedSubject = false
            self?.onTrackedSubject?(nil)
        }
    }

    // MARK: Still capture

    func capture(
        wantRAW: Bool,
        honorManualExposure: Bool,
        completion: @escaping @Sendable (Result<CapturedPhotoPayload, Error>) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let settings: AVCapturePhotoSettings
            if wantRAW, let rawFormat = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }) ?? self.photoOutput.availableRawPhotoPixelFormatTypes.first {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat)
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            }
            settings.maxPhotoDimensions = self.photoOutput.maxPhotoDimensions
            settings.photoQualityPrioritization = honorManualExposure ? .speed : .balanced

            let id = settings.uniqueID
            let processor = PhotoCaptureProcessor { [weak self] result in
                self?.queue.async {
                    self?.inFlightCaptures[id] = nil
                }
                completion(result)
            }
            self.inFlightCaptures[id] = processor
            self.photoOutput.capturePhoto(with: settings, delegate: processor)
        }
    }

    // MARK: Helpers

    static func device(for lens: CameraLensOption) -> AVCaptureDevice? {
        switch lens {
        case .mm13:
            return AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
        case .mm24, .mm28, .mm35, .mm48:
            return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .mm120:
            return AVCaptureDevice.default(.builtInTelephotoCamera, for: .video, position: .back)
        }
    }

    static func discoverLenses() -> [CameraLensOption] {
        var list: [CameraLensOption] = []
        if device(for: .mm13) != nil { list.append(.mm13) }
        if device(for: .mm24) != nil { list.append(contentsOf: [.mm24, .mm28, .mm35, .mm48]) }
        if device(for: .mm120) != nil { list.append(.mm120) }
        return list.isEmpty ? [.mm24] : list
    }
}

// MARK: - Hardware Camera Control Delegate (iOS 18+)

@available(iOS 18.0, *)
extension CameraSessionCore: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {
        onControlFullscreenChanged?(true)
    }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {
        onControlFullscreenChanged?(false)
    }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        onControlFullscreenChanged?(false)
    }
}

// MARK: - Sample buffer & metadata delegates

extension CameraSessionCore: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureMetadataOutputObjectsDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame?(pb)
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        let angle = currentRotationAngle

        // Emit iOS 27 hardware focus-tracked object box immediately for smooth 30–60 Hz tracking reticle
        if #available(iOS 27.0, *) {
            if let tracked = metadataObjects.first(where: { $0 is AVMetadataFocusTrackedObject }) {
                hadTrackedSubject = true
                onTrackedSubject?(Self.viewRect(fromSensorRect: tracked.bounds, rotationAngle: angle))
            } else if hadTrackedSubject {
                hadTrackedSubject = false
                onTrackedSubject?(nil)
            }
        }

        let now = CFAbsoluteTimeGetCurrent()
        let faces = metadataObjects.compactMap { $0 as? AVMetadataFaceObject }
        if now - lastFaceEmit >= 0.08 || faces.isEmpty {
            lastFaceEmit = now
            let rects = faces.map { Self.viewRect(fromSensorRect: $0.bounds, rotationAngle: angle) }
            onFaces?(rects)
        }
    }

    private static func viewRect(fromSensorRect b: CGRect, rotationAngle: CGFloat) -> CGRect {
        let deg = Int(rotationAngle.rounded()) % 360
        switch deg {
        case 0:
            return b
        case 180:
            return CGRect(x: max(0.0, 1.0 - b.maxX), y: max(0.0, 1.0 - b.maxY), width: b.width, height: b.height)
        case 270:
            return CGRect(x: b.minY, y: max(0.0, 1.0 - b.maxX), width: b.height, height: b.width)
        default:
            return CGRect(x: max(0.0, 1.0 - b.maxY), y: b.minX, width: b.height, height: b.width)
        }
    }
}

// MARK: - Photo capture delegate

final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completion: (Result<CapturedPhotoPayload, Error>) -> Void

    init(completion: @escaping (Result<CapturedPhotoPayload, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            completion(.failure(error))
            return
        }
        guard let data = photo.fileDataRepresentation() else {
            completion(.failure(NSError(domain: "FilmicCapture", code: -1, userInfo: [NSLocalizedDescriptionKey: "Empty photo data"])))
            return
        }
        completion(.success(CapturedPhotoPayload(data: data, isRAW: photo.isRawPhoto)))
    }
}
