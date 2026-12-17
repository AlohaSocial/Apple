// SPDX-License-Identifier: MIT
import AVFoundation
import AlohaMedia
import AlohaModels
import Foundation
import Testing

@testable import AlohaUI

@Suite("Start muted")
struct StartMutedTests {

    @Test("The setting decides how Shorts start")
    func settingDecides() {
        #expect(ShortsSound.startsMuted(setting: true, remembered: nil))
        #expect(ShortsSound.startsMuted(setting: false, remembered: nil) == false)
    }

    @Test("An unmute made under the same setting is remembered")
    func unmuteRemembered() {
        let unmuted = ShortsSound.Choice(setting: true, muted: false)
        #expect(ShortsSound.startsMuted(setting: true, remembered: unmuted) == false)
    }

    @Test("A changed setting outranks what was remembered")
    func settingChangeWins() {
        let unmuted = ShortsSound.Choice(setting: false, muted: false)
        #expect(ShortsSound.startsMuted(setting: true, remembered: unmuted))
        let muted = ShortsSound.Choice(setting: true, muted: true)
        #expect(ShortsSound.startsMuted(setting: false, remembered: muted) == false)
    }

    @Test("Viewer videos follow the setting; audio files always have sound")
    func viewerFollowsSetting() {
        #expect(VideoAttachmentPlayer.startsMuted(type: .video, setting: true))
        #expect(VideoAttachmentPlayer.startsMuted(type: .gifv, setting: true))
        #expect(VideoAttachmentPlayer.startsMuted(type: .video, setting: false) == false)
        #expect(VideoAttachmentPlayer.startsMuted(type: .audio, setting: true) == false)
    }
}

@Suite("Media network policy on a player item")
struct PlayerItemPolicyTests {

    @MainActor
    @Test("Low Data Mode caps the item; the expensive cap is always armed")
    func constrainedItem() {
        let item = AVPlayerItem(url: URL(fileURLWithPath: "/aloha-policy-test.mp4"))
        item.adopt(PlaybackPolicy(isConstrainedNetwork: true))
        #expect(item.preferredPeakBitRate == PlaybackPolicy.constrainedNetworkPeakBitRate)
        #expect(
            item.preferredPeakBitRateForExpensiveNetworks
                == PlaybackPolicy.expensiveNetworkPeakBitRate)
        #expect(item.preferredForwardBufferDuration > 0)
    }

    @MainActor
    @Test("An unconstrained path leaves the choice to the player")
    func openItem() {
        let item = AVPlayerItem(url: URL(fileURLWithPath: "/aloha-policy-test.mp4"))
        item.adopt(PlaybackPolicy(isExpensiveNetwork: true))
        #expect(item.preferredPeakBitRate == 0)
        #expect(item.preferredForwardBufferDuration == 0)
        #expect(
            item.preferredPeakBitRateForExpensiveNetworks
                == PlaybackPolicy.expensiveNetworkPeakBitRate)
    }
}

@Suite("Player item status observation")
struct PlaybackStatusObservationTests {

    @MainActor
    @Test("The current status arrives at once, with no wait for a change")
    func initialStatus() async {
        let item = AVPlayerItem(url: URL(fileURLWithPath: "/aloha-status-test.mp4"))
        var iterator = PlaybackReadiness.statuses(item).makeAsyncIterator()
        // Nothing holds the item, so it never changes: only `.initial` can
        // produce this value.
        let first = await iterator.next()
        #expect(first == .unknown)
    }

    @MainActor
    @Test("A file that cannot open is reported as failed, without polling")
    func failureObserved() async {
        let result = await PlaybackReadiness.open(
            url: URL(fileURLWithPath: "/aloha-missing-status-test.mp4"),
            headers: [:], deadline: .zero)
        guard case .playable(let player, let item, _) = result else {
            // Already failed at the handoff: that is the same verdict.
            return
        }
        let outcome = await PlaybackReadiness.verdict(of: item, deadline: .seconds(10))
        #expect(outcome == .failed)
        player.replaceCurrentItem(with: nil)
    }
}

@Suite("Media network path")
struct MediaNetworkPathTests {

    /// The path monitor reports on its own queue; a handler inferred
    /// main-actor-isolated traps on that first update (IsolationTests). The
    /// first update arrives within moments of starting, so a short wait is
    /// enough to have taken it.
    @MainActor
    @Test("The first path update arrives without trapping, and the policy reads it")
    func firstUpdate() async {
        let path = MediaNetworkPath.shared
        try? await Task.sleep(for: .seconds(1))
        let policy = path.policy(autoplay: false)
        #expect(policy.autoplayEnabled == false)
        #expect(policy.isConstrainedNetwork == path.isConstrained)
        #expect(policy.isExpensiveNetwork == path.isExpensive)
    }
}
