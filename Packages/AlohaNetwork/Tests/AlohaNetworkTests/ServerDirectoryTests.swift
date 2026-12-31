// SPDX-License-Identifier: MIT

import AlohaModels
import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import AlohaNetwork

/// The files every Aloha client tests its reader with, signed with keys made
/// for them.
private enum Vectors {
    static let all: [String: String] = {
        guard
            let url = Bundle.module.url(forResource: "directory-vectors", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }()

    static func file(_ name: String) throws -> Data {
        Data(try #require(all[name]).utf8)
    }

    static var roots: [String: String] { ["root": all["root"] ?? ""] }

    /// One of the directory's real files, as it was on 31 December 2026.
    static func live(_ name: String) throws -> Data {
        try Data(
            contentsOf: #require(
                Bundle.module.url(forResource: "directory-live-\(name)", withExtension: "json")))
    }
}

/// A directory of the test's own, for what the shared files do not cover.
private struct Signer {
    let root = Curve25519.Signing.PrivateKey()
    let first = Curve25519.Signing.PrivateKey()
    let second = Curve25519.Signing.PrivateKey()

    var roots: [String: String] { ["root": Self.text(root)] }

    private static func text(_ key: Curve25519.Signing.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64URLEncodedString()
    }

    /// A key set that names `first`, as "a".
    func keys(serial: Int = 1, status: String = "active", notAfter: String? = nil) throws -> Data {
        var key: [String: Any] = [
            "kid": "a", "alg": "Ed25519", "status": status, "public_key": Self.text(first),
        ]
        key["not_after"] = notAfter
        return try sign(["list": "keys", "serial": serial, "keys": [key]], by: ["root": root])
    }

    func servers(
        serial: Int = 1, _ entries: [Any] = [["domain": "one.example"]], issued: String? = nil,
        by keys: [String: Curve25519.Signing.PrivateKey]? = nil
    ) throws -> Data {
        var payload: [String: Any] = ["list": "servers", "serial": serial, "entries": entries]
        payload["issued_at"] = issued
        return try sign(payload, by: keys ?? ["a": first])
    }

    private func sign(
        _ content: [String: Any], by keys: [String: Curve25519.Signing.PrivateKey]
    ) throws -> Data {
        let payload = content.merging(["version": 1, "issued_at": "2026-12-15T08:00:00Z"]) {
            own, _ in own
        }
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        return try JSONSerialization.data(withJSONObject: [
            "payload": bytes.base64URLEncodedString(),
            "signatures": keys.map { id, key in
                [
                    "kid": id, "alg": "Ed25519",
                    "sig": (try? key.signature(for: bytes))?.base64URLEncodedString() ?? "",
                ]
            },
        ])
    }
}

/// A directory whose files can be swapped, taken offline, and counted.
private final class StubDirectory: HTTPTransport {
    struct State {
        var files: [String: Data] = [:]
        var isOffline = false
        var requests: [URLRequest] = []
    }
    let state = Mutex(State())

    init(keys: String = "keys", servers: String = "servers") throws {
        try serve(keys: keys, servers: servers)
    }

    init(keys: Data, servers: Data) {
        serve(keys: keys, servers: servers)
    }

    func serve(keys: String, servers: String) throws {
        serve(keys: try Vectors.file(keys), servers: try Vectors.file(servers))
    }

    func serve(keys: Data, servers: Data) {
        state.withLock { $0.files = ["keys.json": keys, "servers.json": servers] }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        return try state.withLock { state in
            state.requests.append(request)
            guard !state.isOffline else { throw URLError(.notConnectedToInternet) }
            let data = state.files[url.lastPathComponent]
            let tag = data.map { "\"\($0.hashValue)\"" }
            let unchanged = tag != nil && request.value(forHTTPHeaderField: "If-None-Match") == tag
            let status = data == nil ? 404 : unchanged ? 304 : 200
            let response = try #require(
                HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil,
                    headerFields: tag.map { ["ETag": $0] }))
            return (unchanged ? Data() : data ?? Data(), response)
        }
    }
}

