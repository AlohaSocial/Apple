// SPDX-License-Identifier: MIT

import AlohaIntelligence
import AlohaModels
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

private let alice = Account(id: "a", username: "alice", acct: "alice", displayName: "Alice")
private let bob = Account(id: "b", username: "bob", acct: "bob", displayName: "Bob")

private func post(
    _ id: String, by account: Account = alice, text: String = "Hello",
    spoiler: String = "", visibility: Visibility = .public
) -> Status {
    Status(
        id: id, content: "<p>\(text)</p>", spoilerText: spoiler, visibility: visibility,
        account: account)
}

private func defaults() -> UserDefaults {
    let name = "catch-up-tests-\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: name)!
    suite.removePersistentDomain(forName: name)
    return suite
}

@Suite("Catch me up: when it is offered")
struct CatchUpOfferTests {
    @Test("Home offers it from fifteen unread posts, Activities from ten")
    func thresholds() {
        func offered(_ count: Int, _ place: CatchUpOffer.Place) -> Bool {
            CatchUpOffer.shouldOffer(
                unreadCount: count, place: place, isAvailable: true, markerID: "m",
                dismissedMarkerID: nil)
        }
        #expect(!offered(14, .home))
        #expect(offered(15, .home))
        #expect(!offered(9, .activity))
        #expect(offered(10, .activity))
    }

    /// docs/10 §2: without the model there is no Intelligence UI at all.
    @Test("Never without the on-device model, and never without a marker")
    func gates() {
        #expect(
            !CatchUpOffer.shouldOffer(
                unreadCount: 100, place: .home, isAvailable: false, markerID: "m",
                dismissedMarkerID: nil))
        #expect(
            !CatchUpOffer.shouldOffer(
                unreadCount: 100, place: .home, isAvailable: true, markerID: nil,
                dismissedMarkerID: nil))
    }

    @Test("Put away for one marker, offered again at the next")
    func dismissalIsPerMarker() {
        let store = defaults()
        let account = UUID()
        CatchUpOffer.dismiss(markerID: "100", accountID: account, place: .home, defaults: store)
        let dismissed = CatchUpOffer.dismissedMarker(
            accountID: account, place: .home, defaults: store)
        #expect(dismissed == "100")
        #expect(
            !CatchUpOffer.shouldOffer(
                unreadCount: 40, place: .home, isAvailable: true, markerID: "100",
                dismissedMarkerID: dismissed))
        #expect(
            CatchUpOffer.shouldOffer(
                unreadCount: 40, place: .home, isAvailable: true, markerID: "140",
                dismissedMarkerID: dismissed))
        // Another account, and Activities, are their own.
        #expect(
            CatchUpOffer.dismissedMarker(accountID: UUID(), place: .home, defaults: store) == nil)
        #expect(
            CatchUpOffer.dismissedMarker(accountID: account, place: .activity, defaults: store)
                == nil)
    }

    @Test("Only the posts above the divider count as unread")
    func countsAboveDivider() {
        let rows: [TimelineRow] = [
            .status(post("5")), .gap(id: "g"), .status(post("4")),
            .caughtUpDivider(above: "3"), .status(post("3")), .status(post("2")),
        ]
        #expect(TimelineModel.statusCountAboveDivider(rows) == 2)
        #expect(TimelineModel.statusesAboveDivider(rows).map(\.id) == ["5", "4"])
        // No divider: nothing is known to be unread.
        let plain: [TimelineRow] = [.status(post("2")), .status(post("1"))]
        #expect(TimelineModel.statusCountAboveDivider(plain) == 0)
        #expect(TimelineModel.statusesAboveDivider(plain).isEmpty)
    }
}

@Suite("Catch me up: the activities it reads")
struct ActivityCatchUpInputTests {
    /// docs/10 §5: never a direct message.
    @Test("A mention in a direct message is left out entirely")
    func directMessages() {
        let notifications = [
            MastodonNotification(
                id: "3", type: .mention, account: bob,
                status: post("s3", by: bob, text: "secret", visibility: .direct)),
            MastodonNotification(id: "2", type: .follow, account: bob),
            MastodonNotification(
                id: "1", type: .favourite, account: bob, status: post("s1", text: "my post")),
        ]
        let entries = ActivityCatchUpInput.entries(flat: notifications)
        #expect(entries.map(\.item.reference) == ["1", "2"])
        #expect(entries.allSatisfy { !$0.item.text.contains("secret") })
        #expect(entries[0].item.text == "favorited your post: my post")
        #expect(entries[1].item.text == "followed you")
    }

