import AVFoundation

/// The beep of each countdown second. The last one is higher, to announce the recording. Every beep
/// is much shorter than a second, so it is silent again before the recording starts.
final class CountdownSound {
    private let tick = CountdownSound.player(frequency: 880, duration: 0.12)
    private let lastTick = CountdownSound.player(frequency: 1320, duration: 0.25)

    /// Call before the first beep, so that changing the audio route cannot disturb the recording.
    func prepare() {
        let audio = AVAudioSession.sharedInstance()
        if audio.category == .playAndRecord {
            // While the microphone is in use, sound may go to the quiet earpiece.
            if audio.currentRoute.outputs.contains(where: { $0.portType == .builtInReceiver }) {
                try? audio.overrideOutputAudioPort(.speaker)
            }
        } else {
            // Without the microphone: be audible in silent mode too.
            try? audio.setCategory(.playback, options: .mixWithOthers)
        }
        tick?.prepareToPlay()
        lastTick?.prepareToPlay()
    }

    func play(isLast: Bool) {
        let player = isLast ? lastTick : tick
        player?.currentTime = 0
        player?.play()
    }

    func stop() {
        tick?.stop()
        lastTick?.stop()
    }

    private static func player(frequency: Double, duration: Double) -> AVAudioPlayer? {
        try? AVAudioPlayer(data: tone(frequency: frequency, duration: duration))
    }

    /// A sine tone as a 16-bit mono WAV file, faded at both ends so it does not click.
    static func tone(frequency: Double, duration: Double, sampleRate: Int = 44_100) -> Data {
        let count = Int(duration * Double(sampleRate))
        let fade = 0.01 * Double(sampleRate)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + count * 2))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(count * 2))
        for index in 0..<count {
            let envelope = min(1, Double(index) / fade, Double(count - index) / fade)
            let wave = sin(2 * .pi * frequency * Double(index) / Double(sampleRate))
            append(Int16(wave * envelope * 0.9 * Double(Int16.max)))
        }
        return data
    }
}
