// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

/// Finding a server with free accounts, and creating one there.
@Suite("Servers with free accounts")
@MainActor
struct FindServerTests {
    private func environment(
        trusting roots: [String: String] = MockDirectory.rootKeys
    )
        -> AppEnvironment
    {
        let server = MockAPIServer(configuration: .nextcloudSocialWithRewrite)
        return AppEnvironment(
            container: StoreContainer.make(inMemory: true), transport: server,
            credentials: CredentialStore(inMemory: true),
            directory: ServerDirectory(transport: server, roots: roots, file: nil))
    }

    private func servers(_ environment: AppEnvironment) async throws -> [DirectoryServer] {
        let finder = ServerFinder()
        await finder.loadIfNeeded(environment)
        guard case .loaded(let servers) = finder.list else {
            Issue.record("No list: \(finder.list)")
            return []
        }
        return servers
    }

    @Test("The directory's servers are listed, and each says what a newcomer wants to know")
    func lists() async throws {
        let first = try #require(try await servers(environment()).first)
        #expect(first.name == "Example Social")
        #expect(first.languageNames == "English, Deutsch")
        #expect(first.facts.contains(DirectoryServer.regionName("DE")))
        #expect(first.facts.contains("Example e.V."))
        #expect(first.runBy.contains(DirectoryServer.regionName("NL")))
        #expect(first.moderationText.contains("4"))
        #expect(first.moderationText.contains("24"))
        #expect(first.storageText.contains("2"))
    }

    @Test("Every server says whether it works with Bluesky")
    func bluesky() async throws {
        let servers = try await servers(environment())
        #expect(servers.map(\.blueskyText) == ["Works with Bluesky", "No Bluesky"])
        #expect(servers.allSatisfy { $0.facts.hasSuffix($0.blueskyText) })
    }

    @Test("A directory that cannot be trusted reads as not reached")
    func untrusted() async {
        let finder = ServerFinder()
        await finder.load(environment(trusting: ServerDirectory.rootKeys))
        guard case .failed = finder.list else {
            Issue.record("Expected a failure: \(finder.list)")
            return
        }
    }

    @Test("Contact and rules come from the server itself, and silence is said")
    func answers() async throws {
        let environment = environment()
        let finder = ServerFinder()
        let servers = try await servers(environment)
        await finder.look(at: try #require(servers.first), environment)
        guard case .answered(let outcome) = finder.answer else {
            Issue.record("Expected an answer: \(finder.answer)")
            return
        }
        #expect(outcome.instance.contactEmail == "admin@cloud.example.test")
        #expect(outcome.signUpPage != nil)

        await finder.look(at: try #require(servers.last), environment)
        guard case .silent = finder.answer else {
            Issue.record("Expected silence: \(finder.answer)")
            return
        }
    }

    @Test("A server that has closed since is a line on the sign-in page, not a web page")
    func closed() async throws {
        let transport = ClosedServer()
        let environment = AppEnvironment(
            container: StoreContainer.make(inMemory: true), transport: transport,
            credentials: CredentialStore(inMemory: true))
        let server = try JSONDecoder().decode(
            DirectoryServer.self,
            from: Data(#"{"domain": "closed.example", "name": "Closed Circle"}"#.utf8))
        let model = SignInModel()
        var signedIn = false
        await model.createAccount(at: server, environment: environment) { signedIn = true }
        guard case .failed(let failure) = model.phase else {
            Issue.record("Expected an inline failure: \(model.phase)")
            return
        }
        #expect(failure.message.contains("Closed Circle"))
        #expect(!failure.offersServerSnippet)
        #expect(!signedIn)
        #expect(model.isCreatingAccount)
    }
}

/// A server that answers, and takes nobody new.
private struct ClosedServer: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let isInstance = url.path() == "/api/v2/instance"
        let body = """
            {"domain": "closed.example", "version": "4.3.0",
             "registrations": {"enabled": false, "url": "https://closed.example/signup"}}
            """
        return (
            Data(isInstance ? body.utf8 : "".utf8),
            try #require(
                HTTPURLResponse(
                    url: url, statusCode: isInstance ? 200 : 404, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]))
        )
    }
}