    @Test("Answers to a 24-hour short are told in the app's words")
    func shorts() {
        #expect(ActivityCatchUpInput.phrase(.storyReaction) == "reacted to your short")
        #expect(ActivityCatchUpInput.phrase(.storyComment) == "answered your short")
    }

    @Test("A post behind a content warning is named without its words")
    func contentWarnings() {
        let notifications = [
            MastodonNotification(
                id: "1", type: .reblog, account: bob,
                status: post("s1", text: "the twist", spoiler: "spoilers"))
        ]
        let entries = ActivityCatchUpInput.entries(flat: notifications)
        #expect(entries.first?.item.text == "boosted your post")
    }

    @Test("A group names its first person and how many others")
    func groups() {
        let group = NotificationGroup(
            groupKey: "favourite-s1", notificationsCount: 4, type: .favourite,
            mostRecentNotificationID: "9", sampleAccountIDs: ["b", "a"], statusID: "s1")
        let entries = ActivityCatchUpInput.entries(
            groups: [group], accounts: ["a": alice, "b": bob],
            statuses: ["s1": post("s1", text: "a photo")])
        #expect(entries.first?.item.author == "Bob and 3 others")
        #expect(entries.first?.person == "Bob")
    }

    @Test("Kinds with nothing to say are left out")
    func kinds() {
        #expect(ActivityCatchUpInput.phrase(.adminSignUp) == nil)
        #expect(ActivityCatchUpInput.phrase(.mention) != nil)
    }
}

@Suite("Catch me up: the offer lasts until it is answered")
struct CatchUpOutcomeTests {
    private struct Failing: IntelligenceProviding {
        let error: IntelligenceError
        var availability: IntelligenceAvailability { .available }
        var canDescribeImages: Bool { false }
        func rewrite(
            _ text: String, style: RewriteStyle, maximumCharacters: Int
        ) async throws -> String { throw error }
        func describeImage(_ imageData: Data) async throws -> String { throw error }
        func summarise(_ passages: [String]) async throws -> String { throw error }
        func catchUp(
            _ items: [CatchUpItem], kind: CatchUpKind
        ) async throws -> CatchUpDigest { throw error }
    }

    private func request(_ items: [CatchUpItem]) -> CatchUpRequest {
        CatchUpRequest(kind: .timeline, items: items, authors: [:], markerID: "100")
    }

    private let item = CatchUpItem(reference: "1", author: "Alice", text: "Hello there")

    @Test("A summary that is not there yet keeps the offer, and can be asked for again")
    func transientFailure() async {
        for error in [IntelligenceError.busy, .failed, .modelUnavailable] {
            let outcome = await CatchUpOutcome.summarize(
                request([item]), with: Failing(error: error))
            #expect(!outcome.settlesOffer)
            guard case .failed(let message, canRetry: true) = outcome else {
                Issue.record("\(error) offers no retry")
                continue
            }
            #expect(!message.isEmpty)
        }
    }

    /// docs/10 §3: a refusal is shown plainly, with no retry loop.
    @Test("A refusal is an answer")
    func refusal() async {
        let outcome = await CatchUpOutcome.summarize(
            request([item]), with: Failing(error: .refused))
        #expect(outcome.settlesOffer)
    }

    @Test("A summary, or nothing to write one from, puts the offer away")
    func settled() async {
        let digest = await CatchUpOutcome.summarize(request([item]), with: MockIntelligence())
        guard case .digest = digest else {
            Issue.record("No summary")
            return
        }
        #expect(digest.settlesOffer)
        let empty = await CatchUpOutcome.summarize(request([]), with: MockIntelligence())
        #expect(empty.settlesOffer)
    }
}
