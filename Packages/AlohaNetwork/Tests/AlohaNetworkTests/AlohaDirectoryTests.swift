// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import AlohaNetwork

// MARK: - Test doubles

/// The signed files under `Fixtures/AlohaDirectory`: four servers signed with
/// a test root key, variants of them, and the real files of 31 December 2026.
private enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(
            Bundle.module.url(
                forResource: name, withExtension: "json", subdirectory: "Fixtures/AlohaDirectory"))
        return try Data(contentsOf: url)
    }

    static let rootKeys = ["test-root": "gTl3Dqh9F19Wo1Rmw0x-zMuNipG07jeiXfYPW4_Js5Q"]
    /// When the test lists were issued.
    static let issued = Date(timeIntervalSince1970: 1_794_621_724)
    static let day: TimeInterval = 24 * 60 * 60
}

/// Answers from a table that a test changes between two loads, and remembers
/// what it was asked.
private final class StubFetcher: DirectoryFetching {
    private struct State {
        var answers: [String: Data] = [:]
        var requests: [URL] = []
    }

    private let state = Mutex(State())

    init(keys: String? = nil, servers: String? = nil) throws {
        try serve(keys: keys, servers: servers)
    }

    var requests: [String] { state.withLock { $0.requests.map(\.absoluteString) } }

    func serve(keys: String? = nil, servers: String? = nil) throws {
        if let keys { answer(Self.lists + "keys.json", with: try Fixture.data(keys)) }
        if let servers { answer(Self.lists + "servers.json", with: try Fixture.data(servers)) }
    }

    func answer(_ url: String, with body: Data?) {
        state.withLock { $0.answers[url] = body }
    }

    func goOffline() { state.withLock { $0.answers = [:] } }

    static let lists = "https://directory.aloha.social/lists/v1/"

    func get(
        _ url: URL, limit: Int, followsRedirects: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        let body = state.withLock { state in
            state.requests.append(url)
            return state.answers[url.absoluteString]
        }
        guard let body else { throw URLError(.notConnectedToInternet) }
        guard body.count <= limit else { throw DirectoryFetchFailure.tooLarge }
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: body.isEmpty ? 404 : 200, httpVersion: nil, headerFields: nil)
        )
        return (body, response)
    }
}

/// Signs lists of its own, for what the fixtures do not cover.
private struct Signer {
    let root = Curve25519.Signing.PrivateKey()
    let first = Curve25519.Signing.PrivateKey()
    let second = Curve25519.Signing.PrivateKey()

    var rootKeys: [String: String] { ["root": encoded(root)] }

    func encoded(_ key: Curve25519.Signing.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64URLEncodedString()
    }

    func keys(serial: Int, _ keys: [[String: Any]]) throws -> Data {
        try envelope(["list": "keys", "serial": serial, "keys": keys], [("root", root)])
    }

    func key(
        _ id: String, _ key: Curve25519.Signing.PrivateKey, status: String = "active",
        notAfter: Any? = nil
    ) -> [String: Any] {
        var entry: [String: Any] = [
            "alg": "Ed25519", "kid": id, "public_key": encoded(key), "status": status,
        ]
        entry["not_after"] = notAfter
        return entry
    }

    func servers(
        serial: Int, _ entries: [Any] = [["domain": "one.example.org"]],
        by signers: [(String, Curve25519.Signing.PrivateKey)]
    ) throws -> Data {
        try envelope(["list": "servers", "serial": serial, "entries": entries], signers)
    }

    func envelope(
        _ content: [String: Any], _ signers: [(String, Curve25519.Signing.PrivateKey)]
    ) throws -> Data {
        let payload = content.merging([
            "version": 1, "issued_at": "2026-11-14T02:02:04Z",
            "expires_at": "2026-12-14T02:02:04Z",
        ]) { mine, _ in mine }
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        return try JSONSerialization.data(withJSONObject: [
            "payload": bytes.base64URLEncodedString(),
            "signatures": try signers.map { id, key in
                [
                    "kid": id, "alg": "Ed25519",
                    "sig": try key.signature(for: bytes).base64URLEncodedString(),
                ]
            },
        ])
    }
}

