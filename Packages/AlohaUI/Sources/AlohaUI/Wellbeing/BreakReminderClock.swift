// SPDX-License-Identifier: MIT

import Foundation

/// How long someone has been using the app without a break: the arithmetic
/// of the break reminder, with no timers and no clock of its own.
///
/// Every operation takes the time it happens at, so a test moves time by
/// hand instead of waiting. `BreakReminder` drives it from the scenes and
/// keeps it in `UserDefaults`.
///
/// - Only time between `resume` and `pause` counts: the app in front, an
///   account showing and no reminder up.
/// - Away for `breakLength` or more in one go is a break, and the count
///   starts again from zero (`resume`).
/// - `accumulated` and `lastActive` are all there is to keep across a
///   relaunch; quitting and coming back within the break length carries on
///   where the count was.
nonisolated struct BreakReminderClock: Equatable, Sendable {
    /// Ten minutes away is a break, on every Aloha client.
    static let breakLength: TimeInterval = 10 * 60

    /// The seconds counted up to `countingSince`, or in all while paused.
    private(set) var accumulated: TimeInterval
    /// The last moment the app was known to be in use: when it was paused,
    /// or the last checkpoint while counting.
    private(set) var lastActive: Date?
    /// When the current stretch of counting began; `nil` while paused.
    private(set) var countingSince: Date?

    init(accumulated: TimeInterval = 0, lastActive: Date? = nil) {
        self.accumulated = max(0, accumulated)
        self.lastActive = lastActive
    }

    var isCounting: Bool { countingSince != nil }

    /// The seconds of use so far.
    func elapsed(at now: Date) -> TimeInterval {
        guard let countingSince else { return accumulated }
        return accumulated + max(0, now.timeIntervalSince(countingSince))
    }

    /// Whether the time since the app was last in use is a break.
    func isBreak(at now: Date) -> Bool {
        guard let lastActive else { return false }
        return now.timeIntervalSince(lastActive) >= Self.breakLength
    }

    /// Whether `limit` seconds have been used. `nil` is no reminder at all.
    func isDue(limit: TimeInterval?, at now: Date) -> Bool {
        guard let limit else { return false }
        return elapsed(at: now) >= limit
    }

    /// Starts counting. Returns whether the time away was a break, in which
    /// case the count has started again from zero.
    @discardableResult
    mutating func resume(at now: Date) -> Bool {
        guard countingSince == nil else { return false }
        let tookBreak = isBreak(at: now)
        if tookBreak { accumulated = 0 }
        countingSince = now
        lastActive = now
        return tookBreak
    }

    /// Stops counting, and notes `now` as the last moment of use. While
    /// paused it only notes the moment, which is what the reminder screen
    /// needs when the app goes away with it showing.
    mutating func pause(at now: Date) {
        accumulated = elapsed(at: now)
        countingSince = nil
        lastActive = now
    }

    /// Folds the running stretch into `accumulated`, so what is kept on disk
    /// is never more than one checkpoint behind if the app is killed.
    mutating func checkpoint(at now: Date) {
        guard countingSince != nil else { return }
        accumulated = elapsed(at: now)
        countingSince = now
        lastActive = now
    }

    /// A fresh count from now: after the reminder is dismissed.
    mutating func restart(at now: Date) {
        accumulated = 0
        if countingSince != nil { countingSince = now }
        lastActive = now
    }
}