@Suite("The Aloha Directory's list")
struct ServerDirectoryTests {
    private let now = Date(timeIntervalSince1970: 1_797_724_800)  // 2026-12-20

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "directory-\(UUID().uuidString)")
    }

    private func directory(
        _ stub: StubDirectory, roots: [String: String] = Vectors.roots, file: URL? = nil,
        now: Date? = nil
    ) -> ServerDirectory {
        let now = now ?? self.now
        return ServerDirectory(transport: stub, roots: roots, file: file, now: { now })
    }

    private func servers(_ entries: [Any]) async throws -> [DirectoryServer] {
        let signer = Signer()
        let stub = StubDirectory(keys: try signer.keys(), servers: try signer.servers(entries))
        return try await directory(stub, roots: signer.roots).servers().servers
    }

    @Test("A signed list is read, and an entry that makes no sense hides no other")
    func reads() async throws {
        let list = try await directory(try StubDirectory()).servers()
        #expect(
            list.servers.map(\.domain) == [
                "cloud.example", "small.example", "full.example", "closed.example",
            ])
        let server = try #require(list.servers.first)
        #expect(server.name == "Example Social")
        #expect(server.hostingRegion == "DE")
        #expect(server.operatorRegion == "NL")
        #expect(server.operatorName == "Example e.V.")
        #expect(server.operatorWebsite?.absoluteString == "https://example.org/")
        #expect(server.rules == ["Be kind.", "No spam."])
        #expect(server.moderators == 4)
        #expect(server.responseHours == 24)
        #expect(server.minimumAge == 16)
        #expect(server.storageMegabytes == 2048)
        #expect(server.needsApproval)
        #expect(server.needsEmail)
        #expect(server.places == .plenty)
        #expect(server.termsURL?.absoluteString == "https://cloud.example/terms")
    }

    @Test("Only servers taking people are offered: language first, then featured ones")
    func offers() async throws {
        let list = try await directory(try StubDirectory()).servers()
        #expect(
            list.offer(language: "de", region: "").map(\.domain)
                == ["cloud.example", "small.example"])
        #expect(
            list.offer(language: "en", region: "DE").map(\.domain)
                == ["small.example", "cloud.example"])
    }

    @Test(
        "A list nobody known signed, or that is not a server list, is refused",
        arguments: ["serversUnknown", "serversAltered", "serversFuture", "searchList"])
    func refuses(_ name: String) async throws {
        await #expect(throws: ServerDirectory.Failure.self) {
            try await directory(try StubDirectory(servers: name)).servers()
        }
    }

    @Test("Keys are only taken from the root pinned in the app")
    func pinned() async throws {
        let stub = try StubDirectory()
        await #expect(throws: ServerDirectory.Failure.self) {
            _ = try await ServerDirectory(transport: stub, file: nil, now: { now }).servers()
        }
        #expect(ServerDirectory.rootKeys.values.allSatisfy { SignedList.publicKey($0) != nil })
    }

    @Test("The list is kept for later launches, and asked for only when it changed")
    func keeps() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let stub = try StubDirectory()
        _ = try await directory(stub, file: file).servers()

        #expect(try await directory(stub, file: file).servers().serial == 5)
        let last = try #require(stub.state.withLock { $0.requests.last })
        #expect(last.value(forHTTPHeaderField: "If-None-Match") != nil)

        stub.state.withLock { $0.isOffline = true }
        #expect(try await directory(stub, file: file).servers().serial == 5)
        // Four months later the kept list recommends nobody.
        await #expect(throws: ServerDirectory.Failure.self) {
            try await directory(stub, file: file, now: now.addingTimeInterval(120 * 86_400))
                .servers()
        }
    }

    @Test("An older or altered list never replaces a newer one")
    func neverGoesBack() async throws {
        let stub = try StubDirectory()
        let directory = directory(stub)
        _ = try await directory.servers()
        for name in ["serversOlder", "serversAltered"] {
            try stub.serve(keys: "keys", servers: name)
            #expect(try await directory.servers().serial == 5, "\(name)")
        }
    }

    @Test("Revoking a key drops the list it signed, however new that list claims to be")
    func revoked() async throws {
        let stub = try StubDirectory()
        let directory = directory(stub)
        // What a stolen key can do until it is revoked.
        try stub.serve(keys: "keys", servers: "serversForged")
        #expect(try await directory.servers().servers.map(\.domain) == ["forged.example"])
        try stub.serve(keys: "keysRotated", servers: "serversForged")
        await #expect(throws: ServerDirectory.Failure.self) { try await directory.servers() }
        try stub.serve(keys: "keysRotated", servers: "serversRotated")
        #expect(try await directory.servers().servers.map(\.domain) == ["real.example"])
        // The old key set does not come back either.
        try stub.serve(keys: "keys", servers: "servers")
        #expect(try await directory.servers().servers.map(\.domain) == ["real.example"])
    }

    @Test("Revoking the only key drops the kept list for good, and no older key set revives it")
    func onlyKeyRevoked() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let signer = Signer()
        let trusted = try signer.keys(serial: 1)
        let stub = StubDirectory(keys: trusted, servers: try signer.servers(serial: 1_000_000))
        func launch() -> ServerDirectory { directory(stub, roots: signer.roots, file: file) }
        #expect(try await launch().servers().servers.count == 1)

        let revoked = try signer.keys(serial: 2, status: "revoked")
        for keys in [revoked, trusted] {
            stub.serve(keys: keys, servers: try signer.servers(serial: 1_000_000))
            await #expect(throws: ServerDirectory.Failure.self) { try await launch().servers() }
        }
        stub.state.withLock { $0.isOffline = true }
        await #expect(throws: ServerDirectory.Failure.self) { try await launch().servers() }
    }

    @Test("A key counts until its not_after, for the list kept from before as well")
    func notAfter() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let signer = Signer()
        let stub = StubDirectory(
            keys: try signer.keys(notAfter: "2026-12-21T00:00:00Z"), servers: try signer.servers())
        func launch(after days: Double) -> ServerDirectory {
            directory(
                stub, roots: signer.roots, file: file, now: now.addingTimeInterval(days * 86_400))
        }
        #expect(try await launch(after: 0).servers().servers.count == 1)
        await #expect(throws: ServerDirectory.Failure.self) {
            try await launch(after: 2).servers()
        }
        // An end nobody can read is no reason to trust the key.
        let unreadable = StubDirectory(
            keys: try signer.keys(notAfter: "soon"), servers: try signer.servers())
        await #expect(throws: ServerDirectory.Failure.self) {
            try await directory(unreadable, roots: signer.roots).servers()
        }
    }

    @Test("While keys rotate, one signature from a trusted key is enough")
    func twoSignatures() async throws {
        let signer = Signer()
        let stub = StubDirectory(
            keys: try signer.keys(),
            servers: try signer.servers(by: ["a": signer.first, "b": signer.second]))
        #expect(try await directory(stub, roots: signer.roots).servers().servers.count == 1)
    }

    @Test("A list serves for 90 days, and may be five minutes ahead of this clock")
    func age() async throws {
        let signer = Signer()
        let stub = StubDirectory(
            keys: try signer.keys(), servers: try signer.servers(issued: "2026-12-20T00:00:00Z"))
        func listed(after seconds: TimeInterval) async -> Bool {
            let directory = directory(
                stub, roots: signer.roots, now: now.addingTimeInterval(seconds))
            return (try? await directory.servers()) != nil
        }
        #expect(await listed(after: -4 * 60))
        #expect(await !listed(after: -6 * 60))
        #expect(await listed(after: 90 * 86_400))
        #expect(await !listed(after: 90 * 86_400 + 60))
    }

    @Test("A clock set back does not make the app forget how new its list is")
    func clockSetBack() async throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let stub = try StubDirectory()
        _ = try await directory(stub, file: file).servers()

        let earlier = now.addingTimeInterval(-30 * 86_400)
        #expect(try await directory(stub, file: file, now: earlier).servers().serial == 5)
        try stub.serve(keys: "keys", servers: "serversOlder")
        #expect(try await directory(stub, file: file).servers().serial == 5)
    }

    @Test("A file larger than the directory promises is refused")
    func size() async throws {
        let signer = Signer()
        let list = try signer.servers()
        let stub = StubDirectory(
            keys: try signer.keys(),
            servers: list + Data(repeating: UInt8(ascii: " "), count: 8_000_001 - list.count))
        await #expect(throws: ServerDirectory.Failure.self) {
            try await directory(stub, roots: signer.roots).servers()
        }
        stub.serve(
            keys: try signer.keys(),
            servers: list + Data(repeating: UInt8(ascii: " "), count: 8_000_000 - list.count))
        #expect(try await directory(stub, roots: signer.roots).servers().servers.count == 1)
    }

    @Test("The directory's real files are signed under the root pinned in the app")
    func live() async throws {
        let stub = StubDirectory(
            keys: try Vectors.live("keys"), servers: try Vectors.live("servers"))
        let list = try await directory(
            stub, roots: ServerDirectory.rootKeys, now: Date(timeIntervalSince1970: 1_798_700_000)
        ).servers()
        #expect(list.servers.isEmpty)
    }

    @Test(
        "An entry without a plain host name is left out",
        arguments: [
            "https://a.example", "a.example/x", "a.example:8443", "user@a.example", "localhost",
            "192.168.1.20", "-a.example", "a..example", "a.-example", "exämple.org", "a.example.",
            "", "a b.example",
        ])
    func badDomain(_ domain: String) async throws {
        #expect(
            try await servers([["domain": domain], ["domain": "good.example"], ["name": "None"], 7])
                .map(\.domain) == ["good.example"])
    }

    @Test("Only links over https are kept")
    func links() async throws {
        let server = try #require(
            try await servers([
                [
                    "domain": "one.example", "terms_url": "http://one.example/terms",
                    "privacy_url": "https://one.example/privacy",
                    "operator": ["website": "javascript:alert(1)"],
                ]
            ]).first)
        #expect(server.termsURL == nil)
        #expect(server.privacyURL?.absoluteString == "https://one.example/privacy")
        #expect(server.operatorWebsite == nil)
    }

    @Test("Bluesky is supported only where the list says so")
    func bluesky() async throws {
        let servers = try await servers([
            ["domain": "yes.example", "atproto": ["enabled": true, "move_away": false]],
            ["domain": "no.example", "atproto": ["enabled": false]],
            ["domain": "silent.example", "atproto": [String: Any]()],
            ["domain": "missing.example"],
        ])
        #expect(servers.map(\.worksWithBluesky) == [true, false, false, false])
    }

    @Test("A list without servers is an answer, not a failure")
    func empty() async throws {
        let list = try await directory(try StubDirectory(servers: "serversEmpty")).servers()
        #expect(list.servers.isEmpty)
    }

    @Test("Nothing but the file asked for is told to the directory")
    func anonymous() async throws {
        let stub = try StubDirectory()
        _ = try await directory(stub).servers()
        let requests = stub.state.withLock { $0.requests }
        #expect(
            requests.map(\.url?.absoluteString) == [
                "https://directory.aloha.social/lists/v1/keys.json",
                "https://directory.aloha.social/lists/v1/servers.json",
            ])
        // `*`, because URLSession would name the person's languages itself.
        #expect(
            requests.allSatisfy {
                $0.allHTTPHeaderFields == ["Accept": "application/json", "Accept-Language": "*"]
            })
    }
}

