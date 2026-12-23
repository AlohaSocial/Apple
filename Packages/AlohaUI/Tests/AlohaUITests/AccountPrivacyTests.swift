// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import AlohaNetwork
import Foundation
import SwiftData
import Testing
import UserNotifications

@testable import AlohaStore
@testable import AlohaUI

private let base = URL(string: "https://cloud.example.test/")!

/// A Nextcloud that says who is asking, and can stop answering.
actor NextcloudTransport: HTTPTransport {
    let server = MockAPIServer(configuration: .mastodon43, statusCount: 1)
    private var userID: String?
    /// Every request from now on waits this long, as one does offline.
    private var delay: Duration?
    private(set) var requests: [URLRequest] = []

    init(userID: String? = nil) { self.userID = userID }

    func stall(for delay: Duration) { self.delay = delay }

    func requested(_ suffix: String) -> [URLRequest] {
        requests.filter { $0.url?.path().hasSuffix(suffix) == true }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let delay { try await Task.sleep(for: delay) }
        guard let url = request.url, url.path().hasSuffix("cloud/user") else {
            return try await server.send(request)
        }
        let body = userID.map { #"{"ocs":{"data":{"id":"\#($0)"}}}"# } ?? "{}"
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: userID == nil ? 404 : 200, httpVersion: nil,
                headerFields: nil)
        else { throw APIError.invalidResponse }
        return (Data(body.utf8), response)
    }

    nonisolated func removeCachedResponses() {}
}

@MainActor
private func makeEnvironment(
    _ transport: NextcloudTransport = NextcloudTransport(),
    container: ModelContainer = StoreContainer.make(inMemory: true),
    credentials: CredentialStore = CredentialStore(inMemory: true)
) -> AppEnvironment {
    AppEnvironment(
        container: container, transport: transport, credentials: credentials,
        imageLoader: ImageLoader(
            diskDirectory: FileManager.default.temporaryDirectory
                .appending(path: "aloha-images-\(UUID().uuidString)")))
}

@MainActor
private func signIn(
    _ environment: AppEnvironment, name: String = "alice"
) async throws -> AccountSession {
    try await environment.addAccount(
        instanceHost: "cloud.example.test", apiBase: base,
        account: Account(id: name, username: name, acct: name),
        capabilities: .minimal(apiBase: base), token: "token-\(name)")
}

@Suite("Two accounts on one Nextcloud")
@MainActor
struct SharedNextcloudTests {
    @Test("Previews of private files are fetched without cookies")
    func previewsKeepNoCookies() {
        let configuration = AuthenticatedImage.session.configuration
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
    }

    @Test("A user id a build with cookies stored is replaced by the right one")
    func wrongUserIDIsCorrected() async throws {
        let transport = NextcloudTransport(userID: "bob")
        let environment = makeEnvironment(transport)
        let session = try await signIn(environment, name: "bob")
        // Alice's, answered to Bob's app password for Alice's cookie.
        let stored = NextcloudLoginFlow.Credentials(
            server: base, loginName: "bob", appPassword: "p", userID: "alice")
        try environment.credentials.setNextcloudCredentials(stored, for: session.id)

        await environment.completeNextcloudUserID(stored, for: session)

        let now = try #require(try environment.credentials.nextcloudCredentials(for: session.id))
        #expect(now.filesUserID == "bob")
        #expect(!now.needsUserID)
    }
}

@Suite("Signing out")
@MainActor
struct SignOutTests {
    /// Offline, each revocation ran into its two minutes with the secrets
    /// and the widgets' copies still on the device.
    @Test("Everything here is gone before the servers answer, or do not")
    func localStateGoesFirst() async throws {
        let transport = NextcloudTransport()
        let environment = makeEnvironment(transport)
        let session = try await signIn(environment)
        let id = session.id
        let credentials = environment.credentials
        try credentials.setNextcloudCredentials(
            .init(server: base, loginName: "alice", appPassword: "p"), for: id)
        try credentials.setPushKeys("{}", for: id)
        WidgetFavourites.set(true, statusID: "9", accountID: id)
        await transport.stall(for: .seconds(300))
        environment.revocationLimit = .seconds(20)

        let removal = Task { await environment.removeAccount(id) }
        let deadline = ContinuousClock.now + .seconds(60)
        while await transport.requested("core/apppassword").isEmpty,
            ContinuousClock.now < deadline
        {
            try await Task.sleep(for: .milliseconds(10))
        }

        // The revocation is out and unanswered.
        #expect(await transport.requested("core/apppassword").count == 1)
        #expect(environment.sessions.isEmpty)
        #expect(try credentials.token(for: id) == nil)
        #expect(try credentials.nextcloudCredentials(for: id) == nil)
        #expect(try credentials.pushKeys(for: id) == nil)
        #expect(WidgetFavourites.state(statusID: "9", accountID: id) == nil)
        removal.cancel()
    }

