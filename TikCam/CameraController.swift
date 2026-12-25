import AVFoundation
import Photos
import UIKit

/// Owns the capture session. Published state is changed on the main thread, the session on
/// `sessionQueue`, and samples are handled on `captureQueue`.
final class CameraController: NSObject, ObservableObject {
    enum Access { case unknown, granted, denied }
    enum Phase: Equatable { case idle, starting, recording(since: Date), saving }

    @Published private(set) var access = Access.unknown
    @Published private(set) var phase = Phase.idle
    /// True once frames of the current configuration are arriving.
    @Published private(set) var isReady = false
    @Published private(set) var position = AVCaptureDevice.Position.back
    @Published private(set) var requestedQuality = CameraController.savedQuality()
    /// What the camera actually delivers, which can be less than requested.
    @Published private(set) var activeQuality: VideoQuality?
    /// Zoom as the Camera app shows it: 0.5, 1, 4.
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var lenses: [CGFloat] = []
    @Published var message: String?

    let previewLayer = AVCaptureVideoPreviewLayer()

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "tikcam.session")
    private let captureQueue = DispatchQueue(label: "tikcam.capture", qos: .userInteractive)

    // sessionQueue
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var hasOutputs = false
    private var sessionQuality: VideoQuality?

    // captureQueue
    private var recorder: MovieRecorder?
    private var frameSize: CMVideoDimensions?
    private var waitsForUprightFrames = false

    // main
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var pinchStartZoom: CGFloat = 1
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    override init() {
        super.init()
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspect

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sessionInterrupted),
                           name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(sessionFailed),
                           name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(enteredBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    // MARK: Setup

    @MainActor
    func start() async {
        guard access != .granted else { return }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            access = .denied
            return
        }
        // Without the microphone the app still records, just silently.
        if await !AVCaptureDevice.requestAccess(for: .audio) {
            message = "Mikrofon belum diizinkan, jadi video tidak bersuara."
        }
        access = .granted
        UIApplication.shared.isIdleTimerDisabled = true
        reconfigure()
    }

    func flipCamera() {
        guard phase == .idle else { return }
        position = position == .back ? .front : .back
        reconfigure()
    }

    func setQuality(_ quality: VideoQuality) {
        guard phase == .idle, quality != requestedQuality else { return }
        requestedQuality = quality
        let defaults = UserDefaults.standard
        defaults.set(quality.resolution.rawValue, forKey: "resolution")
        defaults.set(quality.fps, forKey: "fps")
        defaults.set(quality.hdr, forKey: "hdr")
        reconfigure()
    }

    private static func savedQuality() -> VideoQuality {
        let defaults = UserDefaults.standard
        guard let resolution = VideoQuality.Resolution(rawValue: defaults.integer(forKey: "resolution")) else {
            return VideoQuality()
        }
        return VideoQuality(resolution: resolution,
                            fps: defaults.integer(forKey: "fps") == 30 ? 30 : 60,
                            hdr: defaults.bool(forKey: "hdr"))
    }

    private static func camera(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        // Back: the virtual cameras switch lenses by themselves while zooming.
        // Front: the ultra wide is the square Center Stage camera of the iPhone 17 family.
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInUltraWideCamera, .builtInWideAngleCamera]
        return types.lazy.compactMap { AVCaptureDevice.default($0, for: .video, position: position) }.first
    }

    private func reconfigure() {
        isReady = false
        let position = position, quality = requestedQuality
        sessionQueue.async { [self] in
            do {
                try configure(position: position, quality: quality)
            } catch {
                report("Kamera tidak bisa dibuka: \(error.localizedDescription)")
            }
        }
    }

    private func configure(position: AVCaptureDevice.Position, quality: VideoQuality) throws {
        guard let device = Self.camera(at: position),
              let match = CameraFormat.best(for: quality, on: device) else {
            return report("Kamera ini tidak tersedia di perangkat ini.")
        }

        session.beginConfiguration()
        do {
            defer { session.commitConfiguration() }
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            try useCamera(device)
            addOutputsIfNeeded()

            try device.lockForConfiguration()
            device.activeFormat = match.format
            device.activeColorSpace = match.quality.hdr ? .HLG_BT2020 : .sRGB
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(match.quality.fps))
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            device.unlockForConfiguration()

            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: match.quality.hdr
                    ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                    : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
            configureConnection(for: match.format)
        }
        sessionQuality = match.quality

        captureQueue.sync {
            frameSize = nil
            waitsForUprightFrames = match.aspectRatio != nil
        }
        if !session.isRunning { session.startRunning() }

        try device.lockForConfiguration()
        if let ratio = match.aspectRatio {
            device.setDynamicAspectRatio(ratio) { [weak self] _, error in
                guard error != nil, let self else { return }
                captureQueue.async { self.waitsForUprightFrames = false }
            }
        }
        // Open on the main lens (1x), not on the ultra wide.
        let multiplier = device.displayVideoZoomFactorMultiplier
        let initialZoom = position == .back
            ? min(max(1 / multiplier, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            : device.minAvailableVideoZoomFactor
        device.videoZoomFactor = initialZoom
        device.unlockForConfiguration()

        let lenses = ([device.minAvailableVideoZoomFactor]
            + device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat(truncating: $0) })
            .map { $0 * multiplier }

        DispatchQueue.main.async { [self] in
            self.device = device
            activeQuality = match.quality
            self.lenses = lenses.count > 1 ? lenses : []
            zoom = initialZoom * multiplier
            followRotation(of: device)
        }
    }

    private func useCamera(_ device: AVCaptureDevice) throws {
        guard videoInput?.device != device else { return }
        let input = try AVCaptureDeviceInput(device: device)
        let previous = videoInput
        if let previous { session.removeInput(previous) }
        guard session.canAddInput(input) else {
            if let previous { session.addInput(previous) }
            throw AVError(.deviceNotConnected)
        }
        session.addInput(input)
        videoInput = input
    }

    private func addOutputsIfNeeded() {
        guard !hasOutputs else { return }
        hasOutputs = true

        // Every frame matters in a recording, so late ones are queued rather than discarded.
        videoOutput.alwaysDiscardsLateVideoFrames = false
        videoOutput.setSampleBufferDelegate(self, queue: captureQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let microphone = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: microphone),
              session.canAddInput(input) else { return }
        session.addInput(input)
        if input.isMultichannelAudioModeSupported(.stereo) { input.multichannelAudioMode = .stereo }
        audioOutput.setSampleBufferDelegate(self, queue: captureQueue)
        if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
    }

    private func configureConnection(for format: AVCaptureDevice.Format) {
        guard let connection = videoOutput.connection(with: .video) else { return }
        // Frames stay as the sensor delivers them. The movie's transform turns them upright,
        // which costs nothing at 4K 60 fps.
        if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode =
                format.isVideoStabilizationModeSupported(.cinematic) ? .cinematic : .auto
        }
    }

    private func followRotation(of device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotation = coordinator
        rotationObservation = coordinator.observe(
            \.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]
        ) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async {
                guard let self, self.rotation === coordinator,
                      let connection = self.previewLayer.connection,
                      connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
        }
    }

    // MARK: Zoom and focus

    func beginPinch() { pinchStartZoom = zoom }
    func pinch(_ scale: CGFloat) { setZoom(pinchStartZoom * scale, animated: false) }

    func setZoom(_ value: CGFloat, animated: Bool = true) {
        guard let device, isReady else { return }
        let multiplier = device.displayVideoZoomFactorMultiplier
        // Beyond 15x digital zoom is only a blur.
        let upper = min(device.maxAvailableVideoZoomFactor, 15 / multiplier)
        let factor = min(max(value / multiplier, device.minAvailableVideoZoomFactor), upper)
        zoom = factor * multiplier
        sessionQueue.async {
            guard (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            // The format may have changed since the limits were read.
            let factor = min(max(factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            if animated {
                device.ramp(toVideoZoomFactor: factor, withRate: 8)
            } else {
                device.cancelVideoZoomRamp()
                device.videoZoomFactor = factor
            }
        }
    }

    func focus(atLayerPoint point: CGPoint) {
        guard let device, isReady else { return }
        let target = previewLayer.captureDevicePointConverted(fromLayerPoint: point)
        sessionQueue.async {
            guard (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusPointOfInterest = target
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = target
                device.exposureMode = .continuousAutoExposure
            }
        }
    }

    // MARK: Recording

    func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .starting, .saving: break
        }
    }

    private var now: CMTime {
        CMClockGetTime(session.synchronizationClock ?? CMClockGetHostTimeClock())
    }

    private func startRecording() {
        guard isReady, let rotation else { return }
        phase = .starting
        message = nil
        // Fixed for the whole video, like the Camera app.
        let angle = rotation.videoRotationAngleForHorizonLevelCapture
        sessionQueue.async { [self] in
            do {
                let recorder = try makeRecorder(angle: angle)
                captureQueue.async { [self] in
                    recorder.start(at: now)
                    self.recorder = recorder
                    DispatchQueue.main.async { self.phase = .recording(since: Date()) }
                }
            } catch {
                DispatchQueue.main.async { self.phase = .idle }
                report("Gagal mulai merekam: \(error.localizedDescription)")
            }
        }
    }

    private func makeRecorder(angle: CGFloat) throws -> MovieRecorder {
        guard let size = captureQueue.sync(execute: { frameSize }), let quality = sessionQuality,
              var video = videoOutput.recommendedVideoSettings(
                forVideoCodecType: .hevc, assetWriterOutputFileType: .mov) else {
            throw MovieRecorder.RecorderError.noFrames
        }
        video[AVVideoWidthKey] = Int(size.width)
        video[AVVideoHeightKey] = Int(size.height)
        // The Camera app writes about 55 Mbit/s at 4K 60 fps, which is 0.11 bits per pixel.
        var compression = video[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
        let bitRate = Int(Double(size.width) * Double(size.height) * Double(quality.fps) * 0.11)
        let recommended = (compression[AVVideoAverageBitRateKey] as? NSNumber)?.intValue ?? 0
        compression[AVVideoAverageBitRateKey] = max(recommended, bitRate)
        video[AVVideoCompressionPropertiesKey] = compression
        if quality.hdr {
            video[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }

        let applied = videoOutput.connection(with: .video)?.videoRotationAngle ?? 0
        let configuration = MovieRecorder.Configuration(
            videoSettings: video,
            audioSettings: audioOutput.connection(with: .audio) == nil
                ? nil : audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov),
            transform: CGAffineTransform(rotationAngle: (angle - applied) * .pi / 180))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("TikCam-\(UUID().uuidString).mov")
        return try MovieRecorder(url: url, configuration: configuration) { [weak self] error in
            self?.recordingFinished(url: url, error: error)
        }
    }

    private func stopRecording() {
        phase = .saving
        captureQueue.async { [self] in
            guard let recorder else { return }
            recorder.stop(at: now)
            // Normally the next frames end the recording. This covers a camera that stopped sending.
            captureQueue.asyncAfter(deadline: .now() + 3) { recorder.finish() }
        }
    }

    /// Ends a recording without waiting for frames, because the camera is being taken away.
    private func endRecordingNow() {
        captureQueue.async { [self] in recorder?.finish() }
    }

    private func recordingFinished(url: URL, error: Error?) {
        captureQueue.async { self.recorder = nil }
        DispatchQueue.main.async { self.phase = .saving }
        if let error = error as? MovieRecorder.RecorderError {
            try? FileManager.default.removeItem(at: url)
            return done(message: error.localizedDescription)
        }
        // After a writer error the file is often still playable, so it is saved all the same.
        Task {
            do {
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    throw PHPhotosError(.accessUserDenied)
                }
                try await PHPhotoLibrary.shared().performChanges {
                    let options = PHAssetResourceCreationOptions()
                    options.shouldMoveFile = true
                    PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: options)
                }
                done(message: error == nil ? "Tersimpan di Photos" : "Rekaman terputus, sebagian tersimpan di Photos")
            } catch {
                done(message: keepInFiles(url)
                    ? "Tidak bisa ke Photos. Video ada di aplikasi Files, folder TikCam."
                    : "Video gagal disimpan: \(error.localizedDescription)")
            }
        }
    }

    private func keepInFiles(_ url: URL) -> Bool {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let target = documents.appendingPathComponent(url.lastPathComponent)
        return (try? FileManager.default.moveItem(at: url, to: target)) != nil
    }

    private func done(message: String) {
        DispatchQueue.main.async { [self] in
            phase = .idle
            self.message = message
            endBackgroundTask()
        }
    }

    private func report(_ text: String) {
        DispatchQueue.main.async { self.message = text }
    }

    // MARK: Interruptions

    @objc private func sessionInterrupted(_ notification: Notification) {
        endRecordingNow()
    }

    @objc private func sessionFailed(_ notification: Notification) {
        endRecordingNow()
        sessionQueue.async { [self] in
            if !session.isRunning { session.startRunning() }
        }
    }

    @objc private func enteredBackground() {
        guard phase != .idle else { return }
        // Gives the file time to be closed and saved.
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endBackgroundTask() }
        endRecordingNow()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard output === videoOutput else {
            recorder?.appendAudio(sampleBuffer)
            return
        }
        if frameSize == nil, let description = sampleBuffer.formatDescription {
            let size = CMVideoFormatDescriptionGetDimensions(description)
            // Until the 9:16 crop takes effect, frames still have the old shape.
            if !waitsForUprightFrames || size.height > size.width {
                frameSize = size
                DispatchQueue.main.async { self.isReady = true }
            }
        }
        recorder?.appendVideo(sampleBuffer)
    }
}
