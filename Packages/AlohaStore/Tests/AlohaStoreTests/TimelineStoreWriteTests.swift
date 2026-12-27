// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import SwiftData
import Testing

@testable import AlohaStore

@Suite("Timeline store writes")
struct TimelineStoreWriteTests {
    private let container = StoreContainer.make(inMemory: true)
    private let accountID = UUID()
    private let key = "home:home"

    private var timelines: TimelineStore { TimelineStore(modelContainer: container) }

    private func status(_ id: String, favourites: Int = 0, content: String? = nil) -> Status {
        Status(
            id: id, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            content: content ?? "<p>Post \(id)</p>",
            account: Account(id: "1", username: "alice", acct: "alice@example.test"),
            favouritesCount: favourites)
    }

    /// The stored records, read on a context of their own, as a launch would.
    private func records() throws -> [String: StatusRecord] {
        let context = ModelContext(container)
        let accountID = accountID
        let all = try context.fetch(
            FetchDescriptor<StatusRecord>(predicate: #Predicate { $0.accountID == accountID }))
        return Dictionary(all.map { ($0.serverID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @Test("Writing without reading back stores what apply stores")
    func writeMatchesApply() async throws {
        let store = timelines
        try await store.write(
            page: ["3", "2", "1"].map { status($0) }, accountID: accountID, timelineKey: key,
            direction: .cold, pageWasFull: false)
        try await store.write(
            page: ["9", "8", "7"].map { status($0) }, accountID: accountID, timelineKey: key,
            direction: .newer, pageWasFull: true)

        let cached = try await store.cachedTimeline(accountID: accountID, timelineKey: key)
        #expect(cached.compactMap(\.status).map(\.id) == ["9", "8", "7", "3", "2", "1"])
        #expect(cached.count { if case .gap = $0 { true } else { false } } == 1)
    }

    @Test("The head of a cached timeline says whether there is more under it")
    func cachedHead() async throws {
        let store = timelines
        try await store.write(
            page: ["5", "4", "3", "2", "1"].map { status($0) }, accountID: accountID,
            timelineKey: key, direction: .cold, pageWasFull: false)

        let part = try await store.cachedHead(accountID: accountID, timelineKey: key, limit: 3)
        #expect(part.rows.map(\.id) == ["5", "4", "3"])
        #expect(!part.isWhole)
        // Exactly as many as asked for is all there is.
        let whole = try await store.cachedHead(accountID: accountID, timelineKey: key, limit: 5)
        #expect(whole.rows.map(\.id) == ["5", "4", "3", "2", "1"])
        #expect(whole.isWhole)
    }

    /// Most of every refresh is the head fetched again, unchanged. Writing
    /// each of those forty again — encoded, classified, its HTML parsed for
    /// the plain text — every thirty seconds was the bulk of a poll's cost.
    @Test("An unchanged copy is left alone; a changed one is written")
    func unchangedCopiesAreSkipped() async throws {
        let store = timelines
        let page = ["3", "2", "1"].map { status($0) }
        try await store.write(
            page: page, accountID: accountID, timelineKey: key, direction: .cold,
            pageWasFull: false)
        let first = try records()
        let stamp = try #require(first["2"]?.cachedAt)

        // The same page a minute later: nothing is rewritten.
        try await store.write(
            page: page, accountID: accountID, timelineKey: key, direction: .newer,
            pageWasFull: false, now: stamp.addingTimeInterval(60))
        #expect(try records()["2"]?.cachedAt == stamp)

        // Its counts moved: the new copy is stored, and so is its text.
        let edited = [
            status("3"), status("2", favourites: 5, content: "<p>Edited</p>"), status("1"),
        ]
        try await store.write(
            page: edited, accountID: accountID, timelineKey: key, direction: .newer,
            pageWasFull: false, now: stamp.addingTimeInterval(120))
        let after = try records()
        #expect(after["2"]?.status?.favouritesCount == 5)
        #expect(after["2"]?.plainText.contains("Edited") == true)
        #expect(after["3"]?.cachedAt == first["3"]?.cachedAt)
    }

    /// The orphan sweep reads `cachedAt` in days; an unchanged copy seen
    /// again after a while still moves it on.
    @Test("An unchanged copy seen again after an hour refreshes its stamp")
    func staleStampIsRefreshed() async throws {
        let store = timelines
        let page = [status("1")]
        try await store.write(
            page: page, accountID: accountID, timelineKey: key, direction: .cold,
            pageWasFull: false)
        let stamp = try #require(try records()["1"]?.cachedAt)

        let later = stamp.addingTimeInterval(TimelineStore.cachedAtRefreshInterval + 60)
        try await store.write(
            page: page, accountID: accountID, timelineKey: key, direction: .newer,
            pageWasFull: false, now: later)
        #expect(try records()["1"]?.cachedAt == later)
    }

    @Test("A batch of new and known statuses, one listed twice, stores each once")
    func batchUpsert() async throws {
        let store = timelines
        try await store.write(
            page: [status("2"), status("1")], accountID: accountID, timelineKey: key,
            direction: .cold, pageWasFull: false)

        try await store.write(
            page: [status("4"), status("3"), status("4"), status("2", favourites: 3)],
            accountID: accountID, timelineKey: key, direction: .newer, pageWasFull: false)

        let stored = try records()
        #expect(Set(stored.keys) == ["1", "2", "3", "4"])
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<StatusRecord>()) == 4)
        #expect(stored["2"]?.status?.favouritesCount == 3)
        let cached = try await store.cachedTimeline(accountID: accountID, timelineKey: key)
        #expect(cached.compactMap(\.status).map(\.id) == ["4", "3", "2", "1"])
    }

    @Test("A status written alone still goes through the batch")
    func singleUpsert() async throws {
        let store = timelines
        try await store.updateStatus(accountID: accountID, status: status("5", favourites: 1))
        try await store.updateStatus(accountID: accountID, status: status("5", favourites: 2))
        #expect(try records()["5"]?.status?.favouritesCount == 2)
        let context = ModelContext(container)
        #expect(try context.fetchCount(FetchDescriptor<StatusRecord>()) == 1)
    }

    @Test("A partial status response cannot erase cached content or media")
    func partialStatusPreservesCachedFields() async throws {
        let store = timelines
        let attachment = MediaAttachment(
            id: "media-1", type: .image,
            url: URL(string: "https://media.example.test/full.png"))
        let complete = Status(
            id: "partial-1", content: "<p>Complete</p>",
            account: Account(id: "1", username: "alice", acct: "alice@example.test"),
            mediaAttachments: [attachment])
        _ = try await store.apply(
            page: [complete], accountID: accountID, timelineKey: key,
            direction: .cold, pageWasFull: false)

        var object = try #require(
            JSONSerialization.jsonObject(with: StatusRecord.payloadEncoder.encode(complete))
                as? [String: Any])
        object.removeValue(forKey: "content")
        object.removeValue(forKey: "media_attachments")
        let partialData = try JSONSerialization.data(withJSONObject: object)
        let partial = try AlohaJSON.decoder.decode(Status.self, from: partialData)
        #expect(partial.content.isEmpty)
        #expect(partial.mediaAttachments.isEmpty)

        let rows = try await store.apply(
            page: [partial], accountID: accountID, timelineKey: key,
            direction: .newer, pageWasFull: false)

        let displayed = try #require(rows.compactMap(\.status).first)
        let stored = try #require(try records()["partial-1"]?.status)
        #expect(displayed.content == complete.content)
        #expect(displayed.mediaAttachments == complete.mediaAttachments)
        #expect(stored.content == complete.content)
        #expect(stored.mediaAttachments == complete.mediaAttachments)

        var emptyObject = try #require(
            JSONSerialization.jsonObject(with: StatusRecord.payloadEncoder.encode(complete))
                as? [String: Any])
        emptyObject["content"] = ""
        emptyObject["media_attachments"] = []
        let explicitEmpty = try AlohaJSON.decoder.decode(
            Status.self, from: JSONSerialization.data(withJSONObject: emptyObject))
        try await store.updateStatus(accountID: accountID, status: explicitEmpty)
        let cleared = try #require(try records()["partial-1"]?.status)
        #expect(cleared.content.isEmpty)
        #expect(cleared.mediaAttachments.isEmpty)
    }

    @Test("One malformed attachment preserves the complete cached attachment list")
    func lossyAttachmentsDoNotEraseCachedMedia() async throws {
        let store = timelines
        let attachments = [
            MediaAttachment(
                id: "media-1", type: .image,
                url: URL(string: "https://media.example.test/one.png")),
            MediaAttachment(
                id: "media-2", type: .image,
                url: URL(string: "https://media.example.test/two.png")),
        ]
        let complete = Status(
            id: "lossy-media", content: "<p>Complete</p>",
            account: Account(id: "1", username: "alice", acct: "alice@example.test"),
            mediaAttachments: attachments)
        try await store.updateStatus(accountID: accountID, status: complete)

        var object = try #require(
            JSONSerialization.jsonObject(with: StatusRecord.payloadEncoder.encode(complete))
                as? [String: Any])
        let validAttachments = try #require(object["media_attachments"] as? [Any])
        object["media_attachments"] = [validAttachments[0], "malformed"]
        let partial = try AlohaJSON.decoder.decode(
            Status.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(partial.mediaAttachments.count == 1)
        #expect(!partial.hasWireField("media_attachments"))

        try await store.updateStatus(accountID: accountID, status: partial)

        let stored = try #require(try records()["lossy-media"]?.status)
        #expect(stored.mediaAttachments.map(\.id) == ["media-1", "media-2"])
    }
}
