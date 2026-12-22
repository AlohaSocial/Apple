// SPDX-License-Identifier: MIT
import AVFoundation
import AlohaModels
import Foundation
import Testing

@testable import AlohaUI

@Suite("Active video startup")
struct PlaybackStartupTests {
    @MainActor
    @Test("Active playback gets a player without waiting for the metadata deadline")
    func immediateHandoff() async {
        let clock = ContinuousClock()
        let started = clock.now
        let result = await PlaybackReadiness.open(
            url: URL(fileURLWithPath: "/aloha-missing-startup-test.mp4"),
            headers: [:], deadline: .zero)
        #expect(started.duration(to: clock.now) < .seconds(2))
        // The outcome itself is the subject of the test: if the handoff ever
        // starts rejecting, the assertions below must fail, not be skipped.
        guard case .playable(let player, let item, _) = result else {
            Issue.record("expected a playable attempt, but the fast handoff rejected")
            return
        }
        #expect(player.currentItem === item)
        #expect(player.rate == 0)
        player.replaceCurrentItem(with: nil)
    }

    @MainActor
    @Test("A source that opens after its view is gone is let go")
    func cancelledHandoff() async {
        let task = Task { @MainActor in
            // Cancelled before it starts, as a story skipped at once is.
            await PlaybackReadiness.openWhileWanted(
                url: URL(fileURLWithPath: "/aloha-missing-startup-test.mp4"),
                headers: [:], deadline: .zero) == nil
        }
        task.cancel()
        #expect(await task.value)
    }

    @MainActor
    @Test("A story's clock stops where it is held and goes on from there")
    func storyClock() async {
        let clock = StoryClock()
        let held = Task { await clock.run(for: 60) }
        while clock.elapsed == 0 { await Task.yield() }
        held.cancel()
        #expect(await held.value == false)
        let stopped = clock.elapsed
        #expect(stopped > 0)
        #expect(await clock.run(for: stopped + StoryClock.step / 2))
        #expect(clock.elapsed > stopped)
        #expect(clock.fraction(of: 0) == 1)
        clock.reset()
        #expect(clock.fraction(of: 10) == 0)
    }

    @Test("A paused video has nothing new to report")
    func watchPositionMoves() {
        #expect(WatchPositionRules.hasMoved(to: 30, from: nil))
        #expect(!WatchPositionRules.hasMoved(to: 30.2, from: 30))
        #expect(WatchPositionRules.hasMoved(to: 40, from: 30))
        // Seeking back counts too.
        #expect(WatchPositionRules.hasMoved(to: 5, from: 30))
    }
}
