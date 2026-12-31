// SPDX-License-Identifier: MIT

import AlohaModels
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

    func serve(keys: String, servers: String) throws {
        let files = [
            "keys.json": try Vectors.file(keys), "servers.json": try Vectors.file(servers),
        ]
        state.withLock { $0.files = files }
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
        _ stub: StubDirectory, file: URL? = nil, now: Date? = nil
    ) -> ServerDirectory {
        let now = now ?? self.now
        return ServerDirectory(
            transport: stub, roots: Vectors.roots, file: file, now: { now })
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
        #expect(requests.allSatisfy { Array(($0.allHTTPHeaderFields ?? [:]).keys) == ["Accept"] })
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