private func directory(
    _ fetcher: StubFetcher, storage: any DirectoryListStorage = MemoryDirectoryListStorage(),
    rootKeys: [String: String] = Fixture.rootKeys, at now: Date = Fixture.issued
) -> AlohaDirectory {
    AlohaDirectory(fetcher: fetcher, storage: storage, rootKeys: rootKeys, now: { now })
}

private func servers(_ entries: String) throws -> [DirectoryServer] {
    try JSONDecoder().decode([DirectoryServer].self, from: Data(entries.utf8))
}

// MARK: - Verification

@Suite("The signed list of the Aloha Directory")
struct AlohaDirectoryTests {
    @Test("A valid list is accepted, from the two addresses and no other")
    func validList() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        let listing = try await directory(fetcher).servers()

        #expect(
            listing.servers.map(\.name) == ["Atelier", "Full House", "Hallo Hamburg", "The Reef"])
        #expect(listing.servers.map(\.supportsBluesky) == [true, false, true, false])
        #expect(listing.isCurrent && !listing.isExpired)
        #expect(
            fetcher.requests == [
                StubFetcher.lists + "keys.json", StubFetcher.lists + "servers.json",
            ]
        )
    }

    @Test("Nothing is fetched before a screen asks")
    func nothingAtStart() throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        _ = directory(fetcher)
        #expect(fetcher.requests.isEmpty)
    }

    @Test("A list whose payload was changed is refused, after one more try, and not shown")
    func tampered() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers-tampered")
        let storage = MemoryDirectoryListStorage()
        await #expect(throws: AlohaDirectory.LoadFailure.unverified) {
            try await directory(fetcher, storage: storage).servers()
        }
        #expect(fetcher.requests.count == 4)
        #expect(storage.envelope(of: .servers) == nil)
    }

    @Test("The kept list stays in use when the next one does not verify, marked as not current")
    func tamperedAfterValid() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        let directory = directory(fetcher)
        _ = try await directory.servers()
        try fetcher.serve(servers: "servers-tampered")
        let listing = try await directory.servers()
        #expect(listing.servers.count == 4)
        #expect(!listing.isCurrent)
    }

    @Test("A key set signed by another root key is refused")
    func wrongRoot() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        await #expect(throws: AlohaDirectory.LoadFailure.unverified) {
            try await directory(fetcher, rootKeys: DirectoryRootKeys.aloha).servers()
        }
        // The right id does not help a wrong key.
        let otherKey = try #require(DirectoryRootKeys.aloha.values.first)
        await #expect(throws: AlohaDirectory.LoadFailure.unverified) {
            try await directory(fetcher, rootKeys: ["test-root": otherKey]).servers()
        }
    }

    @Test("A lower serial is refused after a higher one, also by the next launch")
    func replay() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers-older")
        let storage = MemoryDirectoryListStorage()
        // On its own it is a perfectly good list.
        #expect(try await directory(fetcher).servers().isCurrent)

        try fetcher.serve(servers: "servers")
        let newest = try await directory(fetcher, storage: storage).servers()
        #expect(newest.isCurrent)

        try fetcher.serve(servers: "servers-older")
        let relaunched = try await directory(fetcher, storage: storage).servers()
        #expect(!relaunched.isCurrent)
        #expect(relaunched.issuedAt == newest.issuedAt)
        #expect(storage.envelope(of: .servers) == (try Fixture.data("servers")))
    }

    @Test("The same list again is current, not a replay")
    func unchanged() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        let directory = directory(fetcher)
        _ = try await directory.servers()
        #expect(try await directory.servers().isCurrent)
        #expect(fetcher.requests.count == 4)
    }

    @Test("A key set that revokes the list's key drops the kept list")
    func revoked() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        let storage = MemoryDirectoryListStorage()
        let directory = directory(fetcher, storage: storage)
        _ = try await directory.servers()

        try fetcher.serve(keys: "keys-revoked")
        await #expect(throws: AlohaDirectory.LoadFailure.unverified) {
            try await directory.servers()
        }
        #expect(storage.envelope(of: .servers) == nil)

        // The older key set, which still trusts the key, does not come back.
        try fetcher.serve(keys: "keys")
        await #expect(throws: AlohaDirectory.LoadFailure.unverified) {
            try await directory.servers()
        }
    }

    @Test("A forged list with a huge serial does not outlive the key that signed it")
    func forgedSerial() async throws {
        let signer = Signer()
        let fetcher = try StubFetcher()
        let directory = directory(fetcher, rootKeys: signer.rootKeys)
        func serve(keys: Data, servers: Data) {
            fetcher.answer(StubFetcher.lists + "keys.json", with: keys)
            fetcher.answer(StubFetcher.lists + "servers.json", with: servers)
        }

        serve(
            keys: try signer.keys(serial: 1, [signer.key("a", signer.first)]),
            servers: try signer.servers(
                serial: 999_999, [["domain": "forged.example.org"]], by: [("a", signer.first)]))
        #expect(try await directory.servers().servers.map(\.domain) == ["forged.example.org"])

        serve(
            keys: try signer.keys(
                serial: 2,
                [signer.key("a", signer.first, status: "revoked"), signer.key("b", signer.second)]),
            servers: try signer.servers(serial: 5, by: [("b", signer.second)]))
        let genuine = try await directory.servers()
        #expect(genuine.isCurrent)
        #expect(genuine.servers.map(\.domain) == ["one.example.org"])
    }

    @Test("While keys rotate, one signature from a trusted key is enough")
    func twoSignatures() async throws {
        let signer = Signer()
        let fetcher = try StubFetcher()
        fetcher.answer(
            StubFetcher.lists + "keys.json",
            with: try signer.keys(serial: 1, [signer.key("b", signer.second)]))
        fetcher.answer(
            StubFetcher.lists + "servers.json",
            with: try signer.servers(serial: 1, by: [("a", signer.first), ("b", signer.second)]))
        #expect(try await directory(fetcher, rootKeys: signer.rootKeys).servers().isCurrent)
    }

    @Test(
        "A key is trusted only until its not_after, and never with one that cannot be read",
        arguments: [
            ("2026-11-15T00:00:00Z", true), ("2026-11-13T00:00:00Z", false), ("soon", false),
        ])
    func notAfter(date: String, isTrusted: Bool) throws {
        let signer = Signer()
        let keys = try DirectoryListVerifier().keySet(
            try signer.keys(serial: 1, [signer.key("a", signer.first, notAfter: date)]),
            rootKeys: signer.rootKeys, acceptance: .new(after: 0, now: Fixture.issued))
        #expect(keys.trustedKeys(at: Fixture.issued).isEmpty != isTrusted)
    }

    @Test("Past its end the list is marked as old; past 90 days it is not shown")
    func age() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        let storage = MemoryDirectoryListStorage()
        func listing(after days: Double) async throws -> AlohaDirectory.Listing {
            try await directory(
                fetcher, storage: storage, at: Fixture.issued + days * Fixture.day
            ).servers()
        }

        #expect(try await listing(after: 29).isExpired == false)
        #expect(try await listing(after: 89).isExpired)
        await #expect(throws: AlohaDirectory.LoadFailure.outdated) {
            try await listing(after: 91)
        }
        fetcher.goOffline()
        #expect(try await listing(after: 89).isCurrent == false)
        await #expect(throws: AlohaDirectory.LoadFailure.unreachable) {
            try await listing(after: 91)
        }
    }

    @Test("A list from the future is refused, five minutes of clock difference are not")
    func future() async throws {
        let fetcher = try StubFetcher(keys: "keys", servers: "servers")
        #expect(try await directory(fetcher, at: Fixture.issued - 200).servers().isCurrent)
        await #expect(throws: AlohaDirectory.LoadFailure.unverified) {
            try await directory(fetcher, at: Fixture.issued - 400).servers()
        }
    }

    @Test("The directory's real files verify against the pinned key, and list nobody yet")
    func liveFiles() async throws {
        let fetcher = try StubFetcher(keys: "live-keys", servers: "live-servers")
        let listing = try await AlohaDirectory(
            fetcher: fetcher, storage: MemoryDirectoryListStorage(),
            now: { Date(timeIntervalSince1970: 1_798_700_000) }
        ).servers()
        #expect(listing.isCurrent)
        #expect(listing.servers.isEmpty)
    }

    @Test("Offline with nothing kept is a failure of its own")
    func offline() async throws {
        await #expect(throws: AlohaDirectory.LoadFailure.unreachable) {
            try await directory(try StubFetcher()).servers()
        }
    }

    @Test("The wrong list, another version and an oversized envelope are refused")
    func envelopeRules() throws {
        let signer = Signer()
        let verifier = DirectoryListVerifier()
        let trusted = ["a": signer.encoded(signer.first)]
        let new = DirectoryListVerifier.Acceptance.new(after: 0, now: Fixture.issued)
        func list(_ content: [String: Any]) throws -> Data {
            try signer.envelope(
                ["list": "servers", "serial": 1, "entries": [Any]()].merging(content) { $1 },
                [("a", signer.first)])
        }

        #expect(
            try verifier.serverList(try list([:]), listKeys: trusted, acceptance: new).servers
                .isEmpty)
        for (content, failure) in [
            (["list": "search"], DirectoryListVerifier.Failure.wrongList),
            (["version": 2], .wrongList), (["serial": 0], .malformed),
            (["issued_at": "yesterday"], .malformed),
        ] as [([String: Any], DirectoryListVerifier.Failure)] {
            #expect(throws: failure) {
                try verifier.serverList(try list(content), listKeys: trusted, acceptance: new)
            }
        }
        #expect(throws: DirectoryListVerifier.Failure.tooLarge) {
            try verifier.signedPayload(
                of: Data(count: DirectoryListVerifier.maximumEnvelopeBytes + 1), trustedKeys: [:])
        }
        #expect(throws: DirectoryListVerifier.Failure.malformed) {
            try verifier.signedPayload(of: Data("{}".utf8), trustedKeys: [:])
        }
    }
}

