// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaNetwork

/// Mock mode shows one of each activity that is not about a post, so the
/// screen tours and a person trying the app see every kind drawn.
@Suite("Mock activities that are not about a post")
struct MockEventNotificationsTests {
    private func client(_ configuration: MockAPIServer.Configuration) async -> APIClient {
        let server = MockAPIServer(configuration: configuration)
        let prefix = await server.apiPrefix
        let host = await server.host
        return APIClient(
            accountID: UUID(), apiBase: URL(string: "https://\(host)\(prefix)")!,
            accessToken: "token", transport: server)
    }

    private static let eventKinds: Set<NotificationKind> = [
        .followRequest, .annualReport, .moderationWarning, .severedRelationships,
        .adminSignUp, .adminReport,
    ]

    @Test("The flat list carries one of each, with its extras")
    func flat() async throws {
        let list = try await client(.nextcloudSocialWithoutRewrite).decode(
            LossyArray<MastodonNotification>.self, from: Endpoint.notifications.flat(limit: 40))
        #expect(list.failures.isEmpty)
        let byKind = Dictionary(grouping: list.elements, by: \.type)
        for kind in Self.eventKinds {
            #expect(byKind[kind]?.count == 1, "\(kind.rawValue)")
        }
        #expect(byKind[.annualReport]?.first?.annualReport?.year ?? 0 > 2000)
        #expect(
            byKind[.moderationWarning]?.first?.moderationWarning?.action == .markStatusesAsSensitive
        )
        #expect(byKind[.severedRelationships]?.first?.event?.targetName == "spam.example")
        #expect(byKind[.adminReport]?.first?.report?.id == "1")
        // The post activities stay on top.
        #expect(list.elements.first?.status != nil)
    }

    @Test("The grouped list carries them as groups of one")
    func grouped() async throws {
        let results = try await client(.mastodon43).decode(
            GroupedNotificationsResults.self, from: Endpoint.notifications.grouped(limit: 40))
        let kinds = Set(results.notificationGroups.map(\.type))
        #expect(Self.eventKinds.isSubset(of: kinds))
        let warning = results.notificationGroups.first { $0.type == .moderationWarning }
        #expect(warning?.moderationWarning?.id == "77")
        let request = results.notificationGroups.first { $0.type == .followRequest }
        #expect(request?.sampleAccountIDs.first.flatMap { results.account(id: $0) } != nil)
    }

    @Test("A follow request can be answered, and its requester opened")
    func followRequest() async throws {
        let client = await client(.nextcloudSocialWithoutRewrite)
        let requests = try await client.decode(
            LossyArray<Account>.self, from: Endpoint.accounts.followRequests)
        let carol = try #require(requests.elements.first)
        _ = try await client.send(Endpoint.accounts.authoriseFollowRequest(carol.id))
        _ = try await client.send(Endpoint.accounts.rejectFollowRequest(carol.id))
        let profile = try await client.decode(
            Account.self, from: Endpoint.accounts.account(carol.id))
        #expect(profile.username == "carol")
    }
}
