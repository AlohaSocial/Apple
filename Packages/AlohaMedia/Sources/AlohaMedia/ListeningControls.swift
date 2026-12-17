// SPDX-License-Identifier: MIT

import Foundation

/// How fast the Audio mode plays. A handful of steps rather than a slider:
/// the ones podcast listeners actually use, and each one easy to say back to
/// VoiceOver.
public enum PlaybackSpeed {
    public static let options: [Float] = [0.75, 1, 1.25, 1.5, 2]
    public static let normal: Float = 1

    /// A stored rate made safe to hand to the player: anything that is not
    /// one of the offered steps (a value from an older build, a corrupt
    /// default, 0) plays at normal speed rather than at a speed the menu
    /// cannot show as chosen.
    public static func sanitized(_ stored: Float?) -> Float {
        guard let stored, options.contains(stored) else { return normal }
        return stored
    }

    /// "1.25×", trimmed: no "1.00×", no "2.0×".
    public static func label(_ rate: Float) -> String {
        let number = rate.formatted(.number.precision(.fractionLength(0...2)))
        return "\(number)×"
    }
}

/// When the Audio mode stops by itself.
public enum SleepTimerChoice: Hashable, Sendable {
    case off
    /// After this many minutes of wall-clock time, playing or not.
    case minutes(Int)
    /// When the track playing now ends, instead of moving to the next one.
    case endOfItem

    public static let options: [SleepTimerChoice] = [
        .off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfItem,
    ]
}

/// The sleep timer's state, as pure logic: what was chosen, and when a timed
/// choice runs out. The coordinator owns the clock and the player.
public struct SleepTimer: Equatable, Sendable {
    public private(set) var choice: SleepTimerChoice = .off
    /// Set for a timed choice only.
    public private(set) var deadline: Date?

    public init() {}

    /// Starts a choice from `now`. Choosing the same number of minutes again
    /// starts the count again, which is what a person pressing "30 minutes"
    /// for the second time means.
    public mutating func set(_ choice: SleepTimerChoice, now: Date = Date()) {
        self.choice = choice
        switch choice {
        case .minutes(let minutes) where minutes > 0:
            deadline = now.addingTimeInterval(TimeInterval(minutes * 60))
        case .minutes:
            self.choice = .off
            deadline = nil
        case .off, .endOfItem:
            deadline = nil
        }
    }

    public mutating func cancel() { set(.off) }

    public var isActive: Bool { choice != .off }

    /// Seconds left on a timed choice, never negative; nil otherwise.
    public func remaining(at now: Date = Date()) -> TimeInterval? {
        deadline.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// Whether a timed choice has run out.
    public func isDue(at now: Date = Date()) -> Bool {
        guard let deadline else { return false }
        return now >= deadline
    }

    /// What to do when a track finishes: carry on to the next one, or stop
    /// here because the person asked for the end of this one.
    public var stopsAtEndOfItem: Bool { choice == .endOfItem }

    /// Whole minutes left, rounded up, for a label: "Stops in 1 min" until the
    /// very last second rather than "0 min" for most of a minute.
    public func minutesLeft(at now: Date = Date()) -> Int? {
        remaining(at: now).map { Int(($0 / 60).rounded(.up)) }
    }

    /// The volume for a gentle fade over the last `fade` seconds of a timed
    /// choice: 1 until then, falling to 0 at the deadline. Waking somebody by
    /// cutting the sound off mid-sentence is what a sleep timer should not do.
    public func fadeVolume(at now: Date = Date(), over fade: TimeInterval = 10) -> Float {
        guard let left = remaining(at: now), fade > 0 else { return 1 }
        return Float(min(1, left / fade))
    }
}