// MARK: - Entries

@Suite("A server of the Aloha Directory")
struct DirectoryServerTests {
    @Test("Bluesky is supported only where the list says a plain yes")
    func bluesky() throws {
        let read = try servers(
            """
            [{"domain": "yes.example.org", "atproto": {"enabled": true}},
             {"domain": "no.example.org", "atproto": {"enabled": false}},
             {"domain": "missing.example.org"},
             {"domain": "odd.example.org", "atproto": {"enabled": "true"}}]
            """)
        #expect(read.map(\.supportsBluesky) == [true, false, false, false])
    }

    @Test("Joining follows open first, then the language, featured, weight, and the name")
    func order() {
        let closed = DirectoryServer(
            domain: "a.example", name: "A closed", languages: ["de"], isSignupOpen: false,
            isFeatured: true, weight: 2)
        let full = DirectoryServer(
            domain: "b.example", name: "B full", languages: ["de"], capacity: .full)
        let featured = DirectoryServer(domain: "c.example", name: "C", isFeatured: true)
        let heavy = DirectoryServer(domain: "d.example", name: "D", weight: 2, balance: 0.75)
        let light = DirectoryServer(domain: "e.example", name: "E", weight: 1.2)
        let second = DirectoryServer(domain: "g.example", name: "Name 10")
        let first = DirectoryServer(domain: "h.example", name: "Name 9")
        let german = DirectoryServer(domain: "z.example", name: "Z", languages: ["de-AT"])

        let sorted = DirectoryServer.ordered(
            [closed, full, second, first, light, heavy, featured, german], language: "de_DE")
        #expect(
            sorted.map(\.name) == ["Z", "C", "D", "E", "Name 9", "Name 10", "A closed", "B full"])
    }

    @Test("The fixtures in order for a German and an English reader")
    func fixtureOrder() async throws {
        let list = try await directory(try StubFetcher(keys: "keys", servers: "servers"))
            .servers().servers
        #expect(
            DirectoryServer.ordered(list, language: "de").map(\.name)
                == ["Hallo Hamburg", "Atelier", "The Reef", "Full House"])
        #expect(
            DirectoryServer.ordered(list, language: "fr-CA").map(\.name)
                == ["Atelier", "Hallo Hamburg", "The Reef", "Full House"])
    }

    @Test(
        "An entry without a plain host name is dropped",
        arguments: [
            "https://a.example", "a.example/x", "a.example:8443", "user@a.example", "localhost",
            "192.168.1.20", "-a.example", "a..example", "exämple.org", "a.example.", "",
            "a b.example",
        ])
    func badDomain(domain: String) throws {
        let signer = Signer()
        let list = try DirectoryListVerifier().serverList(
            try signer.servers(
                serial: 1, [["domain": domain], ["domain": "good.example"], ["name": "None"], 7],
                by: [("a", signer.first)]),
            listKeys: ["a": signer.encoded(signer.first)],
            acceptance: .new(after: 0, now: Fixture.issued))
        #expect(list.servers.map(\.domain) == ["good.example"])
    }

    @Test("Only https links are kept")
    func links() throws {
        let read = try servers(
            """
            [{"domain": "one.example", "terms_url": "http://one.example/terms",
              "privacy_url": "https://one.example/privacy"},
             {"domain": "two.example", "terms_url": "javascript:alert(1)",
              "privacy_url": "https://one.example@evil.example/"}]
            """)
        #expect(read[0].termsURL == nil)
        #expect(read[0].privacyURL?.absoluteString == "https://one.example/privacy")
        #expect(read[1].termsURL == nil)
        #expect(read[1].privacyURL == nil)
    }

    @Test("Text is one plain line of limited length, without direction overrides")
    func text() throws {
        let long = String(repeating: "word ", count: 500)
        let read = try servers(
            """
            [{"domain": "one.example", "name": "  Two\\n lines\\u202E ", "description": "\(long)",
              "long_description": "First\\n\\n\\n\\nsecond\\u0000 <b>bold</b>"},
             {"domain": "two.example", "name": 5, "languages": ["de", 7, "x", "pt-BR", "de"],
              "region": {"hosting": "Germany"}, "min_age": -3, "weight": 90}]
            """)
        #expect(read[0].name == "Two lines")
        #expect(read[0].summary.count == 300)
        #expect(read[0].longDescription == "First\n\nsecond <b>bold</b>")
        #expect(read[1].name == "two.example")
        #expect(read[1].languages == ["de", "pt-BR"])
        #expect(read[1].country == nil && read[1].minimumAge == nil)
        #expect(read[1].weight == 2)
    }

    @Test("Full, closed and unavailable servers cannot be joined")
    func joining() throws {
        let read = try servers(
            """
            [{"domain": "a.example", "signup": {"state": "open", "capacity": "few"}},
             {"domain": "b.example", "signup": {"state": "open", "capacity": "full"}},
             {"domain": "c.example", "signup": {"state": "closed", "capacity": "some"}},
             {"domain": "d.example", "signup": {"state": "unavailable", "capacity": "some"}},
             {"domain": "e.example"}]
            """)
        #expect(read.map(\.canBeJoined) == [true, false, false, false, false])
        #expect(read.map(\.capacity) == [.few, .full, .available, .available, nil])
    }
}

