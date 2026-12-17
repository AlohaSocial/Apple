// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaUI

/// What a tap on an activity that is not about a post opens.
@Suite("Activities that are not about a post")
struct ActivityEventTests {
    private let carol = Account(id: "4", username: "carol", acct: "carol")

    @Test("A follow request opens the person; its answer lives in the row")
    func followRequestOpensProfile() {
        let target = ActivityTarget.resolve(
            kind: .followRequest, status: nil, account: carol, details: .init())
        #expect(target == .profile(carol))
    }

    @Test("The year in review opens on the year announced")
    func annualReportOpensYear() {
        let target = ActivityTarget.resolve(
            kind: .annualReport, status: nil, account: carol,
            details: NotificationDetails(annualReport: AnnualReportEvent(year: 2025)))
        #expect(target == .annualReport(year: 2025))
        #expect(
            ActivityTarget.resolve(
                kind: .annualReport, status: nil, account: carol, details: .init())
                == .annualReport(year: nil))
    }

    @Test("A warning and lost follows open their explanation, not a profile")
    func explanations() {
        let warning = AccountWarning(id: "7", action: .silence)
        #expect(
            ActivityTarget.resolve(
                kind: .moderationWarning, status: nil, account: carol,
                details: NotificationDetails(moderationWarning: warning))
                == .moderationWarning(warning))
        let event = RelationshipSeveranceEvent(
            id: "8", type: .domainBlock, targetName: "spam.example")
        #expect(
            ActivityTarget.resolve(
                kind: .severedRelationships, status: nil, account: carol,
                details: NotificationDetails(event: event))
                == .severedRelationships(event))
    }

    @Test("An administrator's report opens the report, or the list without one")
    func adminReportOpensReport() {
        #expect(
            ActivityTarget.resolve(
                kind: .adminReport, status: nil, account: carol,
                details: NotificationDetails(report: AdminReport(id: "1")))
                == .moderationReport(id: "1"))
        #expect(
            ActivityTarget.resolve(
                kind: .adminReport, status: nil, account: carol, details: .init())
                == .moderationReport(id: nil))
        #expect(
            ActivityTarget.resolve(
                kind: .adminSignUp, status: nil, account: carol, details: .init())
                == .profile(carol))
    }

    @Test("The appeal link is Mastodon's strike page, and only on Mastodon")
    func appealURL() {
        let warning = AccountWarning(id: "77")
        #expect(
            ModerationWarningSheet.appealURL(
                for: warning, host: "mastodon.example", softwareName: "mastodon")?.absoluteString
                == "https://mastodon.example/disputes/strikes/77")
        #expect(
            ModerationWarningSheet.appealURL(
                for: warning, host: "cloud.example", softwareName: "nextcloud social") == nil)
        #expect(
            ModerationWarningSheet.appealURL(
                for: nil, host: "mastodon.example", softwareName: "mastodon") == nil)
    }
}
