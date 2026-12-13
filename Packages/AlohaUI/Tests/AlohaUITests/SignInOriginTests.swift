// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

/// Answers the instance route from wherever it is told to, as a redirect
/// would, and 404 to everything else.
private actor InstanceTransport: HTTPTransport {
    /// The origin the instance answer claims to have come from; nil for the
    /// one it was asked at.
    var answeredFrom: String?
    let streaming: String

    init(answeredFrom: String? = nil, streaming: String) {
        self.answeredFrom = answeredFrom
        self.streaming = streaming
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.path().hasSuffix("api/v2/instance") else {
            return (
                Data(),
                HTTPURLResponse(
                    url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            )
        }
        let final = answeredFrom.flatMap { URL(string: $0 + "/api/v2/instance") } ?? url
        let body = """
            {"domain": "\(url.host() ?? "")", "version": "4.3.0",
             "configuration": {"urls": {"streaming": "\(streaming)"}}}
            """
        return (
            Data(body.utf8),
            HTTPURLResponse(
                url: final, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"])!
        )
    }

    nonisolated func removeCachedResponses() {}
}

/// The in-memory keychain is one per process, shared by every test running
/// at once, so each test signs in to hosts of its own.
private func uniqueDomain() -> String {
    "s\(UUID().uuidString.prefix(8).lowercased()).test"
}

@MainActor
private func makeEnvironment(
    _ transport: any HTTPTransport = InstanceTransport(streaming: "")
)
    -> AppEnvironment
{
    AppEnvironment(
        container: StoreContainer.make(inMemory: true), transport: transport,
        credentials: CredentialStore(inMemory: true))
}

@MainActor
@discardableResult
private func signIn(
    _ environment: AppEnvironment, domain: String, apiBase: String, accountID: String,
    token: String, capabilities: ServerCapabilities? = nil
) async throws -> AccountSession {
    let base = try #require(URL(string: apiBase))
    return try await environment.addAccount(
        instanceHost: domain, apiBase: base,
        account: Account(id: accountID, username: "alice", acct: "alice"),
        capabilities: capabilities ?? .minimal(apiBase: base), token: token)
}

@Suite("Sign-in trusts the server it reached")
@MainActor
struct SignInOriginTests {
    @Test("A server naming another's domain and account id does not take that account over")
    func spoofedDomainIsANewAccount() async throws {
        let environment = makeEnvironment()
        let victim = uniqueDomain()
        let mine = try await signIn(
            environment, domain: victim, apiBase: "https://\(victim)/", accountID: "42",
            token: "victim-token")

        // The evil server's instance says `domain: victim`, and its
        // verify_credentials answers with the victim account's public id.
        try await signIn(
            environment, domain: victim, apiBase: "https://evil-\(victim)/", accountID: "42",
            token: "evil-token")

        #expect(environment.sessions.count == 2)
        #expect(try environment.credentials.token(for: mine.id) == "victim-token")
    }

    @Test("Signing in again at the same server renews the account, whatever the API path")
    func sameServerRenews() async throws {
        let environment = makeEnvironment()
        let domain = uniqueDomain()
        let first = try await signIn(
            environment, domain: domain, apiBase: "https://\(domain)/index.php/apps/social/",
            accountID: "1", token: "old")
        let again = try await signIn(
            environment, domain: domain, apiBase: "https://\(domain.uppercased()):443/",
            accountID: "1", token: "new")

        #expect(environment.sessions.count == 1)
        #expect(again.id == first.id)
        #expect(try environment.credentials.token(for: first.id) == "new")
    }

    @Test("Registrations are kept under the API address, not the domain the server reports")
    func registrationsByAPIOrigin() async throws {
        let environment = makeEnvironment()
        let victim = uniqueDomain()
        try environment.credentials.setRegistration(
            ClientRegistration(host: victim, clientID: "victim-id", clientSecret: "victim-secret"))

        // Whatever an evil server says its domain is, it gets no registration
        // but its own.
        let evil = try #require(URL(string: "https://evil-\(victim)/"))
        #expect(environment.clientRegistration(for: evil) == nil)

        let saved = try environment.saveClientRegistration(
            clientID: "evil-id", clientSecret: "evil-secret", for: evil)
        #expect(saved.host == "evil-\(victim)")
        #expect(environment.clientRegistration(for: evil)?.clientID == "evil-id")
        let victimBase = try #require(URL(string: "https://\(victim)/"))
        #expect(environment.clientRegistration(for: victimBase)?.clientID == "victim-id")

        let port = try #require(URL(string: "https://\(victim):8443/"))
        #expect(environment.clientRegistration(for: port) == nil)
    }

    /// Earlier builds kept the registration under the instance's domain. A
    /// Mastodon with its web interface on another host (`WEB_DOMAIN`) had it
    /// under the handle domain, which is not where the API is.
    @Test("A registration kept under the old domain key is found through the account that uses it")
    func legacyRegistrationMigrates() async throws {
        let environment = makeEnvironment()
        let domain = uniqueDomain()
        let web = "social.\(domain)"
        try environment.credentials.setRegistration(
            ClientRegistration(host: domain, clientID: "old-id", clientSecret: "old-secret"))
        let webBase = try #require(URL(string: "https://\(web)/"))

        // Nobody here signed in at that API address: the old key is not
        // trusted on the domain's word.
        #expect(environment.clientRegistration(for: webBase) == nil)

        try await signIn(
            environment, domain: domain, apiBase: "https://\(web)/", accountID: "7",
            token: "t")
        #expect(environment.clientRegistration(for: webBase)?.clientID == "old-id")
        #expect(try environment.credentials.registration(forHost: web)?.clientID == "old-id")

        // An account elsewhere that claims the same domain is not given it.
        try await signIn(
            environment, domain: domain, apiBase: "https://evil-\(domain)/", accountID: "7",
            token: "e")
        let evil = try #require(URL(string: "https://evil-\(domain)/"))
        #expect(environment.clientRegistration(for: evil) == nil)
    }

    @Test("Signing out the last account at a server removes its registration under every key")
    func removalCleansEveryKey() async throws {
        let environment = makeEnvironment()
        let domain = uniqueDomain()
        let web = "social.\(domain)"
        let credentials = environment.credentials
        try credentials.setRegistration(
            ClientRegistration(host: domain, clientID: "old-id", clientSecret: "s"))
        try credentials.setRegistration(
            ClientRegistration(host: web, clientID: "new-id", clientSecret: "s"))

        let first = try await signIn(
            environment, domain: domain, apiBase: "https://\(web)/", accountID: "1", token: "a")
        let second = try await signIn(
            environment, domain: domain, apiBase: "https://\(web)/", accountID: "2", token: "b")

        #expect(await environment.removeAccount(first.id))
        // The other account still uses both.
        #expect(try credentials.registration(forHost: web) != nil)
        #expect(try credentials.registration(forHost: domain) != nil)

        #expect(await environment.removeAccount(second.id))
        #expect(try credentials.registration(forHost: web) == nil)
        #expect(try credentials.registration(forHost: domain) == nil)
    }

    @Test("A capability refresh answered from another host is not adopted")
    func refreshIgnoresOtherHosts() async throws {
        let domain = uniqueDomain()
        let base = try #require(URL(string: "https://\(domain)/"))
        var stale = ServerCapabilities.minimal(apiBase: base)
        stale.detectedAt = .distantPast

        let redirected = InstanceTransport(
            answeredFrom: "https://elsewhere.test", streaming: "wss://elsewhere.test")
        let environment = makeEnvironment(redirected)
        let session = try await signIn(
            environment, domain: domain, apiBase: base.absoluteString, accountID: "1",
            token: "t", capabilities: stale)
        await environment.refreshCapabilitiesIfStale(session)
        #expect(session.capabilities.streamingURL == nil)
        #expect(session.capabilities.detectedAt == .distantPast)

        // The same answer from the account's own host is.
        let direct = InstanceTransport(streaming: "wss://streaming.\(domain)")
        let other = makeEnvironment(direct)
        let fresh = try await signIn(
            other, domain: domain, apiBase: base.absoluteString, accountID: "1", token: "t",
            capabilities: stale)
        await other.refreshCapabilitiesIfStale(fresh)
        #expect(fresh.capabilities.streamingURL?.host() == "streaming.\(domain)")
    }
}
