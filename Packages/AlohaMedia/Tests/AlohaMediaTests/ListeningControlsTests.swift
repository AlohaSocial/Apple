// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaMedia

@Suite("Playback speed")
struct PlaybackSpeedTests {

    @Test("Only the offered steps survive a stored value")
    func sanitized() {
        #expect(PlaybackSpeed.sanitized(1.5) == 1.5)
        #expect(PlaybackSpeed.sanitized(0.75) == 0.75)
        #expect(PlaybackSpeed.sanitized(nil) == 1)
        #expect(PlaybackSpeed.sanitized(0) == 1)
        #expect(PlaybackSpeed.sanitized(3) == 1)
        #expect(PlaybackSpeed.sanitized(1.1) == 1)
    }

    @Test("Normal speed is one of the options")
    func normalOffered() {
        #expect(PlaybackSpeed.options.contains(PlaybackSpeed.normal))
        #expect(PlaybackSpeed.options == PlaybackSpeed.options.sorted())
    }

    @Test("Labels carry no trailing zeros")
    func labels() {
        #expect(PlaybackSpeed.label(1).hasPrefix("1×"))
        #expect(PlaybackSpeed.label(2) == "2×")
        #expect(PlaybackSpeed.label(1.25).hasSuffix("25×"))
    }
}

@Suite("Sleep timer")
struct SleepTimerTests {
    let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test("Off by default, and nothing is ever due")
    func offByDefault() {
        let timer = SleepTimer()
        #expect(timer.isActive == false)
        #expect(timer.isDue(at: start.addingTimeInterval(1_000_000)) == false)
        #expect(timer.remaining(at: start) == nil)
        #expect(timer.stopsAtEndOfItem == false)
        #expect(timer.fadeVolume(at: start) == 1)
    }

    @Test("A timed choice runs out at its deadline")
    func timedChoice() {
        var timer = SleepTimer()
        timer.set(.minutes(15), now: start)
        #expect(timer.isActive)
        #expect(timer.stopsAtEndOfItem == false)
        #expect(abs((timer.remaining(at: start) ?? 0) - 15 * 60) < 0.001)
        #expect(timer.isDue(at: start.addingTimeInterval(15 * 60 - 1)) == false)
        #expect(timer.isDue(at: start.addingTimeInterval(15 * 60)))
        #expect(timer.remaining(at: start.addingTimeInterval(20 * 60)) == 0)
    }

    @Test("Minutes left round up until the last second")
    func minutesLeft() {
        var timer = SleepTimer()
        timer.set(.minutes(30), now: start)
        #expect(timer.minutesLeft(at: start) == 30)
        #expect(timer.minutesLeft(at: start.addingTimeInterval(29 * 60 + 30)) == 1)
        #expect(timer.minutesLeft(at: start.addingTimeInterval(30 * 60)) == 0)
    }

    @Test("Choosing again restarts the count")
    func restart() {
        var timer = SleepTimer()
        timer.set(.minutes(30), now: start)
        let later = start.addingTimeInterval(10 * 60)
        timer.set(.minutes(30), now: later)
        #expect(abs((timer.remaining(at: later) ?? 0) - 30 * 60) < 0.001)
    }

    @Test("End of the track has no deadline")
    func endOfItem() {
        var timer = SleepTimer()
        timer.set(.endOfItem, now: start)
        #expect(timer.isActive)
        #expect(timer.stopsAtEndOfItem)
        #expect(timer.deadline == nil)
        #expect(timer.isDue(at: start.addingTimeInterval(1_000_000)) == false)
    }

    @Test("Cancelling and nonsense choices turn it off")
    func cancel() {
        var timer = SleepTimer()
        timer.set(.minutes(45), now: start)
        timer.cancel()
        #expect(timer.isActive == false)
        #expect(timer.deadline == nil)
        timer.set(.minutes(0), now: start)
        #expect(timer.choice == .off)
        timer.set(.minutes(-5), now: start)
        #expect(timer.isActive == false)
    }

    @Test("The sound fades over the last seconds, not before")
    func fade() {
        var timer = SleepTimer()
        timer.set(.minutes(15), now: start)
        let deadline = start.addingTimeInterval(15 * 60)
        #expect(timer.fadeVolume(at: start, over: 10) == 1)
        #expect(timer.fadeVolume(at: deadline.addingTimeInterval(-20), over: 10) == 1)
        #expect(timer.fadeVolume(at: deadline.addingTimeInterval(-5), over: 10) == 0.5)
        #expect(timer.fadeVolume(at: deadline, over: 10) == 0)
    }

    @Test("Every offered choice is distinct, starting with off")
    func options() {
        #expect(SleepTimerChoice.options.first == .off)
        #expect(Set(SleepTimerChoice.options).count == SleepTimerChoice.options.count)
        #expect(SleepTimerChoice.options.contains(.endOfItem))
    }
}
