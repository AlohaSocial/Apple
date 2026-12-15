// SPDX-License-Identifier: MIT
import AlohaModels
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

/// The break reminder's timing, against a clock moved by hand: nothing here
/// sleeps.
@Suite("Break reminder clock")
struct BreakReminderClockTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(minutes: Double) -> Date {
        start.addingTimeInterval(minutes * 60)
    }

    @Test("Only time in front counts")
    func pausesWhileAway() {
        var clock = BreakReminderClock()
        clock.resume(at: at(minutes: 0))
        clock.pause(at: at(minutes: 12))
        // Five minutes away: not a break, and not counted either.
        #expect(clock.resume(at: at(minutes: 17)) == false)
        #expect(clock.elapsed(at: at(minutes: 20)) == 15 * 60)
    }

    @Test("Ten minutes away is a break, and the count starts again")
    func resetsAfterABreak() {
        var clock = BreakReminderClock()
        clock.resume(at: at(minutes: 0))
        clock.pause(at: at(minutes: 25))
        #expect(clock.resume(at: at(minutes: 35)) == true)
        #expect(clock.elapsed(at: at(minutes: 36)) == 60)
    }

    @Test("Just under ten minutes away is not a break")
    func almostABreak() {
        var clock = BreakReminderClock()
        clock.resume(at: at(minutes: 0))
        clock.pause(at: at(minutes: 25))
        let back = at(minutes: 25).addingTimeInterval(9 * 60 + 59)
        #expect(clock.resume(at: back) == false)
        #expect(clock.elapsed(at: back.addingTimeInterval(1)) == 25 * 60 + 1)
    }

    @Test("The limit: nil is off, otherwise due once it is reached")
    func dueAtTheLimit() {
        var clock = BreakReminderClock()
        clock.resume(at: at(minutes: 0))
        #expect(clock.isDue(limit: 30 * 60, at: at(minutes: 29)) == false)
        #expect(clock.isDue(limit: 30 * 60, at: at(minutes: 30)) == true)
        #expect(clock.isDue(limit: nil, at: at(minutes: 300)) == false)
    }

    @Test("A restart is a fresh count")
    func restart() {
        var clock = BreakReminderClock()
        clock.resume(at: at(minutes: 0))
        clock.restart(at: at(minutes: 30))
        #expect(clock.elapsed(at: at(minutes: 31)) == 60)
    }

    @Test("A checkpoint keeps the count and moves the last-active time")
    func checkpoint() {
        var clock = BreakReminderClock()
        clock.resume(at: at(minutes: 0))
        clock.checkpoint(at: at(minutes: 4))
        #expect(clock.accumulated == 4 * 60)
        #expect(clock.lastActive == at(minutes: 4))
        #expect(clock.elapsed(at: at(minutes: 5)) == 5 * 60)
    }
}

