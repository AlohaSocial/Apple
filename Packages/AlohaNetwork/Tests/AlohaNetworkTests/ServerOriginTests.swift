// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaNetwork

/// What the app trusts a server by is where it reached it, never what the
/// server says about itself.
@Suite("Server origins")
struct ServerOriginTests {
    @Test("A server's key is its host, and its port when that is not the default")
    func serverKey() {
        func key(_ string: String) -> String? { URL(string: string)?.serverKey }
        #expect(key("https://Mastodon.Social/") == "mastodon.social")
        #expect(key("https://mastodon.social:443/api/") == "mastodon.social")
        #expect(key("http://nas.local:80/") == "nas.local")
        #expect(
            key("https://cloud.example.com:8443/index.php/apps/social/")
                == "cloud.example.com:8443")
        #expect(key("http://192.168.1.20:8080/") == "192.168.1.20:8080")
        // http and https on one host are one server.
        #expect(key("http://nas.local/") == key("https://nas.local/"))
        #expect(key("file:///tmp/x") == nil)
    }

    private let mastodon = URL(string: "https://mastodon.social/")!

    private func socket(
        _ announced: String, apiBase: URL? = nil, accountHost: String = "mastodon.social"
    ) -> String? {
        ServerProbe.streamingSocket(
            for: URL(string: announced)!, apiBase: apiBase ?? mastodon,
            accountHost: accountHost)?.absoluteString
    }

    @Test("Streaming goes to the account's own server, and to subdomains of it")
    func streamingOnOwnServer() {
        #expect(socket("wss://mastodon.social") == "wss://mastodon.social")
        #expect(socket("wss://streaming.mastodon.social/") == "wss://streaming.mastodon.social/")
        #expect(socket("https://streaming.mastodon.social") == "wss://streaming.mastodon.social")
        #expect(socket("wss://Mastodon.Social:4000") != nil)
    }

    @Test("Streaming never carries the token to another server")
    func streamingElsewhereIsRefused() {
        #expect(socket("wss://evil.example") == nil)
        #expect(socket("wss://mastodon.social.evil.example") == nil)
        #expect(socket("wss://evilmastodon.social") == nil)
        // A domain the server claims for itself is not enough on its own.
        #expect(socket("wss://victim.social", accountHost: "victim.social") == nil)
        #expect(socket("wss://streaming.victim.social", accountHost: "victim.social") == nil)
    }

    @Test("Streaming over a public host is always TLS")
    func streamingRequiresTLS() {
        #expect(socket("ws://mastodon.social") == nil)
        #expect(socket("http://mastodon.social") == nil)
        #expect(socket("ftp://mastodon.social") == nil)

        // A plain-http server on the local network streams in plain too,
        // but only on the very same host.
        let nas = URL(string: "http://192.168.1.20/index.php/apps/social/")!
        #expect(socket("ws://192.168.1.20", apiBase: nas, accountHost: "192.168.1.20") != nil)
        #expect(socket("ws://192.168.1.21", apiBase: nas, accountHost: "192.168.1.20") == nil)
        #expect(socket("ws://x.192.168.1.20", apiBase: nas, accountHost: "192.168.1.20") == nil)
    }

    @Test("A web interface on a subdomain of the handle domain may stream from that domain")
    func streamingUnderParentDomain() {
        let web = URL(string: "https://social.example.com/")!
        #expect(
            socket("wss://streaming.example.com", apiBase: web, accountHost: "example.com")
                == "wss://streaming.example.com")
        #expect(socket("wss://example.com", apiBase: web, accountHost: "example.com") != nil)
        // Only when that domain really is the API host's parent…
        #expect(
            socket("wss://streaming.other.test", apiBase: web, accountHost: "other.test")
                == nil)
        // …and not a bare top-level domain.
        #expect(socket("wss://evil.com", apiBase: web, accountHost: "com") == nil)
    }
}
