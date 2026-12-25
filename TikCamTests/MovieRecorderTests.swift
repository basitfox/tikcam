import AVFoundation
import XCTest
@testable import TikCam

final class MovieRecorderTests: XCTestCase {
    private let sampleRate = 48_000
    private var url: URL!

    override func setUp() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Video arrives 0.5 s after audio, as with cinematic stabilization. The file must still cover
    /// exactly the time between start and stop, in sync.
    func testDelayedVideoKeepsRequestedDurationAndSync() async throws {
        let finished = expectation(description: "finished")
        var failure: Error?
        let recorder = try makeRecorder { failure = $0; finished.fulfill() }

        // Samples are fed at camera speed: the writer refuses frames that come faster than real time.
        let clock = ContinuousClock(), begin = clock.now
        recorder.start(at: seconds(10))
        for tick in 0..<240 {
            let now = 9.5 + Double(tick) / 60
            if tick == 150 { recorder.stop(at: seconds(now)) } // 12.0, with video still at 11.5
            recorder.appendAudio(try audioSample(at: now))
            recorder.appendVideo(try videoSample(at: now - 0.5))
            try await clock.sleep(until: begin + .seconds(Double(tick + 1) / 60))
        }
        await fulfillment(of: [finished], timeout: 20)

        XCTAssertNil(failure)
        XCTAssertEqual(recorder.droppedFrames, 0)
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let video = try await XCTUnwrap(videoTracks.first).load(.timeRange)
        let audio = try await XCTUnwrap(audioTracks.first).load(.timeRange)
        XCTAssertEqual(video.duration.seconds, 2, accuracy: 0.05)
        XCTAssertEqual(audio.duration.seconds, 2, accuracy: 0.05)
        XCTAssertEqual(video.start.seconds, audio.start.seconds, accuracy: 0.03)
        let rate = try await videoTracks[0].load(.nominalFrameRate)
        XCTAssertEqual(rate, 60, accuracy: 1)
    }

    func testPortraitTransformMakesTallVideo() async throws {
        let finished = expectation(description: "finished")
        let recorder = try makeRecorder(angle: 90) { _ in finished.fulfill() }
        recorder.start(at: .zero)
        for frame in 0..<30 {
            recorder.appendVideo(try videoSample(at: Double(frame) / 60))
            try await Task.sleep(for: .milliseconds(4))
        }
        recorder.finish()
        await fulfillment(of: [finished], timeout: 20)

        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let (size, transform) = try await XCTUnwrap(tracks.first).load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        XCTAssertEqual(shown.width, 360, accuracy: 1)
        XCTAssertEqual(shown.height, 640, accuracy: 1)
    }

    func testStopWithoutFramesReportsError() throws {
        var failure: Error?
        let recorder = try makeRecorder { failure = $0 }
        recorder.start(at: .zero)
        recorder.finish()
        XCTAssertTrue(failure is MovieRecorder.RecorderError)
    }

    /// The timestamps jitter a little, as those of a camera do.
    func testMaximumDurationEndsRecordingByItself() async throws {
        let finished = expectation(description: "finished")
        var failure: Error?
        let recorder = try makeRecorder(maximumDuration: seconds(1)) { failure = $0; finished.fulfill() }

        let clock = ContinuousClock(), begin = clock.now
        recorder.start(at: seconds(5))
        for tick in 0..<120 {
            let now = 5 + Double(tick) / 60 - (tick % 2 == 0 ? 0 : 0.0005)
            recorder.appendAudio(try audioSample(at: now))
            recorder.appendVideo(try videoSample(at: now))
            try await clock.sleep(until: begin + .seconds(Double(tick + 1) / 60))
        }
        await fulfillment(of: [finished], timeout: 20)

        XCTAssertNil(failure)
        let asset = AVURLAsset(url: url)
        let video = try await XCTUnwrap(asset.loadTracks(withMediaType: .video).first).load(.timeRange)
        let audio = try await XCTUnwrap(asset.loadTracks(withMediaType: .audio).first).load(.timeRange)
        XCTAssertEqual(video.duration.seconds, 1, accuracy: 0.01)
        XCTAssertEqual(audio.duration.seconds, 1, accuracy: 0.05)
    }

    func testStoppingBeforeMaximumDurationKeepsShorterVideo() async throws {
        let finished = expectation(description: "finished")
        let recorder = try makeRecorder(maximumDuration: seconds(10)) { _ in finished.fulfill() }
        let clock = ContinuousClock(), begin = clock.now
        recorder.start(at: .zero)
        for frame in 0..<40 {
            if frame == 30 { recorder.stop(at: seconds(0.5)) }
            recorder.appendVideo(try videoSample(at: Double(frame) / 60))
            try await clock.sleep(until: begin + .seconds(Double(frame + 1) / 60))
        }
        await fulfillment(of: [finished], timeout: 20)

        let duration = try await AVURLAsset(url: url).load(.duration)
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.02)
    }

    func testFallbackOrderKeeps60fpsLongest() {
        XCTAssertEqual(CameraFormat.fallbacks(from: VideoQuality()), [
            VideoQuality(fps: 60, hdr: true), VideoQuality(fps: 60, hdr: false),
            VideoQuality(fps: 30, hdr: true), VideoQuality(fps: 30, hdr: false),
        ])
    }

    // MARK: Samples

    private func seconds(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 48_000) }

    private func makeRecorder(angle: CGFloat = 0, maximumDuration: CMTime? = nil,
                              completion: @escaping (Error?) -> Void) throws -> MovieRecorder {
        try MovieRecorder(
            url: url,
            configuration: .init(
                videoSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
                ],
                audioSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
                ],
                transform: CGAffineTransform(rotationAngle: angle * .pi / 180),
                maximumDuration: maximumDuration),
            completion: completion)
    }

    private func videoSample(at time: Double) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
        let buffer = try XCTUnwrap(pixels)
        let format = try CMVideoFormatDescription(imageBuffer: buffer)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 60),
                                        presentationTimeStamp: seconds(time), decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
    }

    private func audioSample(at time: Double) throws -> CMSampleBuffer {
        let frames = sampleRate / 60
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &format)
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: frames * 2,
                                           blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                           dataLength: frames * 2, flags: kCMBlockBufferAssureMemoryNowFlag,
                                           blockBufferOut: &block)
        let data = try XCTUnwrap(block)
        CMBlockBufferFillDataBytes(with: 0, blockBuffer: data, offsetIntoDestination: 0, dataLength: frames * 2)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: data, formatDescription: try XCTUnwrap(format), sampleCount: frames,
            presentationTimeStamp: seconds(time), packetDescriptions: nil, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }
}