// MARK: - Joining

@Suite("Asking a listed server whether it takes new accounts")
struct DirectorySignupTests {
    private let server = DirectoryServer(domain: "one.example", name: "One")

    private func signup(_ body: String?, prefix: String = "") async throws -> AlohaDirectory.Signup
    {
        let fetcher = try StubFetcher()
        if !prefix.isEmpty {
            fetcher.answer("https://one.example/api/v2/instance", with: Data())
        }
        fetcher.answer(
            "https://one.example/\(prefix)api/v2/instance", with: body.map { Data($0.utf8) })
        return await directory(fetcher).signup(at: server)
    }

    @Test("Open, with the server's own sign-up page")
    func open() async throws {
        let body =
            #"{"registrations": {"enabled": true, "url": "https://one.example/apps/social/signup"}}"#
        let page = URL(string: "https://one.example/apps/social/signup")
        #expect(try await signup(body) == .open(page: page))
        #expect(try await signup(body, prefix: "index.php/apps/social/") == .open(page: page))
    }

    @Test(
        "A page that is not on that server over https is not opened",
        arguments: [
            "http://one.example/signup", "https://evil.example/signup",
            "https://one.example.evil.example/", "https://one.example:8443/signup",
            "https://one.example@evil.example/", "/signup", "",
        ])
    func foreignPage(page: String) async throws {
        #expect(
            try await signup(#"{"registrations": {"enabled": true, "url": "\#(page)"}}"#)
                == .open(page: nil))
    }