    /// Spotlight never answered on a fresh simulator, and signing out waited
    /// for it for good, with the secrets still in the Keychain.
    @Test("A Spotlight that never answers does not keep the secrets here")
    func spotlightIsNotWaitedForForever() async throws {
        let transport = NextcloudTransport()
        let environment = makeEnvironment(transport)
        let session = try await signIn(environment)
        let id = session.id
        let credentials = environment.credentials
        try credentials.setNextcloudCredentials(
            .init(server: base, loginName: "alice", appPassword: "p"), for: id)
        let (never, open) = AsyncStream<Void>.makeStream()
        environment.forgetInSpotlight = { _ in for await _ in never {} }
        environment.systemLimit = .milliseconds(50)

        #expect(await environment.removeAccount(id))

        #expect(try credentials.token(for: id) == nil)
        #expect(try credentials.nextcloudCredentials(for: id) == nil)
        // And the server was still told.
        #expect(await transport.requested("core/apppassword").count == 1)
        open.finish()
    }

    @Test("Servers that do not answer hold sign-out up only so long")
    func revocationIsLimited() async throws {
        let transport = NextcloudTransport()
        let environment = makeEnvironment(transport)
        let session = try await signIn(environment)
        try environment.credentials.setNextcloudCredentials(
            .init(server: base, loginName: "alice", appPassword: "p"), for: session.id)
        await transport.stall(for: .seconds(300))
        environment.revocationLimit = .milliseconds(100)

        let clock = ContinuousClock()
        let elapsed = await clock.measure { _ = await environment.removeAccount(session.id) }
        #expect(elapsed < .seconds(120))
    }

    @Test("Secrets left by an account that is gone are removed; the rest stay")
    func orphansArePurged() async throws {
        let credentials = CredentialStore(inMemory: true, namespace: UUID().uuidString)
        let environment = makeEnvironment(credentials: credentials)
        let session = try await signIn(environment)
        let gone = UUID()
        let half = UUID()
        try credentials.setToken("old", for: gone)
        try credentials.setPushKeys("{}", for: gone)
        // Only one kind left: it is found by that.
        try credentials.setNextcloudCredentials(
            .init(server: base, loginName: "x", appPassword: "p"), for: half)
        #expect(try credentials.accountIDs() == [session.id, gone, half])

        await environment.removeOrphans(try credentials.accountIDs())

        #expect(try credentials.accountIDs() == [session.id])
        #expect(try credentials.token(for: session.id) == "token-alice")
    }

    @Test("Only this account's alerts are taken down, pushed or raised here")
    func alertsBelongToAnAccount() {
        let id = UUID()
        func request(_ identifier: String, account: UUID?) -> UNNotificationRequest {
            let content = UNMutableNotificationContent()
            if let account {
                content.userInfo = [NotificationAlert.accountIDKey: account.uuidString]
            }
            return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        }
        #expect(LocalNotifier.belongs(request("from-apns", account: id), to: id))
        #expect(LocalNotifier.belongs(request("\(id.uuidString)-digest-1", account: nil), to: id))
        #expect(!LocalNotifier.belongs(request("from-apns", account: UUID()), to: id))
        #expect(!LocalNotifier.belongs(request("from-apns", account: nil), to: id))
    }
}

@Suite("A store that could not be opened")
@MainActor
struct StoreFallbackTests {
    private func standIn() -> ModelContainer {
        let nowhere = FileManager.default.temporaryDirectory
            .appending(path: "aloha-none-\(UUID().uuidString).store")
        return StoreContainer.open(at: nowhere, role: .writer).container
    }

