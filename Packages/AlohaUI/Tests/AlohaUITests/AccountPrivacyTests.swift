// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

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
private func makeEnvironment(_ transport: NextcloudTransport) -> AppEnvironment {
    AppEnvironment(
        container: StoreContainer.make(inMemory: true), transport: transport,
        credentials: CredentialStore(inMemory: true),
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