    @Test("Closed by now, not answering, and not saying")
    func notOpen() async throws {
        #expect(
            try await signup(#"{"registrations": {"enabled": false, "url": null}}"#) == .closed)
        #expect(try await signup(nil) == .unreachable)
        #expect(try await signup("<html>") == .unreachable)
        #expect(try await signup(#"{"domain": "one.example"}"#) == .unreachable)
    }
}

// MARK: - The requests themselves

/// Answers `DirectorySession` without a network.
private final class DirectoryProtocol: URLProtocol, @unchecked Sendable {
    static let seen = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        Self.seen.withLock { $0.append(request) }
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Set-Cookie": "id=1"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 65, count: 100))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Requests to the directory", .serialized)
struct DirectorySessionTests {
    private var session: DirectorySession {
        let configuration = URLSessionConfiguration.directory
        configuration.protocolClasses = [DirectoryProtocol.self]
        return DirectorySession(configuration: configuration)
    }

    @Test("They carry no cookie, and not the person's languages")
    func anonymous() async throws {
        let configuration = URLSessionConfiguration.directory
        #expect(configuration.httpCookieStorage == nil && !configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil && configuration.urlCredentialStorage == nil)

        let url = try #require(URL(string: "https://one.example/list"))
        DirectoryProtocol.seen.withLock { $0 = [] }
        for _ in 0..<2 { _ = try await session.get(url, limit: 100, followsRedirects: false) }
        for request in DirectoryProtocol.seen.withLock({ $0 }) {
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "If-None-Match") == nil)
            #expect(request.value(forHTTPHeaderField: "Accept-Language") == "*")
        }
    }

    @Test("A body longer than its limit is refused")
    func limit() async throws {
        let url = try #require(URL(string: "https://one.example/list"))
        #expect(try await session.get(url, limit: 100, followsRedirects: false).0.count == 100)
        await #expect(throws: DirectoryFetchFailure.tooLarge) {
            try await session.get(url, limit: 99, followsRedirects: false)
        }
    }

    @Test("A redirect is followed only to the same host, over https")
    func redirects() {
        func isAllowed(_ target: String) -> Bool {
            SameHostRedirects.isAllowed(
                from: URL(string: "https://one.example/a"), to: URL(string: target))
        }
        #expect(isAllowed("https://ONE.example/b"))
        #expect(!isAllowed("http://one.example/b"))
        #expect(!isAllowed("https://www.one.example/b"))
        #expect(!isAllowed("https://192.168.1.1/b"))
    }
}
