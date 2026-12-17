// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaStore

/// A stored alert keeps what its headline and body need, so a local alert,
/// a push and the menu bar word a notification about no post the way the
/// Activities list does.
@Suite("Notification payloads word what is not about a post")
struct NotificationPayloadSummaryTests {
    private let carol = Account(id: "4", username: "carol", acct: "carol")

    private func payload(_ notification: MastodonNotification) throws -> NotificationPayload {
        try #require(NotificationPayload.decode(NotificationPayload.encode(notification)))
    }

    @Test("The year in review names its year")
    func annualReport() throws {
        let stored = try payload(
            MastodonNotification(
                id: "1", type: .annualReport, account: carol,
                details: NotificationDetails(annualReport: AnnualReportEvent(year: 2025))))
        #expect(stored.year == 2025)
        #expect(stored.summary(for: .annualReport, who: "Carol") == "Your 2025 in review is ready")
    }

    @Test("A warning's body says what the moderator did")
    func moderationWarning() throws {
        let stored = try payload(
            MastodonNotification(
                id: "2", type: .moderationWarning, account: carol,
                details: NotificationDetails(
                    moderationWarning: AccountWarning(id: "9", action: .suspend))))
        #expect(stored.body == "Your account has been suspended.")
        #expect(
            stored.summary(for: .moderationWarning, who: "Carol")
                == "You received a moderation warning")
        #expect(!stored.isHiddenByFilter)
    }

    @Test("A report names whom it is about")
    func adminReport() throws {
        let stored = try payload(
            MastodonNotification(
                id: "3", type: .adminReport, account: carol,
                details: NotificationDetails(
                    report: AdminReport(
                        id: "1",
                        targetAccount: Account(
                            id: "5", username: "mallory", acct: "mallory",
                            displayName: "Mallory")))))
        #expect(stored.reportTarget == "Mallory")
        #expect(stored.summary(for: .adminReport, who: "Carol") == "Carol reported Mallory")
    }

    @Test("A follow request reads as one, and a post kind is left to its caller")
    func followRequest() throws {
        let stored = try payload(
            MastodonNotification(id: "4", type: .followRequest, account: carol))
        #expect(
            stored.summary(for: .followRequest, who: "Carol") == "Carol requested to follow you")
        #expect(stored.summary(for: .favourite, who: "Carol") == nil)
        #expect(stored.body.isEmpty)
    }

    @Test("Bytes from an older build still decode")
    func olderBytes() throws {
        let old = #"{"title":"Bob","body":"Hi","accountHandle":"bob","statusID":"5"}"#
        let stored = try #require(NotificationPayload.decode(Data(old.utf8)))
        #expect(stored.year == nil)
        #expect(stored.reportTarget == nil)
    }
}
