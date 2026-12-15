// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Observation

/// The break reminder ("doomscrolling warning"): after a stretch of use the
/// person chose in Settings, a calm screen suggests a break.
///
/// One per process, owned by `AppEnvironment`, because the count is the
/// person's and not a window's. The windows tell it when they are in front
/// with an account showing (`scene(_:counts:)`), the front main window tells
/// it the limit of the account it shows (`setLimit(minutes:)`), and the
/// window that can put the screen up asks for it (`show(in:)`) once
/// `offerSerial` moves. The rules are the shared contract every Aloha client
/// keeps: see docs/05 §12.
@MainActor
@Observable
public final class BreakReminder {
    /// Whether the limit has been reached and the screen is waiting to be
    /// shown — by a window that is in front and has nothing else up.
    public private(set) var isDue = false
    /// The window showing the reminder, or `nil`.
    public private(set) var presenter: UUID?
    /// The minutes the reminder on screen names: the limit it was reached at.
    public private(set) var shownMinutes = BreakReminderMinutes.defaultValue
    /// Moves every time the reminder is due and not yet up: the windows'
    /// signal to look whether they can show it now. A composer or another
    /// sheet in the way makes a window wait for the next one.
    public private(set) var offerSerial = 0
    /// The limit in minutes, `nil` for no reminder.
    public private(set) var limitMinutes: Int?

    @ObservationIgnored private(set) var clock: BreakReminderClock
    @ObservationIgnored private var foregroundScenes: Set<UUID> = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let runsTimer: Bool
    @ObservationIgnored private var timer: Task<Void, Never>?

    static let secondsKey = "aloha.breakReminder.seconds"
    static let lastActiveKey = "aloha.breakReminder.lastActive"

    /// How long a window waits before looking again whether it can show a
    /// reminder that is due.
    static let offerInterval: TimeInterval = 2
    /// How often the count is written down while it runs.
    static let checkpointInterval: TimeInterval = 30

    /// - Parameters:
    ///   - defaults: where the count survives a relaunch. The main app's own
    ///     defaults: no extension reads it.
    ///   - now: the time source, replaced in tests.
    ///   - runsTimer: `false` in tests, which call `tick()` themselves.
    public init(
        defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
        runsTimer: Bool = true
    ) {
        self.defaults = defaults
        self.now = now
        self.runsTimer = runsTimer
        self.clock = BreakReminderClock(
            accumulated: defaults.double(forKey: Self.secondsKey),
            lastActive: defaults.object(forKey: Self.lastActiveKey) as? Date)
    }

    public var isShowing: Bool { presenter != nil }

    private var isForeground: Bool { !foregroundScenes.isEmpty }

    // MARK: - What the windows report

    /// Whether the window `id` is in front (iOS: its scene is active; macOS:
    /// the app is active) with a signed-in account showing. Time counts while
    /// any window says so.
    public func scene(_ id: UUID, counts: Bool) {
        let wasForeground = isForeground
        if counts {
            foregroundScenes.insert(id)
        } else {
            foregroundScenes.remove(id)
        }
        guard wasForeground != isForeground else { return }
        noteForegroundChange()
    }

    /// The window `id` has closed. A reminder it was showing goes back to
    /// waiting for a window.
    public func sceneDidDisappear(_ id: UUID) {
        if presenter == id {
            presenter = nil
            isDue = true
        }
        scene(id, counts: false)
        update()
    }

    /// The limit of the account the front window shows, already resolved
    /// (`BreakReminderMinutes.limit`): `nil` turns it off.
    ///
    /// A change applies at once and the count keeps its time: a lower limit
    /// already passed puts the reminder up, a higher one not yet reached
    /// takes it down again and counts on, and Off takes it down and starts
    /// afresh.
    public func setLimit(minutes: Int?) {
        let minutes = minutes.flatMap { $0 > 0 ? $0 : nil }
        guard minutes != limitMinutes else { return }
        limitMinutes = minutes
        let now = now()
        if let minutes {
            let stillDue = clock.isDue(limit: TimeInterval(minutes) * 60, at: now)
            if presenter != nil {
                if stillDue { shownMinutes = minutes } else { presenter = nil }
            }
            if !stillDue { isDue = false }
        } else {
            isDue = false
            if presenter != nil {
                presenter = nil
                clock.restart(at: now)
            }
        }
        update()
    }

