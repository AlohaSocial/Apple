// SPDX-License-Identifier: MIT
import AlohaModels
import Foundation
import Testing

@testable import AlohaUI

@Suite("Watch together addresses")
struct WatchTogetherTests {
    private let base = URL(string: "https://cloud.example/index.php/apps/social/")!

    @Test("A local video is shared by its file on the server")
    func localVideo() throws {
        let attachment = MediaAttachment(
            id: "m", type: .video, url: URL(string: "https://cloud.example/media/v.mp4"))
        let video = try #require(SharedVideo(attachment, apiBase: base))
        #expect(video.mediaURL.absoluteString == "https://cloud.example/media/v.mp4")
    }

    @Test("A federated video is shared by the server's copy")
    func federatedVideoCachedLocally() throws {
        let attachment = MediaAttachment(
            id: "m", type: .video, url: URL(string: "https://cloud.example/media/v.mp4"),
            remoteURL: URL(string: "https://video.elsewhere/files/v.mp4"))
        let video = try #require(SharedVideo(attachment, apiBase: base))
        #expect(video.mediaURL.host() == "cloud.example")
    }

    /// The origin's address sent everybody on the call to a server none of
    /// them chose (docs/06 §3).
    @Test("A federated video only the origin serves is not offered")
    func federatedVideoWithoutLocalCopy() {
        let onlyRemote = MediaAttachment(
            id: "m", type: .video, url: nil,
            remoteURL: URL(string: "https://video.elsewhere/files/v.mp4"))
        let originInURL = MediaAttachment(
            id: "m", type: .video, url: URL(string: "https://video.elsewhere/files/v.mp4"),
            remoteURL: URL(string: "https://video.elsewhere/files/v.mp4"))
        #expect(SharedVideo(onlyRemote, apiBase: base) == nil)
        #expect(SharedVideo(originInURL, apiBase: base) == nil)
    }

    @Test("A file over plain http is not offered")
    func plainHTTPIsNotOffered() {
        let attachment = MediaAttachment(
            id: "m", type: .video, url: URL(string: "http://cloud.example/media/v.mp4"))
        #expect(SharedVideo(attachment, apiBase: base) == nil)
    }

    @Test("A run from one https server is accepted from a peer")
    func peerRunAccepted() throws {
        let activity = try activity(
            "https://cloud.example/media/a.mp4", "https://cloud.example/media/b.mp4")
        #expect(activity.isAcceptableFromPeer)
    }

    /// The activity comes from another device, so what it points at is
    /// checked here rather than trusted.
    @Test(
        "A run a peer points anywhere else is declined",
        arguments: [
            ["http://cloud.example/media/a.mp4"],
            ["file:///etc/hosts"],
            ["https://user:secret@cloud.example/media/a.mp4"],
            ["https://cloud.example/media/a.mp4", "https://tracker.elsewhere/b.mp4"],
            [],
        ])
    func peerRunDeclined(addresses: [String]) throws {
        #expect(try !activity(addresses).isAcceptableFromPeer)
    }

    // MARK: - Helpers

    /// An activity as it arrives from a peer: decoded, not built through
    /// the checks this side runs when it shares.
    private func activity(_ addresses: String...) throws -> WatchTogetherActivity {
        try activity(addresses)
    }

    private func activity(_ addresses: [String]) throws -> WatchTogetherActivity {
        let videos = addresses.map { ["mediaURL": $0, "author": "", "text": ""] }
        let json = try JSONSerialization.data(withJSONObject: videos)
        let decoded = try JSONDecoder().decode([SharedVideo].self, from: json)
        return WatchTogetherActivity(kind: .shorts, videos: decoded, startIndex: 0)
    }
}
