// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaStore

@Suite("Notification payloads follow the filters")
struct NotificationPayloadFilterTests {
    private static let account = """
        {"id":"2","username":"bob","acct":"bob","display_name":"Bob","url":"https://x/@bob",
         "avatar":"","header":"","note":"","followers_count":0,"following_count":0,
         "statuses_count":0,"created_at":"2026-01-01T00:00:00.000Z"}
        """

    private func mention(content: String, spoiler: String = "") throws -> MastodonNotification {
        let json = """
            {"id":"1","type":"mention","created_at":"2026-09-20T12:00:00.000Z",
             "account":\(Self.account),
             "status":{"id":"5","created_at":"2026-09-20T12:00:00.000Z",
              "content":"\(content)","spoiler_text":"\(spoiler)","visibility":"public",
              "sensitive":false,"account":\(Self.account),
              "media_attachments":[],"mentions":[],"tags":[],"emojis":[]}}
            """
        return try AlohaJSON.decoder.decode(MastodonNotification.self, from: Data(json.utf8))
    }

    private func filter(
        _ keyword: String, action: FilterAction, contexts: [FilterContext] = [.notifications]
    ) -> Filter {
        Filter(
            id: keyword, title: "No \(keyword)", context: contexts, filterAction: action,
            keywords: [.init(id: "k", keyword: keyword)])
    }

    private func payload(
        _ notification: MastodonNotification, filters: [Filter]
    ) throws -> NotificationPayload {
        try #require(
            NotificationPayload.decode(NotificationPayload.encode(notification, filters: filters)))
    }

    @Test("Without a matching filter the body is the post, or its content warning")
    func unfiltered() throws {
        let plain = try payload(mention(content: "<p>Hello</p>"), filters: [])
        #expect(plain.body == "Hello")
        #expect(!plain.isHiddenByFilter)

        let warned = try payload(
            mention(content: "<p>Ending</p>", spoiler: "Film spoilers"),
            filters: [filter("cats", action: .hide)])
        #expect(warned.body == "Film spoilers")
    }

    @Test("A warn filter's name replaces the post, as in the list")
    func warnFilter() throws {
        let decoded = try payload(
            mention(content: "<p>About politics today</p>"),
            filters: [filter("politics", action: .warn)])
        #expect(decoded.body.contains("No politics"))
        #expect(!decoded.body.contains("today"))
        #expect(!decoded.isHiddenByFilter)
    }

    @Test("A hide filter marks the notification hidden and keeps no text")
    func hideFilter() throws {
        let decoded = try payload(
            mention(content: "<p>About politics today</p>"),
            filters: [filter("politics", action: .hide)])
        #expect(decoded.isHiddenByFilter)
        #expect(decoded.body.isEmpty)
    }

    @Test("A filter for another context leaves the notification alone")
    func otherContext() throws {
        let decoded = try payload(
            mention(content: "<p>About politics today</p>"),
            filters: [filter("politics", action: .hide, contexts: [.home])])
        #expect(!decoded.isHiddenByFilter)
        #expect(decoded.body == "About politics today")
    }

    @Test("Bytes written before the flag existed still decode, as not hidden")
    func olderBytes() throws {
        let older = Data(#"{"title":"Bob","body":"Hi","accountHandle":"bob"}"#.utf8)
        let decoded = try #require(NotificationPayload.decode(older))
        #expect(!decoded.isHiddenByFilter)
    }
}
