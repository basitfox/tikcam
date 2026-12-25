import AVFoundation

/// Writes camera and microphone samples to a movie file.
///
/// Video stabilization delivers frames up to about a second after they were captured, while audio
/// arrives at once. Start and stop are therefore decided by sample timestamps, not by arrival, and
/// audio is held back until the video has caught up with it.
///
/// Not thread safe: after `init`, call everything on one serial queue.
final class MovieRecorder {
    struct Configuration {
        var videoSettings: [String: Any]
        var audioSettings: [String: Any]?
        var transform: CGAffineTransform = .identity
        /// The recording ends by itself after this time, counted from its first frame.
        var maximumDuration: CMTime?
    }

    enum RecorderError: LocalizedError {
        case cannotAddInput
        case noFrames

        var errorDescription: String? {
            switch self {
            case .cannotAddInput: "Pengaturan video tidak didukung."
            case .noFrames: "Tidak ada gambar yang terekam."
            }
        }
    }

    let url: URL
    private(set) var droppedFrames = 0

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let maximumDuration: CMTime?
    private let completion: (Error?) -> Void

    private var startTime = CMTime.positiveInfinity
    private var stopTime = CMTime.positiveInfinity
    private var sessionStart: CMTime?
    private var lastVideoTime = CMTime.negativeInfinity
    private var lastFrameDuration = CMTime(value: 1, timescale: 60)
    private var pendingAudio: [CMSampleBuffer] = []
    private var isFinished = false

    /// Opens the file and starts the encoders, which is slow. Call it off the capture queue.
    /// - Parameter completion: Called once, on an arbitrary queue. The file at `url` may still be
    ///   playable when an error is reported.
    init(url: URL, configuration: Configuration, completion: @escaping (Error?) -> Void) throws {
        self.url = url
        self.completion = completion
        maximumDuration = configuration.maximumDuration
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Keeps the file playable up to the last fragment if the app is killed while recording.
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)

        guard writer.canApply(outputSettings: configuration.videoSettings, forMediaType: .video) else {
            throw RecorderError.cannotAddInput
        }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: configuration.videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = configuration.transform
        guard writer.canAdd(videoInput) else { throw RecorderError.cannotAddInput }
        writer.add(videoInput)

        if let settings = configuration.audioSettings,
           writer.canApply(outputSettings: settings, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw RecorderError.cannotAddInput }
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }

        guard writer.startWriting() else { throw writer.error ?? RecorderError.cannotAddInput }
    }

    /// Records frames captured at or after `time`.
    func start(at time: CMTime) {
        startTime = time
    }

    /// Finishes once every frame captured before `time` has arrived.
    func stop(at time: CMTime) {
        stopTime = min(stopTime, time)
        if lastVideoTime >= stopTime { finish() }
    }

    func appendVideo(_ sample: CMSampleBuffer) {
        guard !isFinished else { return }
        let time = sample.presentationTimeStamp
        guard time >= startTime else { return }
        guard time < stopTime else { return finish() }

        if sessionStart == nil {
            writer.startSession(atSourceTime: time)
            sessionStart = time
            if let maximumDuration {
                // Half a frame early, so that jitter in the timestamps cannot let an extra frame in.
                let halfFrame = CMTimeMultiplyByRatio(lastFrameDuration, multiplier: 1, divisor: 2)
                stopTime = min(stopTime, time + maximumDuration - halfFrame)
            }
        }
        if videoInput.isReadyForMoreMediaData {
            guard videoInput.append(sample) else { return finish() }
            lastVideoTime = time
            if sample.duration.isNumeric, sample.duration > .zero { lastFrameDuration = sample.duration }
        } else {
            droppedFrames += 1
        }
        writeAudio(upTo: time)
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard !isFinished, audioInput != nil else { return }
        guard sample.presentationTimeStamp + sample.duration > startTime,
              sample.presentationTimeStamp < stopTime else { return }
        pendingAudio.append(sample)
    }

    /// Finishes immediately with the samples received so far.
    func finish() {
        guard !isFinished else { return }
        isFinished = true

        guard sessionStart != nil, lastVideoTime.isNumeric else {
            writer.cancelWriting()
            completion(writer.error ?? RecorderError.noFrames)
            return
        }
        guard writer.status == .writing else {
            completion(writer.error)
            return
        }
        let end = lastVideoTime + lastFrameDuration
        writeAudio(upTo: end)
        pendingAudio.removeAll()
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        writer.endSession(atSourceTime: end)
        writer.finishWriting { [writer, completion] in
            completion(writer.status == .completed ? nil : writer.error)
        }
    }

    private func writeAudio(upTo limit: CMTime) {
        guard let audioInput, let sessionStart else { return }
        while let sample = pendingAudio.first, sample.presentationTimeStamp <= limit {
            if sample.presentationTimeStamp + sample.duration > sessionStart {
                // Not ready: keep the sample and try again with the next frame.
                guard audioInput.isReadyForMoreMediaData, writer.status == .writing else { return }
                audioInput.append(sample)
            }
            pendingAudio.removeFirst()
        }
    }
}
