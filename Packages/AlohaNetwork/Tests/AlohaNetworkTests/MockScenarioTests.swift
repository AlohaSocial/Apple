// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaNetwork

/// The situations a tour asks the mock for: a new account for the getting
/// started flow, and a reader back from a while away for "Catch me up".
@Suite("Mock server scenarios")
struct MockScenarioTests {
    private func client(_ server: MockAPIServer) throws -> APIClient {
        APIClient(
            accountID: UUID(),
            apiBase: try #require(URL(string: "https://cloud.example.test/")),
            accessToken: "mock-access-token", transport: server)
    }

    @Test("Without a scenario there is no home marker, and the account follows people")
    func plain() async throws {
        let client = try client(MockAPIServer(configuration: .nextcloudSocialWithRewrite))
        let markers = try await client.decode(MarkerSet.self, from: Endpoint.markers.read)
        #expect(markers.home == nil)
        // A home marker written without a scenario is not kept either: no
        // tour finds a divider it did not ask for.
        _ = try await client.send(Endpoint.markers.write(home: "990", notifications: nil))
        let after = try await client.decode(MarkerSet.self, from: Endpoint.markers.read)
        #expect(after.home == nil)
        let me = try await client.decode(Account.self, from: Endpoint.session.verifyCredentials)
        #expect(me.followingCount > 2)
    }

    @Test("A new account follows nobody")
    func newAccount() async throws {
        let client = try client(
            MockAPIServer(configuration: .nextcloudSocialWithRewrite, scenario: .newAccount))
        let me = try await client.decode(Account.self, from: Endpoint.session.verifyCredentials)
        #expect(me.followingCount == 0)
    }

    @Test("Away for a while: markers well below the newest, and a dozen activities")
    func away() async throws {
        let client = try client(
            MockAPIServer(
                configuration: .nextcloudSocialWithRewrite, statusCount: 40,
                scenario: .awayForAWhile))
        let markers = try await client.decode(MarkerSet.self, from: Endpoint.markers.read)
        #expect(markers.home?.lastReadID == "976")
        #expect(markers.notifications?.lastReadID == "8989")
        let activities = try await client.decode(
            LossyArray<MastodonNotification>.self, from: Endpoint.notifications.flat(limit: 40))
        // Twelve about posts, eleven of them above the marker, then the
        // activities about no post, all below it.
        #expect(
            activities.elements.count
                == 12 + Fixtures.eventNotifications(host: "cloud.example.test").count)
        #expect(activities.elements.filter { $0.id > "8989" }.count == 11)
        // Other people wrote what was missed; below the marker is as before.
        let home = try await client.decode(
            LossyArray<Status>.self, from: Endpoint.timelines.timeline(.home, limit: 40))
        for author in home.elements.map(\.account) {
            let profile = try await client.decode(
                Account.self, from: Endpoint.accounts.account(author.id))
            #expect(profile.acct == author.acct)
            #expect(profile.url == author.url)
        }
        let remote = try await client.decode(Account.self, from: Endpoint.accounts.account("3"))
        #expect(remote.acct == "carol@mastodon.example")
        let reported = try await client.decode(Account.self, from: Endpoint.accounts.account("8"))
        #expect(reported.username == "mallory")
        let missed = home.elements.prefix(24)
        #expect(missed.contains { $0.account.username == "carol" })
        #expect(!missed.contains { $0.account.id == "1" })
        #expect(home.elements.dropFirst(24).contains { $0.account.id == "1" })
        // The home marker moves forward, never back.
        _ = try await client.send(Endpoint.markers.write(home: "990", notifications: nil))
        _ = try await client.send(Endpoint.markers.write(home: "980", notifications: nil))
        let moved = try await client.decode(MarkerSet.self, from: Endpoint.markers.read)
        #expect(moved.home?.lastReadID == "990")
    }
}
