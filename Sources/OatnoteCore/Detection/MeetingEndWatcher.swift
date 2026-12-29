import Foundation

/// Decides when a recording should stop because the meeting app released the microphone.
///
/// An app must hold the mic for `armAfter` seconds before it counts as a meeting app.
/// Once no armed app is using the mic for `releaseGrace` seconds, a `countdown` starts,
/// and the watcher reports `stop` when it runs out.
public struct MeetingEndWatcher: Sendable {
    public enum Decision: Equatable, Sendable {
        case keepGoing
        case countdown(secondsLeft: Int)
        case stop
    }

    /// Tolerance for floating-point error in `Date` arithmetic.
    private static let epsilon: TimeInterval = 1e-6

    private let armAfter: TimeInterval
    private let releaseGrace: TimeInterval
    private let countdown: TimeInterval

    private var firstSeen: [String: Date] = [:]
    private var armed: Set<String> = []
    private var releaseStart: Date?

    public init(armAfter: TimeInterval = 2, releaseGrace: TimeInterval = 3, countdown: TimeInterval = 15) {
        self.armAfter = armAfter
        self.releaseGrace = releaseGrace
        self.countdown = countdown
    }

    public mutating func update(activeApps: Set<String>, now: Date) -> Decision {
        firstSeen = firstSeen.filter { activeApps.contains($0.key) }
        for app in activeApps {
            if firstSeen[app] == nil {
                firstSeen[app] = now
            }
            if let start = firstSeen[app], now.timeIntervalSince(start) + Self.epsilon >= armAfter {
                armed.insert(app)
            }
        }

        guard !armed.isEmpty else { return .keepGoing }

        if !armed.isDisjoint(with: activeApps) {
            releaseStart = nil
            return .keepGoing
        }

        let start = releaseStart ?? now
        releaseStart = start

        let elapsed = now.timeIntervalSince(start)
        guard elapsed + Self.epsilon >= releaseGrace else { return .keepGoing }

        let secondsLeft = Int(ceil(releaseGrace + countdown - elapsed - Self.epsilon))
        return secondsLeft <= 0 ? .stop : .countdown(secondsLeft: secondsLeft)
    }

    /// Forgets all armed apps and timers, for when the user chooses to keep recording.
    public mutating func keepRecording() {
        firstSeen = [:]
        armed = []
        releaseStart = nil
    }
}