@Suite("Break reminder")
@MainActor
struct BreakReminderTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let window = UUID()

    /// A time source the test moves, and defaults of its own.
    private final class Harness {
        var now: Date
        let defaults: UserDefaults

        init(now: Date) {
            self.now = now
            let suite = "BreakReminderTests.\(UUID().uuidString)"
            self.defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
        }

        func advance(minutes: Double) { now = now.addingTimeInterval(minutes * 60) }
    }

    private func make(_ harness: Harness, limit: Int? = 30) -> BreakReminder {
        let reminder = BreakReminder(
            defaults: harness.defaults, now: { harness.now }, runsTimer: false)
        reminder.setLimit(minutes: limit)
        return reminder
    }

    @Test("Due after the limit of time in front, and not before")
    func dueAfterTheLimit() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 29)
        reminder.tick()
        #expect(reminder.isDue == false)
        harness.advance(minutes: 1)
        reminder.tick()
        #expect(reminder.isDue == true)
    }

    @Test("Time in the background does not count")
    func pausedInTheBackground() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 20)
        reminder.scene(window, counts: false)
        harness.advance(minutes: 9)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 9)
        reminder.tick()
        #expect(reminder.isDue == false)
        harness.advance(minutes: 1)
        reminder.tick()
        #expect(reminder.isDue == true)
    }

    @Test("A ten-minute break resets the count")
    func breakResets() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 25)
        reminder.scene(window, counts: false)
        harness.advance(minutes: 10)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 25)
        reminder.tick()
        #expect(reminder.isDue == false)
        #expect(reminder.clock.elapsed(at: harness.now) == 25 * 60)
    }

    @Test("A limit of zero is off")
    func zeroIsOff() {
        let harness = Harness(now: start)
        let reminder = make(harness, limit: BreakReminderMinutes.limit(0))
        reminder.scene(window, counts: true)
        harness.advance(minutes: 600)
        reminder.tick()
        #expect(reminder.isDue == false)
        #expect(reminder.show(in: window) == false)
    }

    @Test("Nothing chosen anywhere is thirty minutes")
    func absentIsThirty() {
        let harness = Harness(now: start)
        let reminder = make(
            harness,
            limit: BreakReminder.limit(forChosenMinutes: AccountSettings().breakReminderMinutes))
        reminder.scene(window, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        #expect(reminder.limitMinutes == 30)
        #expect(reminder.isDue == true)
    }

    @Test("Switching to another account takes its limit")
    func limitFollowsTheAccount() {
        let harness = Harness(now: start)
        let reminder = make(harness, limit: 30)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 20)
        reminder.setLimit(minutes: 15)
        #expect(reminder.isDue == true)
        reminder.setLimit(minutes: nil)
        #expect(reminder.isDue == false)
    }

    @Test("A lower limit already passed shows the reminder at once")
    func lowerLimitApplies() {
        let harness = Harness(now: start)
        let reminder = make(harness, limit: 60)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 20)
        reminder.tick()
        #expect(reminder.isDue == false)
        reminder.setLimit(minutes: 15)
        #expect(reminder.isDue == true)
        #expect(reminder.show(in: window) == true)
        #expect(reminder.shownMinutes == 15)
    }

    @Test("A higher limit takes a showing reminder down, and the count carries on")
    func higherLimitKeepsTheCount() {
        let harness = Harness(now: start)
        let reminder = make(harness, limit: 30)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        reminder.show(in: window)
        reminder.setLimit(minutes: 45)
        #expect(reminder.isShowing == false)
        #expect(reminder.clock.isCounting == true)
        harness.advance(minutes: 14)
        reminder.tick()
        #expect(reminder.isDue == false)
        harness.advance(minutes: 1)
        reminder.tick()
        #expect(reminder.isDue == true)
    }

    @Test("Turning it off takes a showing reminder down")
    func offHidesIt() {
        let harness = Harness(now: start)
        let reminder = make(harness, limit: 30)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        reminder.show(in: window)
        reminder.setLimit(minutes: BreakReminderMinutes.limit(0))
        #expect(reminder.isShowing == false)
        #expect(reminder.isDue == false)
        harness.advance(minutes: 300)
        reminder.tick()
        #expect(reminder.isDue == false)
    }

    @Test("The count is paused while the reminder shows, and starts afresh after it")
    func freshCountAfterDismiss() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        #expect(reminder.show(in: window) == true)
        #expect(reminder.presenter == window)
        #expect(reminder.shownMinutes == 30)
        #expect(reminder.clock.isCounting == false)

        // Read for a while, then keep scrolling.
        harness.advance(minutes: 3)
        reminder.dismiss()
        #expect(reminder.isShowing == false)
        #expect(reminder.isDue == false)

        harness.advance(minutes: 29)
        reminder.tick()
        #expect(reminder.isDue == false)
        harness.advance(minutes: 1)
        reminder.tick()
        #expect(reminder.isDue == true)
    }

    @Test("A due reminder is offered again until a window can show it")
    func offeredUntilShown() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        let first = reminder.offerSerial
        // A composer is open: the window does not ask, and the next tick offers again.
        harness.advance(minutes: 0.05)
        reminder.tick()
        #expect(reminder.offerSerial > first)
        #expect(reminder.isDue == true)
    }

    @Test("A break taken with the reminder up closes it")
    func breakWhileShowing() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        reminder.scene(window, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        reminder.show(in: window)
        reminder.scene(window, counts: false)
        harness.advance(minutes: 12)
        reminder.scene(window, counts: true)
        #expect(reminder.isShowing == false)
        #expect(reminder.isDue == false)
        #expect(reminder.clock.elapsed(at: harness.now) == 0)
    }

    @Test("A window closing with the reminder up leaves it due for another")
    func presenterCloses() {
        let harness = Harness(now: start)
        let reminder = make(harness)
        let other = UUID()
        reminder.scene(window, counts: true)
        reminder.scene(other, counts: true)
        harness.advance(minutes: 30)
        reminder.tick()
        reminder.show(in: window)
        reminder.sceneDidDisappear(window)
        #expect(reminder.isShowing == false)
        #expect(reminder.isDue == true)
        #expect(reminder.show(in: other) == true)
    }

    @Test("The count survives a relaunch within ten minutes")
    func survivesRelaunch() {
        let harness = Harness(now: start)
        do {
            let reminder = make(harness)
            reminder.scene(window, counts: true)
            harness.advance(minutes: 20)
            reminder.scene(window, counts: false)
        }
        harness.advance(minutes: 5)
        let relaunched = make(harness)
        relaunched.scene(window, counts: true)
        harness.advance(minutes: 10)
        relaunched.tick()
        #expect(relaunched.isDue == true)
    }

    @Test("A relaunch after ten minutes away starts from zero")
    func relaunchAfterABreak() {
        let harness = Harness(now: start)
        do {
            let reminder = make(harness)
            reminder.scene(window, counts: true)
            harness.advance(minutes: 20)
            reminder.scene(window, counts: false)
        }
        harness.advance(minutes: 10)
        let relaunched = make(harness)
        relaunched.scene(window, counts: true)
        harness.advance(minutes: 10)
        relaunched.tick()
        #expect(relaunched.isDue == false)
    }

    @Test("A process killed while counting keeps the last checkpoint")
    func killedWhileCounting() {
        let harness = Harness(now: start)
        do {
            let reminder = make(harness)
            reminder.scene(window, counts: true)
            harness.advance(minutes: 25)
            // The timer's checkpoint; then the process is gone, never paused.
            reminder.tick()
        }
        harness.advance(minutes: 2)
        let relaunched = make(harness)
        relaunched.scene(window, counts: true)
        harness.advance(minutes: 5)
        relaunched.tick()
        #expect(relaunched.isDue == true)
    }
}
