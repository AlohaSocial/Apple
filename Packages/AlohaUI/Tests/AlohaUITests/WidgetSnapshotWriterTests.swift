// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

@Suite("Widget snapshot writer")
struct WidgetSnapshotWriterTests {
    private let accountID = UUID()
    private let me = Account(id: "me", username: "me", acct: "me", displayName: "Me")
    private let ana = Account(id: "ana", username: "ana", acct: "ana", displayName: "Ana")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func merge(
        _ fetched: WidgetSnapshotWriter.Fetched, previous: WidgetSnapshot? = nil
    ) -> WidgetSnapshot {
        WidgetSnapshotWriter.merge(
            fetched, into: previous, accountID: accountID, handle: "@me@example.com",
            serverAccountID: "me", now: now)
    }

    private func status(
        _ id: String, by account: Account? = nil, content: String = "<p>Hello</p>",
        sensitive: Bool = false, media: [MediaAttachment] = [], poll: Poll? = nil,
        at date: Date? = nil
    ) -> Status {
        Status(
            id: id, createdAt: date ?? now, content: content, sensitive: sensitive,
            account: account ?? ana, mediaAttachments: media, poll: poll)
    }

    private func picture(_ name: String) -> MediaAttachment {
        MediaAttachment(
            id: name, type: .image, url: URL(string: "https://example.com/\(name).jpg"),
            previewURL: URL(string: "https://example.com/\(name)-small.jpg"))
    }

    private func scheduled(_ id: String, in seconds: TimeInterval) throws -> ScheduledStatus {
        let at = ISO8601DateFormatter().string(from: now.addingTimeInterval(seconds))
        let json = """
            {"id": "\(id)", "scheduled_at": "\(at)", "media_attachments": [],
             "params": {"text": "Post \(id)", "sensitive": false}}
            """
        return try AlohaJSON.decoder.decode(ScheduledStatus.self, from: Data(json.utf8))
    }

    @Test("A section whose request failed keeps its last answer")
    func keepsFailedSections() {
        let previous = WidgetSnapshot(
            accountID: accountID, handle: "@me", writtenAt: now.addingTimeInterval(-3600),
            messages: .init(unread: 2, conversations: []),
            scheduled: [
                .init(id: "s", text: "Later", at: now.addingTimeInterval(600), mediaCount: 0)
            ],
            photoSets: [.init(sourceKey: "home", photos: [])])
        var fetched = WidgetSnapshotWriter.Fetched()
        fetched.wantedSources = ["home"]
        let merged = merge(fetched, previous: previous)
        #expect(merged.messages == previous.messages)
        #expect(merged.scheduled == previous.scheduled)
        #expect(merged.photoSets == previous.photoSets)
        #expect(merged.writtenAt == now)
    }

    @Test("Conversations name the other people and count the unread")
    func conversations() {
        var fetched = WidgetSnapshotWriter.Fetched()
        fetched.conversations = [
            Conversation(
                id: "1", accounts: [me, ana], unread: true, lastStatus: status("10")),
            Conversation(id: "2", accounts: [me], unread: false, lastStatus: status("11", by: me)),
        ]
        let messages = merge(fetched).messages
        #expect(messages?.unread == 1)
        #expect(messages?.conversations.map(\.names) == ["Ana", "@me@example.com"])
        #expect(messages?.conversations.first?.text == "Hello")
        #expect(messages?.conversations.first?.lastStatusID == "10")
    }

    @Test("Scheduled posts already past are dropped, the soonest first")
    func scheduledPosts() throws {
        var fetched = WidgetSnapshotWriter.Fetched()
        fetched.scheduled = [
            try scheduled("late", in: 7200), try scheduled("past", in: -60),
            try scheduled("soon", in: 600),
        ]
        #expect(merge(fetched).scheduled?.map(\.id) == ["soon", "late"])
    }

