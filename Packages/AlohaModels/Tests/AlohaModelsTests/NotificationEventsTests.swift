// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaModels

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try AlohaJSON.decoder.decode(T.self, from: Data(json.utf8))
}

private let account = """
    {"id": "7", "username": "carol", "acct": "carol", "display_name": "Carol"}
    """

@Suite("Notifications that are not about a post")
struct NotificationEventsTests {

    @Test("A moderation warning carries its action, text and appeal")
    func moderationWarningDecodes() throws {
        let notification = try decode(
            MastodonNotification.self,
            """
            {
              "id": "1", "type": "moderation_warning", "created_at": "2026-12-01T10:00:00.000Z",
              "account": \(account),
              "moderation_warning": {
                "id": "55", "action": "delete_statuses", "text": "Spam links.",
                "status_ids": ["9", 10], "target_account": \(account),
                "appeal": {"text": "It was not spam", "state": "pending"},
                "created_at": "2026-12-01T09:59:00.000Z"
              }
            }
            """)
        let warning = try #require(notification.moderationWarning)
        #expect(notification.type == .moderationWarning)
        #expect(warning.id == "55")
        #expect(warning.action == .deleteStatuses)
        #expect(warning.text == "Spam links.")
        #expect(warning.statusIDs == ["9", "10"])
        #expect(warning.appeal?.state == "pending")
        #expect(
            NotificationSummary.detail(for: .moderationWarning, details: notification.details)
                == "Some of your posts have been removed.")
    }

    @Test("An unknown moderation action still words a warning")
    func unknownActionIsAWarning() throws {
        let warning = try decode(AccountWarning.self, #"{"id": "1", "action": "smite"}"#)
        #expect(warning.action == .unknownCase)
        #expect(
            NotificationSummary.actionSentence(warning.action)
                == "Your account has received a moderation warning.")
    }

    @Test("A severance event carries the target and both counts")
    func severanceDecodes() throws {
        let group = try decode(
            NotificationGroup.self,
            """
            {
              "group_key": "ungrouped-3", "notifications_count": 1,
              "type": "severed_relationships", "most_recent_notification_id": "3",
              "sample_account_ids": ["7"],
              "event": {
                "id": "8", "type": "domain_block", "purged": false,
                "target_name": "spam.example", "followers_count": 2, "following_count": "5",
                "created_at": "2026-12-01T10:00:00.000Z"
              }
            }
            """)
        let event = try #require(group.event)
        #expect(event.type == .domainBlock)
        #expect(event.targetName == "spam.example")
        #expect(event.followersCount == 2)
        #expect(event.followingCount == 5)
        let detail = try #require(
            NotificationSummary.detail(for: .severedRelationships, details: group.details))
        #expect(detail.contains("spam.example"))
    }

    @Test("A beta server's single count is kept")
    func severanceLegacyCount() throws {
        let event = try decode(
            RelationshipSeveranceEvent.self,
            #"{"id": "1", "type": "account_suspension", "target_name": "a@b", "relationships_count": 4}"#
        )
        #expect(event.type == .accountSuspension)
        #expect(event.followingCount == 4)
    }

    @Test("The annual report names its year, not a grouped number")
    func annualReportYear() throws {
        let notification = try decode(
            MastodonNotification.self,
            """
            {"id": "2", "type": "annual_report", "account": \(account),
             "annual_report": {"year": 2026}}
            """)
        #expect(notification.annualReport?.year == 2026)
        #expect(
            NotificationSummary.title(
                for: .annualReport, who: "Carol", details: notification.details)
                == "Your 2026 in review is ready")
        #expect(
            NotificationSummary.title(for: .annualReport, who: "Carol")
                == "Your year in review is ready")
    }

    @Test("An admin report names who reported whom")
    func adminReport() throws {
        let notification = try decode(
            MastodonNotification.self,
            """
            {"id": "4", "type": "admin.report", "account": \(account),
             "report": {"id": "1", "category": "spam", "comment": "Bot.",
                        "target_account": {"id": "8", "username": "dave", "acct": "dave@x.example",
                                           "display_name": "Dave"}}}
            """)
        #expect(notification.report?.id == "1")
        #expect(
            NotificationSummary.title(
                for: .adminReport, who: "Carol", details: notification.details)
                == "Carol reported Dave")
        #expect(
            NotificationSummary.title(for: .adminReport, who: "Carol") == "Carol filed a report")
        #expect(
            NotificationSummary.detail(for: .adminReport, details: notification.details) == "Bot.")
    }

    @Test("Every kind that used to show only a name now has a sentence")
    func everyKindHasASentence() {
        let kinds: [NotificationKind] = [
            .followRequest, .annualReport, .moderationWarning, .severedRelationships,
            .adminSignUp, .adminReport,
        ]
        for kind in kinds {
            let title = NotificationSummary.title(for: kind, who: "Carol")
            #expect(title != nil && title != "Carol", "\(kind.rawValue)")
        }
        #expect(
            NotificationSummary.title(for: .followRequest, who: "Carol")
                == "Carol requested to follow you")
        #expect(NotificationSummary.title(for: .adminSignUp, who: "Carol") == "Carol signed up")
        // The post kinds stay with their callers.
        #expect(NotificationSummary.title(for: .favourite, who: "Carol") == nil)
    }

    @Test("A notification with extras survives a round trip through the cache")
    func roundTrip() throws {
        let original = MastodonNotification(
            id: "5", type: .severedRelationships,
            account: Account(id: "7", username: "carol", acct: "carol"),
            details: NotificationDetails(
                event: RelationshipSeveranceEvent(
                    id: "8", type: .userDomainBlock, targetName: "x.example", followersCount: 1,
                    followingCount: 2),
                moderationWarning: AccountWarning(id: "9", action: .silence, text: "Calm down"),
                annualReport: AnnualReportEvent(year: 2025)))
        let data = try AlohaJSON.encoder.encode(original)
        let decoded = try AlohaJSON.decoder.decode(MastodonNotification.self, from: data)
        #expect(decoded.event == original.event)
        #expect(decoded.moderationWarning == original.moderationWarning)
        #expect(decoded.annualReport == original.annualReport)
    }
}
