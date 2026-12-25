import Foundation

/// The countdown before a recording and the length of the recording, in seconds. 0 means off.
struct CaptureTiming: Equatable {
    static let countdowns = [0, 3, 5, 10]
    static let durations = [0, 15, 30, 60]
    static let longestDuration = 600

    var countdown = 0 { didSet { countdown = Self.validCountdown(countdown) } }
    var duration = 0 { didSet { duration = Self.validDuration(duration) } }

    init(countdown: Int = 0, duration: Int = 0) {
        self.countdown = Self.validCountdown(countdown)
        self.duration = Self.validDuration(duration)
    }

    private static func validCountdown(_ value: Int) -> Int { countdowns.contains(value) ? value : 0 }
    private static func validDuration(_ value: Int) -> Int { min(max(value, 0), longestDuration) }

    static func countdownLabel(_ seconds: Int) -> String {
        seconds == 0 ? "Mati" : "\(seconds) detik"
    }

    static func durationLabel(_ seconds: Int) -> String {
        switch (seconds / 60, seconds % 60) {
        case (0, 0): "Bebas"
        case (0, let rest): "\(rest) detik"
        case (1, 0): "60 detik"
        case (let minutes, 0): "\(minutes) menit"
        case (let minutes, let rest): "\(minutes) menit \(rest) detik"
        }
    }

    /// Rounded up, so that a 15 second recording starts at 0:15 and shows 0:00 only at its end.
    static func remainingLabel(_ seconds: TimeInterval) -> String {
        let whole = Int(max(0, seconds).rounded(.up))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

extension CaptureTiming {
    static func saved(in defaults: UserDefaults = .standard) -> CaptureTiming {
        CaptureTiming(countdown: defaults.integer(forKey: "countdown"),
                      duration: defaults.integer(forKey: "duration"))
    }

    func save(in defaults: UserDefaults = .standard) {
        defaults.set(countdown, forKey: "countdown")
        defaults.set(duration, forKey: "duration")
    }
}