    // MARK: - The screen

    /// Puts the reminder up in window `id`, if it is due and not up already.
    /// The count stops while it shows.
    @discardableResult
    public func show(in id: UUID) -> Bool {
        guard isDue, presenter == nil, let limitMinutes else { return false }
        presenter = id
        shownMinutes = limitMinutes
        isDue = false
        update()
        return true
    }

    /// "Keep scrolling": closes the reminder and starts a fresh count, so
    /// the next one comes after another full limit.
    public func dismiss() {
        guard presenter != nil else { return }
        presenter = nil
        clock.restart(at: now())
        update()
    }

    // MARK: - Counting

    private func noteForegroundChange() {
        let now = now()
        if presenter != nil {
            if isForeground, clock.isBreak(at: now) {
                // Away long enough with the reminder up: the break it asked
                // for has been taken, so it has nothing more to say.
                presenter = nil
                clock.restart(at: now)
            } else {
                // Only the moment is noted, so that time away with the
                // reminder up can still count as a break.
                clock.pause(at: now)
            }
        }
        update()
    }

    /// Starts or stops the clock to match the windows, then looks again.
    private func update() {
        let now = now()
        let counts = isForeground && presenter == nil
        if counts, !clock.isCounting {
            if clock.resume(at: now) { isDue = false }
        } else if !counts, clock.isCounting {
            clock.pause(at: now)
        }
        evaluate(at: now)
        save()
        schedule()
    }

    /// What the timer does: write the count down and look whether it is due.
    func tick() {
        let now = now()
        clock.checkpoint(at: now)
        evaluate(at: now)
        save()
        schedule()
    }

    private var limitSeconds: TimeInterval? {
        limitMinutes.map { TimeInterval($0) * 60 }
    }

    private func evaluate(at now: Date) {
        if presenter == nil, !isDue, clock.isDue(limit: limitSeconds, at: now) {
            isDue = true
        }
        if isDue, presenter == nil, isForeground {
            offerSerial &+= 1
        }
    }

    private func save() {
        defaults.set(clock.accumulated, forKey: Self.secondsKey)
        if let lastActive = clock.lastActive {
            defaults.set(lastActive, forKey: Self.lastActiveKey)
        }
    }

    private func schedule() {
        timer?.cancel()
        timer = nil
        guard runsTimer else { return }
        let delay: TimeInterval
        if isDue, presenter == nil, isForeground {
            delay = Self.offerInterval
        } else if clock.isCounting {
            let remaining =
                limitSeconds.map { $0 - clock.elapsed(at: now()) } ?? Self.checkpointInterval
            delay = min(max(remaining, 1), Self.checkpointInterval)
        } else {
            return
        }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.tick()
        }
    }
}

extension BreakReminder {
    /// The limit for a window showing an account whose chosen minutes are
    /// `minutes` (`AccountSettings.breakReminderMinutes`), or `nil` for a
    /// window with no account.
    ///
    /// In DEBUG, `-AlohaBreakReminderMinutes <n>` replaces the choice, to see
    /// the screen without waiting half an hour, and the mock server has no
    /// reminder unless that asks for one: a UI tour runs for longer than
    /// thirty minutes.
    static func limit(forChosenMinutes minutes: Int?) -> Int? {
        guard let minutes else { return nil }
        #if DEBUG
            let override = "AlohaBreakReminderMinutes"
            if UserDefaults.standard.object(forKey: override) != nil {
                return BreakReminderMinutes.limit(UserDefaults.standard.integer(forKey: override))
            }
            if MockMode.isEnabled { return nil }
        #endif
        return BreakReminderMinutes.limit(minutes)
    }
}
