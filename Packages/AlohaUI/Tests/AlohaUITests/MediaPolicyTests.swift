// SPDX-License-Identifier: MIT
import AVFoundation
import AlohaMedia
import AlohaModels
import Foundation
import Synchronization
import Testing

@testable import AlohaUI

@Suite("Authenticated video source order")
struct AuthenticatedVideoSourceOrderTests {
    @Test("The progressive file precedes HLS when media needs a token")
    func authenticatedSourcesPreferProgressive() {
        let playlist = VideoSource(url: URL(fileURLWithPath: "/master.m3u8"), kind: .hlsLadder)
        let file = VideoSource(url: URL(fileURLWithPath: "/video.mp4"), kind: .progressive)
        let sources = [playlist, file]

        #expect(PlaybackReadiness.progressiveSourceURL(in: sources) == file.url)
        #expect(PlaybackReadiness.progressiveSourceURL(in: [playlist]) == nil)
        #expect(PlaybackReadiness.orderedSources(sources, authenticated: true) == [file, playlist])
        #expect(PlaybackReadiness.orderedSources(sources, authenticated: false) == sources)
    }
}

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

@Suite("Originals nobody asked for")
@MainActor
struct UnaskedOriginalTests {
    private let costly = [
        PlaybackPolicy(isExpensiveNetwork: true), PlaybackPolicy(isConstrainedNetwork: true),
    ]

    private func makeLoader() -> (ImageLoader, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "UnaskedOriginalTests-\(UUID().uuidString)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RefusingImageProtocol.self]
        let loader = ImageLoader(
            session: URLSession(configuration: configuration), diskDirectory: directory)
        return (loader, directory)
    }

    @Test("Live Text reads the preview on a costly network, the original elsewhere")
    func liveTextSource() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try #require(URL(string: "https://images.test/full.png"))
        let preview = try #require(URL(string: "https://images.test/small.png"))

        for policy in costly {
            #expect(
                await LiveTextSource.url(
                    original: original, preview: preview, policy: policy, loader: loader)
                    == preview)
        }
        #expect(
            await LiveTextSource.url(
                original: original, preview: preview, policy: PlaybackPolicy(), loader: loader)
                == original)
    }

    @Test("A HEIC is not downloaded over a costly network to look for a second eye")
    func spatialCheck() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try #require(URL(string: "https://images.test/\(UUID().uuidString).heic"))
        let json = #"{"id": "1", "type": "image", "url": "\#(url.absoluteString)"}"#
        let attachment = try AlohaJSON.decoder.decode(MediaAttachment.self, from: Data(json.utf8))

        for policy in costly {
            _ = await SpatialOriginal.previewFile(for: attachment, policy: policy, loader: loader)
        }
        #expect(!RefusingImageProtocol.wasAsked(for: url))

        _ = await SpatialOriginal.previewFile(
            for: attachment, policy: PlaybackPolicy(), loader: loader)
        #expect(RefusingImageProtocol.wasAsked(for: url))
    }
}

/// Notes what was asked for, and has none of it.
nonisolated private final class RefusingImageProtocol: URLProtocol {
    private static let asked = Mutex<Set<URL>>([])

    static func wasAsked(for url: URL) -> Bool { asked.withLock { $0.contains(url) } }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if let url = request.url { _ = Self.asked.withLock { $0.insert(url) } }
        client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
    }

    override func stopLoading() {}
}
