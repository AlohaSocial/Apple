// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaModels
import Foundation
import OSLog
import SwiftData

public struct TimelineStatusUpdate: Sendable {
    public static let notification = Notification.Name("aloha.timelineStatusUpdate")
    public let accountID: UUID
    public let status: Status
    /// An optimistic copy the server has not answered for yet. A list holds
    /// it against any page fetched meanwhile, until the final copy — the
    /// server's, or the original put back — arrives as a later update.
    public let isProvisional: Bool
    public init(accountID: UUID, status: Status, isProvisional: Bool = false) {
        self.accountID = accountID
        self.status = status
        self.isProvisional = isProvisional
    }

    func post() { StoreAnnouncement.post(Self.notification, object: self) }
}

/// How the store tells lists on screen what it did.
enum StoreAnnouncement {
    /// On the main thread: views listen (`onReceive`), and the store works on
    /// a queue of its own. Queued before the call that caused it returns, so
    /// main-actor code that awaited the call finds it already announced.
    static func post(_ name: Notification.Name, object: any Sendable) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: name, object: object)
        }
    }
}

/// Every write to the store goes through here, on a background context.
/// Views never touch a `ModelContext`.
public actor TimelineStore: ModelActor {
    public nonisolated let modelExecutor: any ModelExecutor
    public nonisolated let modelContainer: ModelContainer

    /// Any thread may make one; its calls never run on the caller's
    /// (`StoreExecutor`).
    public init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
        modelExecutor = StoreExecutor(modelContainer)
    }

    private static let logger = Logger(subsystem: "social.aloha.app", category: "store")
    private static let parser = StatusHTMLParser()

    // MARK: - Reading

    public func slots(
        accountID: UUID, timelineKey: String, limit: Int = CachePolicy.homeTimelineLimit
    ) throws -> [TimelineMerge.Slot] {
        var descriptor = FetchDescriptor<TimelineEntry>(
            predicate: #Predicate {
                $0.accountID == accountID && $0.timelineKey == timelineKey
            },
            sortBy: [SortDescriptor(\.position, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).map {
            TimelineMerge.Slot(
                statusID: $0.statusServerID, position: $0.position, isGapMarker: $0.isGapMarker)
        }
    }

    public func statuses(accountID: UUID, ids: [String]) throws -> [String: Status] {
        guard !ids.isEmpty else { return [:] }
        let wanted = Set(ids)
        let descriptor = FetchDescriptor<StatusRecord>(
            predicate: #Predicate {
                $0.accountID == accountID && wanted.contains($0.serverID)
            }
        )
        var result: [String: Status] = [:]
        for record in try modelContext.fetch(descriptor) {
            if let status = record.status { result[record.serverID] = status }
        }
        return result
    }

    /// The cached timeline in display order, statuses resolved, gap markers
    /// preserved as their own rows.
    public func cachedTimeline(
        accountID: UUID, timelineKey: String
    ) throws -> [TimelineRow] {
        try rows(of: slots(accountID: accountID, timelineKey: timelineKey), accountID: accountID)
    }

    /// The top of the cached timeline, and whether that is all of it: what a
    /// timeline opening paints while the rest, up to five hundred posts to
    /// decode, is still being read.
    public func cachedHead(
        accountID: UUID, timelineKey: String, limit: Int
    ) throws -> (rows: [TimelineRow], isWhole: Bool) {
        let found = try slots(accountID: accountID, timelineKey: timelineKey, limit: limit + 1)
        return (
            try rows(of: Array(found.prefix(limit)), accountID: accountID),
            found.count <= limit
        )
    }

    private func rows(of slots: [TimelineMerge.Slot], accountID: UUID) throws -> [TimelineRow] {
        let statusIDs = slots.filter { !$0.isGapMarker }.map(\.statusID)
        let resolved = try statuses(accountID: accountID, ids: statusIDs)

        return slots.compactMap { slot in
            if slot.isGapMarker { return .gap(id: slot.statusID) }
            guard let status = resolved[slot.statusID] else { return nil }
            return .status(status)
        }
    }

    /// The newest few posts of a cached timeline, for a surface that shows
    /// only those — a widget, which has a tight memory budget and no use for
    /// the other four hundred and ninety.
    public func latestStatuses(
        accountID: UUID, timelineKey: String, limit: Int
    ) throws -> [Status] {
        guard limit > 0 else { return [] }
        var descriptor = FetchDescriptor<TimelineEntry>(
            predicate: #Predicate {
                $0.accountID == accountID && $0.timelineKey == timelineKey && !$0.isGapMarker
            },
            sortBy: [SortDescriptor(\.position, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        let ids = try modelContext.fetch(descriptor).map(\.statusServerID)
        let resolved = try statuses(accountID: accountID, ids: ids)
        return ids.compactMap { resolved[$0] }
    }

    // MARK: - Writing

    /// Applies a fetched page. Returns the resulting rows so the caller can
    /// render without a second read.
    ///
    /// The read-back decodes every row of the timeline — up to five hundred
    /// statuses. A caller that merges its own rows in memory has no use for
    /// it and writes with `write(page:…)` instead.
    ///
    /// - Parameter preserving: statuses whose cached copy is newer than the
    ///   page's — an interaction confirmed, or still in flight, after the page
    ///   was asked for. Their cached copy is kept, in the store and in the
    ///   rows returned, so a page that was already on the wire cannot revert
    ///   a like the reader can see.
    @discardableResult
    public func apply(
        page: [Status],
        accountID: UUID,
        timelineKey: String,
        direction: TimelineMerge.Direction,
        pageWasFull: Bool,
        preserving: Set<String> = []
    ) throws -> [TimelineRow] {
        let written = try merge(
            page: page, accountID: accountID, timelineKey: timelineKey,
            direction: direction, pageWasFull: pageWasFull, preserving: preserving)

        let statusesByID = Dictionary(
            written.pageCopies.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let cached = try statuses(
            accountID: accountID,
            ids: written.plan.slots.filter { !$0.isGapMarker }.map(\.statusID))

        return written.slots.compactMap { slot in
            if slot.isGapMarker { return .gap(id: slot.statusID) }
            if let status = statusesByID[slot.statusID] ?? cached[slot.statusID] {
                return .status(status)
            }
            return nil
        }
    }

    /// Writes a fetched page exactly as `apply` does, without reading the
    /// timeline back: for the timeline on screen, which merges the same page
    /// into its own rows (`TimelineModel.merging`).
    ///
    /// - Parameter now: when the write happens; a test moves it.
    public func write(
        page: [Status],
        accountID: UUID,
        timelineKey: String,
        direction: TimelineMerge.Direction,
        pageWasFull: Bool,
        preserving: Set<String> = [],
        now: Date = Date()
    ) throws {
        _ = try merge(
            page: page, accountID: accountID, timelineKey: timelineKey,
            direction: direction, pageWasFull: pageWasFull, preserving: preserving, now: now)
    }

    private struct Written {
        var plan: TimelineMerge.Plan
        var slots: [TimelineMerge.Slot]
        var pageCopies: [Status]
    }

    private func merge(
        page: [Status],
        accountID: UUID,
        timelineKey: String,
        direction: TimelineMerge.Direction,
        pageWasFull: Bool,
        preserving: Set<String>,
        now: Date = Date()
    ) throws -> Written {
        let existing = try slots(accountID: accountID, timelineKey: timelineKey)
        let plan = TimelineMerge.plan(
            existing: existing,
            page: page.map(\.id),
            direction: direction,
            pageWasFull: pageWasFull
        )

        // Only where the cache really has the newer copy: a preserved status
        // the cache never held is written from the page, or its row would
        // point at nothing. A boost of a preserved post keeps the boost and
        // carries the cached copy of the post inside it.
        let incompleteIDs = Set(page.filter(\.hasIncompleteContent).map(\.id))
        let cached =
            incompleteIDs.isEmpty
            ? [:] : try statuses(accountID: accountID, ids: Array(incompleteIDs))
        let kept =
            preserving.isEmpty
            ? [:] : try statuses(accountID: accountID, ids: Array(preserving))
        let pageCopies: [Status] = page.compactMap { status in
            if kept[status.id] != nil { return nil }
            let completed =
                cached[status.id].map {
                    status.preservingMissingFields(from: $0)
                } ?? status
            guard let inner = completed.reblog?.value.id, let cachedInner = kept[inner] else {
                return completed
            }
            var boost = completed
            boost.reblog = Box(cachedInner)
            return boost
        }

        // Capped before the write rather than trimmed after it: a second
        // fetch with a `fetchOffset` does not see pending inserts the way the
        // offset implies, and would delete the rows just added.
        //
        // The cap is on what is kept for next time, not on how far anybody
        // may scroll: the timeline on screen merges its own rows in memory
        // (`TimelineModel`), so a page below the cap still reaches the
        // reader. Here it is simply not written.
        let slots = Array(plan.slots.prefix(CachePolicy.limit(forTimelineKey: timelineKey)))
        let keptIDs = Set(slots.map(\.statusID))
        let inserted = Set(plan.insertedStatusIDs)

        // Statuses are stored once and shared; a timeline only points at them.
        // A new one below the cap would be an orphan the moment it was saved.
        // A status already cached may have been edited or had its counts move.
        try upsert(
            statuses: pageCopies.filter { !inserted.contains($0.id) || keptIDs.contains($0.id) },
            accountID: accountID, now: now)

        try replaceEntries(accountID: accountID, timelineKey: timelineKey, slots: slots)
        try modelContext.save()

        assert(TimelineMerge.isWellFormed(slots), "timeline merge produced a malformed order")
        return Written(plan: plan, slots: slots, pageCopies: pageCopies)
    }

    public func upsert(status: Status, accountID: UUID) throws {
        try upsert(statuses: [status], accountID: accountID)
    }

    /// How stale a cached copy's `cachedAt` may grow before an unchanged
    /// copy arriving again refreshes it. Only the orphan sweep reads it, in
    /// days (`CachePolicy.orphanStatusLifetime`); touching it on every poll
    /// rewrote forty rows every thirty seconds for nothing.
    static let cachedAtRefreshInterval: TimeInterval = 3_600

    /// Every status's cached copy, looked up in one fetch rather than one per
    /// status. A copy whose payload has not changed — most of every refresh:
    /// the head of a timeline, fetched again — is left alone, without
    /// re-classifying it or parsing its HTML for the plain text again.
    func upsert(statuses: [Status], accountID: UUID, now: Date = Date()) throws {
        guard !statuses.isEmpty else { return }
        let wanted = Set(statuses.map(\.id))
        let descriptor = FetchDescriptor<StatusRecord>(
            predicate: #Predicate {
                $0.accountID == accountID && wanted.contains($0.serverID)
            }
        )
        var records = Dictionary(
            try modelContext.fetch(descriptor).map { ($0.serverID, $0) },
            uniquingKeysWith: { first, _ in first })

        for status in statuses {
            if let existing = records[status.id] {
                let status =
                    existing.status.map {
                        status.preservingMissingFields(from: $0)
                    } ?? status
                let payload = (try? StatusRecord.payloadEncoder.encode(status)) ?? Data()
                if !payload.isEmpty, existing.payload == payload {
                    if now.timeIntervalSince(existing.cachedAt) > Self.cachedAtRefreshInterval {
                        existing.cachedAt = now
                    }
                    continue
                }
                existing.update(
                    status: status, payload: payload,
                    contentKind: ContentClassifier.classify(status),
                    plainText: Self.parser.plainText(status.displayed.content))
            } else {
                let record = StatusRecord(
                    accountID: accountID, status: status,
                    contentKind: ContentClassifier.classify(status),
                    plainText: Self.parser.plainText(status.displayed.content))
                modelContext.insert(record)
                // A page can list a post twice; the second listing updates
                // the row the first one inserted rather than adding another.
                records[status.id] = record
            }
        }
    }

    /// An optimistic action, and then what the server confirmed or refused.
    ///
    /// Lists on screen are told even when the cache could not be written: a
    /// provisional copy whose final one never announced itself would hold
    /// the row against every refresh until it timed out.
    ///
    /// - Parameter provisional: the optimistic copy, before the server has
    ///   answered (`TimelineStatusUpdate.isProvisional`).
    public func updateStatus(accountID: UUID, status: Status, provisional: Bool = false) throws {
        defer {
            TimelineStatusUpdate(
                accountID: accountID, status: status.displayed, isProvisional: provisional
            ).post()
        }
        try upsert(status: status, accountID: accountID)
        try modelContext.save()
    }

    /// A delete over streaming, or a 404 on refetch: the status goes, and so
    /// does every timeline entry pointing at it. Lists on screen are told
    /// even when the cache could not be written: the post is gone either way.
    public func deleteStatus(accountID: UUID, serverID: String) throws {
        defer { TimelineStatusRemoval(accountID: accountID, statusIDs: [serverID]).post() }
        try modelContext.delete(
            model: StatusRecord.self,
            where: #Predicate { $0.accountID == accountID && $0.serverID == serverID })
        try modelContext.delete(
            model: TimelineEntry.self,
            where: #Predicate { $0.accountID == accountID && $0.statusServerID == serverID })
        try modelContext.save()
    }

    /// Diffs rather than deleting and re-inserting.
    ///
    /// A batch `delete(model:where:)` and an `insert` in the same save is not
    /// safe here: the batch delete is applied at save time and takes the rows
    /// just inserted with it, leaving the timeline empty. Diffing also avoids
    /// churning every row on a refresh that added three.
    private func replaceEntries(
        accountID: UUID, timelineKey: String, slots: [TimelineMerge.Slot]
    ) throws {
        let existing = try modelContext.fetch(
            FetchDescriptor<TimelineEntry>(
                predicate: #Predicate {
                    $0.accountID == accountID && $0.timelineKey == timelineKey
                }))

        var byID = Dictionary(
            existing.map { ($0.statusServerID, $0) }, uniquingKeysWith: { first, _ in first })

        for slot in slots {
            if let row = byID.removeValue(forKey: slot.statusID) {
                row.position = slot.position
                row.isGapMarker = slot.isGapMarker
            } else {
                modelContext.insert(
                    TimelineEntry(
                        accountID: accountID, timelineKey: timelineKey,
                        statusServerID: slot.statusID, position: slot.position,
                        isGapMarker: slot.isGapMarker))
            }
        }

        // Whatever the new order does not mention is no longer in this timeline
        // — a closed gap, or a row trimmed off the end.
        for orphan in byID.values { modelContext.delete(orphan) }
    }

    // MARK: - Sweeping

    /// Budgeted so it cannot stall a launch (docs/04 §4).
    ///
    /// In order: timelines nobody has added to for a while go, notifications
    /// past the limit go, and then the statuses nothing points at any more.
    /// Each step only ever shrinks what the next one has to keep.
    public func sweep(
        now: Date = Date(), maximumDeletions: Int = CachePolicy.maximumDeletionsPerPass
    ) throws {
        var entries = FetchDescriptor<TimelineEntry>()
        entries.propertiesToFetch = [
            \.accountID, \.timelineKey, \.statusServerID, \.insertedAt, \.isGapMarker,
        ]
        let (droppedTimelines, keptEntries) = try sweepTimelines(
            try modelContext.fetch(entries), now: now)
        let droppedNotifications = try trimNotifications()
        let droppedStatuses = try sweepStatuses(
            keptEntries: keptEntries, now: now, budget: maximumDeletions)

        let relationshipCutoff = now.addingTimeInterval(-CachePolicy.relationshipLifetime)
        try modelContext.delete(
            model: RelationshipRecord.self, where: #Predicate { $0.cachedAt < relationshipCutoff })

        let watchCutoff = now.addingTimeInterval(-CachePolicy.watchPositionLifetime)
        try modelContext.delete(
            model: WatchPositionRecord.self, where: #Predicate { $0.updatedAt < watchCutoff })

        try modelContext.save()
        Self.logger.debug(
            """
            sweep removed \(droppedTimelines, privacy: .public) timelines, \
            \(droppedNotifications, privacy: .public) notifications, \
            \(droppedStatuses, privacy: .public) orphaned statuses
            """)
    }

    /// Drops the cached copy of every timeline that may age — a profile, a
    /// tag, a list — once nothing has been added to it for
    /// `otherTimelineLifetime`, and beyond the `otherTimelineCount` most
    /// recently added to per account. Each holds up to two hundred rows, and
    /// one is made for every profile and tag somebody ever opened; kept
    /// forever, they were most of the store. Opening one again is a cold
    /// load, which opening one does anyway.
    ///
    /// A timeline's newest `insertedAt` is when it last gained a post. A
    /// refresh that found nothing new does not count, which is the right
    /// answer for a profile that has gone quiet.
    ///
    /// Returns how many timelines went, and the entries that stay.
    private func sweepTimelines(
        _ entries: [TimelineEntry], now: Date
    ) throws -> (dropped: Int, kept: [TimelineEntry]) {
        struct Key: Hashable {
            let accountID: UUID
            let timelineKey: String
        }
        let byTimeline = Dictionary(grouping: entries) {
            Key(accountID: $0.accountID, timelineKey: $0.timelineKey)
        }
        let ageing = byTimeline.compactMap { key, rows in
            CachePolicy.ages(timelineKey: key.timelineKey)
                ? (key: key, lastAdded: rows.map(\.insertedAt).max() ?? .distantPast) : nil
        }

        let cutoff = now.addingTimeInterval(-CachePolicy.otherTimelineLifetime)
        var dropped = Set<Key>()
        for (_, timelines) in Dictionary(grouping: ageing, by: \.key.accountID) {
            let newestFirst = timelines.sorted { $0.lastAdded > $1.lastAdded }
            for (index, timeline) in newestFirst.enumerated()
            where index >= CachePolicy.otherTimelineCount || timeline.lastAdded < cutoff {
                dropped.insert(timeline.key)
            }
        }

        // One row at a time rather than a batch delete per timeline: a batch
        // delete lands only at save, and the statuses these rows point at are
        // to be freed in this same pass.
        var kept: [TimelineEntry] = []
        for (key, rows) in byTimeline {
            if dropped.contains(key) {
                for row in rows { modelContext.delete(row) }
            } else {
                kept.append(contentsOf: rows)
            }
        }
        return (dropped.count, kept)
    }

    /// Keeps each account's newest `notificationLimit` notifications. What
    /// is older has long been announced and scrolled past, and a poll only
    /// ever asks for the newest forty, so nothing trimmed comes back as news.
    private func trimNotifications() throws -> Int {
        var trimmed = 0
        for accountID in try modelContext.fetch(FetchDescriptor<AccountRecord>()).map(\.id) {
            var descriptor = FetchDescriptor<NotificationRecord>(
                predicate: #Predicate { $0.accountID == accountID },
                sortBy: [
                    SortDescriptor(\.createdAt, order: .reverse), SortDescriptor(\.serverID),
                ])
            descriptor.fetchOffset = CachePolicy.notificationLimit
            descriptor.propertiesToFetch = [\.createdAt]
            for record in try modelContext.fetch(descriptor) {
                modelContext.delete(record)
                trimmed += 1
            }
        }
        return trimmed
    }

    /// Statuses cached long ago that no timeline or notification of their
    /// account points at.
    ///
    /// Read oldest first, and as many as there are referenced statuses plus
    /// the deletion budget: at most that many of them can be ones to keep,
    /// so every pass deletes either its whole budget or every orphan there
    /// is. An unsorted read capped at the budget alone could return the same
    /// still-referenced rows on every pass and delete nothing, ever.
    private func sweepStatuses(
        keptEntries: [TimelineEntry], now: Date, budget: Int
    ) throws -> Int {
        struct Reference: Hashable {
            let accountID: UUID
            let serverID: String
        }
        // Per account: two accounts on one server share ids, and each keeps
        // its own copy of a post.
        var referenced = Set<Reference>()
        for entry in keptEntries where !entry.isGapMarker {
            referenced.insert(Reference(accountID: entry.accountID, serverID: entry.statusServerID))
        }
        var notifications = FetchDescriptor<NotificationRecord>(
            predicate: #Predicate { $0.statusServerID != nil })
        notifications.propertiesToFetch = [\.accountID, \.statusServerID]
        for record in try modelContext.fetch(notifications) {
            guard let serverID = record.statusServerID else { continue }
            referenced.insert(Reference(accountID: record.accountID, serverID: serverID))
        }

        let orphanCutoff = now.addingTimeInterval(-CachePolicy.orphanStatusLifetime)
        var descriptor = FetchDescriptor<StatusRecord>(
            predicate: #Predicate { $0.cachedAt < orphanCutoff },
            sortBy: [SortDescriptor(\.cachedAt), SortDescriptor(\.serverID)])
        descriptor.fetchLimit = referenced.count + budget
        descriptor.propertiesToFetch = [\.accountID, \.serverID]

        var deletions = 0
        for record in try modelContext.fetch(descriptor) {
            guard deletions < budget else { break }
            let reference = Reference(accountID: record.accountID, serverID: record.serverID)
            guard !referenced.contains(reference) else { continue }
            modelContext.delete(record)
            deletions += 1
        }
        return deletions
    }

    /// Everything by one author, gone from every timeline at once. Blocking
    /// somebody and still seeing them until the next refresh is not blocking.
    public func removeEverything(fromAccount authorID: String, accountID: UUID) throws {
        var removed: [String] = []
        // By author as well as by id: lists that do not read the cache hold
        // posts of theirs it never had.
        defer {
            TimelineStatusRemoval(
                accountID: accountID, statusIDs: Set(removed), authorID: authorID
            ).post()
        }
        let records = try modelContext.fetch(
            FetchDescriptor<StatusRecord>(predicate: #Predicate { $0.accountID == accountID }))

        for record in records {
            guard let status = record.status else { continue }
            if status.account.id == authorID || status.displayed.account.id == authorID {
                removed.append(record.serverID)
                modelContext.delete(record)
            }
        }

        let gone = Set(removed)
        let entries = try modelContext.fetch(
            FetchDescriptor<TimelineEntry>(predicate: #Predicate { $0.accountID == accountID }))
        for entry in entries where gone.contains(entry.statusServerID) {
            modelContext.delete(entry)
        }

        try modelContext.save()
    }

    /// Removing an account takes everything of that account's with it —
    /// immediately and completely (docs/11 §2).
    public func deleteEverything(forAccount accountID: UUID) throws {
        try modelContext.delete(
            model: TimelineEntry.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: StatusRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: NotificationRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: DraftRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: MarkerRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: WatchPositionRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: FilterRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(
            model: RelationshipRecord.self, where: #Predicate { $0.accountID == accountID })
        try modelContext.delete(model: AccountRecord.self, where: #Predicate { $0.id == accountID })
        try modelContext.save()
    }
}

/// What a timeline hands a view: a post, or a hole to fill.
public enum TimelineRow: Sendable, Hashable, Identifiable {
    case status(Status)
    case gap(id: String)
    /// A "You're caught up" divider placed above the given status ID: the
    /// newest post the reader had seen, with everything above it new.
    case caughtUpDivider(above: String)

    public var id: String {
        switch self {
        case .status(let status): status.id
        case .gap(let id): id
        case .caughtUpDivider(let above): "caughtUp-\(above)"
        }
    }

    public var status: Status? {
        if case .status(let status) = self { return status }
        return nil
    }
}