    @Test("The newest own poll is shown while open, and for a day after it closes")
    func polls() {
        let open = Poll(
            id: "p", expiresAt: now.addingTimeInterval(3600), votersCount: 3,
            options: [.init(title: "Yes", votesCount: 2), .init(title: "No", votesCount: 1)])
        let closedLongAgo = Poll(
            id: "q", expiresAt: now.addingTimeInterval(-2 * 86_400), expired: true)
        let text: (Status) -> String = { _ in "Question?" }

        let shown = WidgetSnapshotWriter.poll(
            in: [status("1"), status("2", by: me, poll: open)], now: now, text: text)
        #expect(shown?.statusID == "2")
        #expect(shown?.totalVotes == 3)
        #expect(shown?.voters == 3)

        let stale = WidgetSnapshotWriter.poll(
            in: [status("3", by: me, poll: closedLongAgo)], now: now, text: text)
        #expect(stale == nil)

        let boosted = Status(
            id: "4", createdAt: now, account: me,
            reblog: Box(status("5", by: ana, poll: open)))
        #expect(WidgetSnapshotWriter.poll(in: [boosted], now: now, text: text) == nil)
    }

    @Test("Photos skip pictures behind a warning and stop at the widget's count")
    func photos() {
        var fetched = WidgetSnapshotWriter.Fetched()
        let statuses =
            [status("warned", sensitive: true, media: [picture("w")])]
            + (1...8).map { status("\($0)", media: [picture("p\($0)")]) }
        fetched.photos = ["home": statuses]
        fetched.wantedSources = ["home"]

        var snapshot = merge(fetched)
        let wanted = WidgetSnapshotWriter.pictures(
            for: fetched, serverAccountID: "me", in: &snapshot)
        let photos = snapshot.photoSet(for: .home)?.photos ?? []
        #expect(photos.count == WidgetSnapshotWriter.photosPerSource)
        #expect(!photos.contains { $0.statusID == "warned" })
        #expect(Set(wanted.map(\.name)).isSuperset(of: photos.map(\.imageFile)))
        #expect(wanted.allSatisfy { $0.url.absoluteString.hasSuffix("-small.jpg") })
    }

    @Test("The account's filters apply: hidden messages and photos are left out")
    func filters() {
        let hide = Filter(
            id: "h", title: "No politics", context: [.thread, .home], filterAction: .hide,
            keywords: [.init(id: "k", keyword: "politics")])
        let warn = Filter(
            id: "w", title: "Films", context: [.thread, .home], filterAction: .warn,
            keywords: [.init(id: "k2", keyword: "ending")])
        var fetched = WidgetSnapshotWriter.Fetched()
        fetched.filters = [hide, warn]
        fetched.conversations = [
            Conversation(
                id: "1", accounts: [me, ana], unread: true,
                lastStatus: status("10", content: "<p>Politics again</p>")),
            Conversation(
                id: "2", accounts: [me, ana], unread: false,
                lastStatus: status("11", content: "<p>The ending was sad</p>")),
            Conversation(id: "3", accounts: [me, ana], unread: false, lastStatus: status("12")),
        ]
        fetched.photos = [
            "home": [
                status("p1", content: "<p>politics</p>", media: [picture("a")]),
                status("p2", content: "<p>the ending</p>", media: [picture("b")]),
                status("p3", media: [picture("c")]),
            ]
        ]
        fetched.wantedSources = ["home"]

        var snapshot = merge(fetched)
        let rows = snapshot.messages?.conversations ?? []
        #expect(rows.map(\.id) == ["2", "3"])
        #expect(rows.first?.text.contains("Films") == true)
        #expect(rows.first?.text.contains("sad") == false)
        // The unread count is the server's, filtered or not.
        #expect(snapshot.messages?.unread == 1)

        _ = WidgetSnapshotWriter.pictures(for: fetched, serverAccountID: "me", in: &snapshot)
        #expect(snapshot.photoSet(for: .home)?.photos.map(\.statusID) == ["p3"])
    }

    @Test("A fresh snapshot is kept unless a widget asks for something it lacks")
    func refreshDecision() {
        let fresh = WidgetSnapshot(
            accountID: accountID, handle: "@me", writtenAt: now.addingTimeInterval(-60),
            photoSets: [.init(sourceKey: "home", photos: [])])
        #expect(!WidgetSnapshotWriter.needsRefresh(fresh, sources: [.home], now: now))
        #expect(WidgetSnapshotWriter.needsRefresh(fresh, sources: [.hashtag("cats")], now: now))

        let old = WidgetSnapshot(
            accountID: accountID, handle: "@me",
            writtenAt: now.addingTimeInterval(-WidgetSnapshotWriter.minimumInterval))
        #expect(WidgetSnapshotWriter.needsRefresh(old, sources: [], now: now))
    }
}