    @Test("The app knows, says so, and takes nothing for deleted")
    func fallbackIsKnown() async throws {
        let credentials = CredentialStore(inMemory: true, namespace: UUID().uuidString)
        let stored = UUID()
        try credentials.setToken("still wanted", for: stored)
        let environment = makeEnvironment(container: standIn(), credentials: credentials)
        await environment.load()

        #expect(environment.storeProblem == .noStoreYet)
        #expect(!environment.accountsAreKnown)
        await environment.removeOrphans([stored])
        #expect(try credentials.token(for: stored) == "still wanted")
        #expect(!StoreProblemLine.message(for: .noStoreYet).isEmpty)
    }

    @Test("Signing out of an account made on it keeps the server's registration")
    func registrationIsKept() async throws {
        let credentials = CredentialStore(inMemory: true, namespace: UUID().uuidString)
        let environment = makeEnvironment(container: standIn(), credentials: credentials)
        let session = try await signIn(environment)
        _ = try environment.saveClientRegistration(
            clientID: "id", clientSecret: "secret", for: base)
        #expect(await environment.removeAccount(session.id))
        #expect(environment.clientRegistration(for: base)?.clientID == "id")
    }

    @Test("A store that opened has nothing to say")
    func openedStoreIsQuiet() async {
        let environment = makeEnvironment()
        await environment.load()
        #expect(environment.storeProblem == nil)
        #expect(environment.accountsAreKnown)
    }
}

/// A post read as one account was opened, and liked, as whichever account was
/// active: by an id that names another post on that account's server.
@Suite("Posts and people handed to Shortcuts name their account")
@MainActor
struct AccountScopedEntityTests {
    private let author = Account(id: "a", username: "ana", acct: "ana")

    private func context(
        _ accountID: UUID, transport: any HTTPTransport = NextcloudTransport()
    ) -> IntentContext.Context {
        IntentContext.Context(
            accountID: accountID, serverAccountID: "1",
            client: APIClient(
                accountID: accountID, apiBase: base, accessToken: "t", transport: transport),
            handle: "@me@cloud.example.test", viewerAcct: "me", defaultVisibility: .public,
            limits: ServerCapabilities.minimal(apiBase: base).limits)
    }

    @Test("An id carries the account and the server's id, and an old one only the latter")
    func identifiers() {
        let account = UUID()
        let id = AccountScopedID(accountID: account, serverID: "at://x/y")
        #expect(AccountScopedID(id.entityID) == id)
        #expect(AccountScopedID("1234") == AccountScopedID(accountID: nil, serverID: "1234"))
        #expect(AccountScopedID("not/ours").serverID == "not/ours")

        let post = PostEntity(Status(id: "7", account: author), accountID: account)
        #expect(post.reference == AccountScopedID(accountID: account, serverID: "7"))
        let person = PersonEntity(author, accountID: account)
        #expect(person.reference == AccountScopedID(accountID: account, serverID: "a"))
    }

    @Test("An account uses its own server's id, never another account's")
    func statusIDPerAccount() async throws {
        let mine = UUID()
        let transport = NextcloudTransport()
        let context = context(mine, transport: transport)
        let own = PostEntity(Status(id: "7", account: author), accountID: mine)
        #expect(try await context.statusID(of: own) == "7")
        let old = PostEntity(Status(id: "7", account: author), accountID: mine, entityID: "7")
        #expect(try await context.statusID(of: old) == "7")
        #expect(await transport.requests.isEmpty)

        // Another account's, with no address to look it up by.
        let foreign = PostEntity(Status(id: "7", account: author), accountID: UUID())
        await #expect(throws: IntentError.self) { try await context.statusID(of: foreign) }
        // And with one: the server is asked for it.
        var status = Status(id: "7", account: author)
        status.url = URL(string: "https://elsewhere.test/@ana/7")
        _ = try? await context.statusID(of: PostEntity(status, accountID: UUID()))
        let query = try #require(await transport.requested("api/v2/search").first?.url?.query())
        #expect(query.contains("elsewhere.test"))
    }

    @Test("Opening a post shows it as its own account, or not at all")
    func opensAsItsAccount() async throws {
        let environment = makeEnvironment()
        let alice = try await signIn(environment, name: "alice")
        let bob = try await signIn(environment, name: "bob")
        #expect(environment.activeAccountID == bob.id)

        try await IntentNavigation.show(alice.id, in: environment)
        #expect(environment.activeAccountID == alice.id)

        await #expect(throws: IntentError.self) {
            try await IntentNavigation.show(UUID(), in: environment)
        }
        #expect(environment.activeAccountID == alice.id)
    }
}
