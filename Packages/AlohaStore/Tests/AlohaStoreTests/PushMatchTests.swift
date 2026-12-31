// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import Foundation
import Testing

@testable import AlohaStore

/// A push used to be labelled with the newest notification, whoever that was
/// from: Bob's words under "Alice mentioned you", and a reply sent to Bob.
@Suite("Which notification a push is about")
struct PushMatchTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let alice = Account(id: "1", username: "alice", acct: "alice", displayName: "Alice")
    private let bob = Account(id: "2", username: "bob", acct: "bob@b.test", displayName: "Bob")

    private func notification(
        _ id: String, _ kind: NotificationKind, from account: Account, ago: TimeInterval = 5,
        uri: String = "", mentioning url: String? = nil
    ) -> MastodonNotification {
        var status = Status(
            id: "post-\(id)", account: account,
            mentions: url.map {
                [Status.Mention(id: "9", username: "me", acct: "me", url: URL(string: $0))]
            } ?? [])
        status.uri = uri
        return MastodonNotification(
            id: id, type: kind, createdAt: now.addingTimeInterval(-ago), account: account,
            status: status)
    }

    private func payload(_ subject: String, id: String? = nil) throws -> NextcloudPushPayload {
        var fields = ["app": "social", "subject": subject]
        fields["id"] = id
        return try JSONDecoder().decode(
            NextcloudPushPayload.self, from: JSONEncoder().encode(fields))
    }

    @Test("The sender in the sentence decides, not what is newest")
    func senderDecides() throws {
        let found = try PushMatch.notification(
            for: payload("Alice hat dich in einem Beitrag erwähnt"),
            among: [
                notification("20", .mention, from: bob, ago: 1),
                notification("19", .mention, from: alice, ago: 4),
            ], now: now)
        #expect(found?.id == "19")
    }

    @Test("Nobody in the list named by the sentence is no match")
    func strangerIsNoMatch() throws {
        #expect(
            try PushMatch.notification(
                for: payload("Carol mentioned you in a post"),
                among: [notification("20", .mention, from: bob)], now: now) == nil)
    }

    @Test("Two things by one person leave it open, and stay unlabelled")
    func ambiguityIsNoMatch() throws {
        #expect(
            try PushMatch.notification(
                for: payload("Alice mentioned you in a post"),
                among: [
                    notification("20", .favourite, from: alice),
                    notification("19", .mention, from: alice),
                ], now: now) == nil)
    }

    @Test("An old notification, or one already announced, is not news")
    func staleIsNoMatch() throws {
        let sentence = try payload("Alice mentioned you in a post")
        #expect(
            PushMatch.notification(
                for: sentence, among: [notification("7", .mention, from: alice, ago: 600)],
                now: now) == nil)
        #expect(
            PushMatch.notification(
                for: sentence, among: [notification("7", .mention, from: alice)],
                announced: ["7"], now: now) == nil)
    }

    /// The hash is Social's own, so it settles what the sentence leaves
    /// open: two messages from one person in a row, or a like of one post
    /// among a mention. Digests worked out with `md5` and `shasum`.
    @Test("The push's hash names the post exactly")
    func hashDecides() throws {
        let me = "https://c.test/users/me"
        let candidates = [
            notification("20", .mention, from: alice, uri: "https://c.test/p/2", mentioning: me),
            notification("19", .mention, from: alice, uri: "https://c.test/p/1", mentioning: me),
            notification("18", .favourite, from: alice, ago: 900, uri: "https://c.test/p/0"),
        ]
        #expect(
            try PushMatch.notification(
                for: payload("Alice mentioned you", id: "d918b3533ad75954c5441f2100f9114d43b735ee"),
                among: candidates, now: now)?.id == "19")
        #expect(
            try PushMatch.notification(
                for: payload(
                    "Alice favorited your post", id: "4969ac6019120af3ab8e40833826b70fbbea136d"),
                among: candidates, now: now)?.id == "18")
    }

    @Test("A name counts as a word of its own")
    func namesAreWords() {
        let al = Account(id: "3", username: "al", acct: "al", displayName: "Al")
        #expect(!PushMatch.names(al, in: "Alice mentioned you in a post"))
        #expect(PushMatch.names(al, in: "The poll by Al has ended"))
        let local = Account(id: "4", username: "bob", acct: "bob")
        #expect(!PushMatch.names(local, in: "bob@b.test posted"))
        #expect(PushMatch.names(bob, in: "bob@b.test posted"))
    }
}