@Suite("Creating an account on a server")
struct SignUpPageTests {
    private func outcome(
        _ json: String, base: String = "https://cloud.example/"
    ) throws
        -> ServerProbe.Outcome
    {
        let payload = try AlohaJSON.decoder.decode(
            InstancePayload.V2.self,
            from: Data(#"{"domain": "cloud.example", "registrations": \#(json)}"#.utf8))
        let base = try #require(URL(string: base))
        return ServerProbe.Outcome(
            apiBase: base, instance: InstanceDescription(v2: payload), nodeInfo: nil,
            winningCandidate: .init(rank: 1, base: base, explanation: ""), attempted: [])
    }

    @Test("The sign-up page is the server's own, over https, and only while it takes people")
    func page() throws {
        #expect(
            try outcome(#"{"enabled": true, "url": "https://cloud.example/signup"}"#)
                .signUpPage?.absoluteString == "https://cloud.example/signup")
        for refused in [
            #"{"enabled": false, "url": "https://cloud.example/signup"}"#,
            #"{"enabled": true, "url": "https://evil.example/signup"}"#,
            #"{"enabled": true, "url": "https://cloud.example.evil.example/signup"}"#,
            #"{"enabled": true, "url": "https://cloud.example@evil.example/signup"}"#,
            #"{"enabled": true, "url": "https://cloud.example:8443/signup"}"#,
            #"{"enabled": true, "url": "http://cloud.example/signup"}"#,
            #"{"enabled": true, "url": "javascript:alert(1)"}"#,
            #"{"enabled": true, "url": null}"#, #"{"enabled": true}"#,
        ] {
            #expect(try outcome(refused).signUpPage == nil, "\(refused)")
        }
    }

    @Test("Signing up goes on to the app's own authorisation")
    func returns() throws {
        let service = OAuthService(transport: URLSessionTransport())
        let base = try #require(URL(string: "https://cloud.example/"))
        let request = try #require(
            service.makeAuthorisationRequest(
                endpoints: .conventional(base: base), clientID: "a+b&c"))
        let page = try #require(URL(string: "https://cloud.example/signup?lang=de"))
        let url = try #require(service.signUpPage(page, continuing: request))
        let items = try #require(
            URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.map(\.name) == ["lang", "return"])
        #expect(items.last?.value == request.url.absoluteString)
        #expect(!url.absoluteString.contains("+"))
    }
}
