// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

/// The pure decision behind inserting a fetched page into a cached timeline.
///
/// Kept free of SwiftData so it can be tested exhaustively — the gap rules are
/// where a client of this kind most often goes quietly wrong (docs/08 §8).
public enum TimelineMerge {

    /// One row of a cached timeline, in display order.
    public struct Slot: Sendable, Hashable {
        public var statusID: String
        public var position: Int64
        public var isGapMarker: Bool

        public init(statusID: String, position: Int64, isGapMarker: Bool = false) {
            self.statusID = statusID
            self.position = position
            self.isGapMarker = isGapMarker
        }

        /// A gap's id names the boundary it sits at, so closing it is idempotent.
        public static func gap(below statusID: String, position: Int64) -> Slot {
            Slot(statusID: "gap:\(statusID)", position: position, isGapMarker: true)
        }
    }

    public struct Plan: Sendable, Hashable {
        /// The timeline as it should be after the merge, in order.
        public var slots: [Slot]
        /// Statuses to write to the shared store.
        public var insertedStatusIDs: [String]
        /// Gap markers to remove, because this page closed them.
        public var closedGapIDs: [String]
        /// Gap markers to add.
        public var openedGapIDs: [String]

        public var isEmpty: Bool {
            insertedStatusIDs.isEmpty && closedGapIDs.isEmpty && openedGapIDs.isEmpty
        }
    }

    public enum Direction: Sendable, Hashable {
        /// A refresh: the head of the timeline, merged above the cache. A gap
        /// opens only where the page does not reach the cache.
        case newer
        /// Infinite scroll: `max_id` from the oldest cached row.
        case older
        /// A cold load, or a pull that replaces everything.
        case cold
        /// Filling a specific gap, which is closed only when the page proves
        /// the two ranges now touch.
        case fillingGap(id: String)
        /// Filling a gap from its lower edge: `min_id` of the row just below
        /// it, so what arrives joins the range the reader is in rather than
        /// the one above. The gap stays above the page, under the same row,
        /// until a page reaches the range above it.
        case fillingGapFromBelow(id: String)
    }

    /// - Parameters:
    ///   - existing: the cached timeline, in display order.
    ///   - page: what the server just returned, in the server's order.
    ///   - pageWasFull: the **query** returned `limit` rows. Decided on what the
    ///     query returned, not on what survived filtering — counting filtered
    ///     rows out would make a filtered page look like the end of the list.
    public static func plan(
        existing: [Slot],
        page: [String],
        direction: Direction,
        pageWasFull: Bool
    ) -> Plan {
        // A server can list a post twice in one page — offset paging that
        // shifted under a new post, a boost and its original folded to one
        // id — and every rule below would then place it twice. Two rows with
        // one id are two list rows with one identity, which the list cannot
        // tell apart: rows jump, or vanish. The first listing wins; it is the
        // one the server put higher.
        let page = uniqued(page)
        guard !page.isEmpty else {
            // An empty page while filling a gap proves there is nothing between
            // the two ranges, so the gap closes.
            switch direction {
            case .fillingGap(let id), .fillingGapFromBelow(let id):
                return Plan(
                    slots: existing.filter { $0.statusID != id },
                    insertedStatusIDs: [], closedGapIDs: [id], openedGapIDs: [])
            case .newer, .older, .cold:
                break
            }
            return Plan(slots: existing, insertedStatusIDs: [], closedGapIDs: [], openedGapIDs: [])
        }

        var plan: Plan
        switch direction {
        case .cold:
            let slots = numbered(page, from: 0)
            plan = Plan(
                slots: slots, insertedStatusIDs: page,
                closedGapIDs: existing.filter(\.isGapMarker).map(\.statusID),
                openedGapIDs: [])

        case .newer:
            plan = planNewer(existing: existing, page: page, pageWasFull: pageWasFull)

        case .older:
            plan = planOlder(existing: existing, page: page)

        case .fillingGap(let id):
            plan = planGapFill(existing: existing, page: page, gapID: id, pageWasFull: pageWasFull)

        case .fillingGapFromBelow(let id):
            plan = planGapFillFromBelow(
                existing: existing, page: page, gapID: id, pageWasFull: pageWasFull)
        }

        // The store reads a timeline back sorted by position, so an order the
        // positions do not agree with is the order somebody sees next launch.
        // Every plan above keeps them descending; this is the net under that,
        // and costs one pass over a list that is about to be written anyway.
        if !positionsDescend(plan.slots) { plan.slots = renumbered(plan.slots) }
        return plan
    }

    /// Room left between a new page and the rows it may not touch, so the
    /// gap between them can be filled a page at a time without renumbering.
    static let gapReserve: Int64 = 1_024

    // MARK: - Newer

    private static func planNewer(existing: [Slot], page: [String], pageWasFull: Bool) -> Plan {
        let known = Set(existing.map(\.statusID))
        let fresh = page.filter { !known.contains($0) }
        guard !fresh.isEmpty else {
            return Plan(slots: existing, insertedStatusIDs: [], closedGapIDs: [], openedGapIDs: [])
        }

        // A refresh asks for the head of the timeline, not for what follows
        // the newest cached row, so most pages reach back into the cache.
        // Where one does, the page and the cache touch and there is nothing
        // between them to load: opening a gap there, as every full page once
        // did, put a "load more" row under each refresh that had nothing
        // behind it.
        guard let overlap = page.firstIndex(where: known.contains) else {
            return planNewerWithoutOverlap(
                existing: existing, page: fresh, pageWasFull: pageWasFull)
        }

        // Above the first cached row: newer than everything held, so on top,
        // directly — the two ranges touch, so no room is reserved for a gap.
        let above = Array(page[..<overlap])
        let topPosition = existing.first?.position ?? 0
        let head = numbered(above, from: topPosition + Int64(above.count), descending: true)

        // Below it: rows the cache lacks between rows it has — a post that
        // arrived late, or one a filter hid when the range was first fetched.
        // Each goes under the cached row the page lists just above it.
        var insertions: [String: [String]] = [:]
        var anchor = page[overlap]
        for id in page[(overlap + 1)...] {
            if known.contains(id) {
                anchor = id
            } else {
                insertions[anchor, default: []].append(id)
            }
        }

        // The page is one contiguous range of the server's timeline, so a gap
        // between two rows it lists is a hole it has just shown to be empty.
        var closed: [String] = []
        let firstListed = existing.firstIndex { $0.statusID == page[overlap] }
        let lastListed = page.last(where: known.contains).flatMap { last in
            existing.firstIndex { $0.statusID == last }
        }
        if let firstListed, let lastListed, firstListed < lastListed {
            closed = existing[firstListed...lastListed].filter(\.isGapMarker).map(\.statusID)
        }

        var body: [Slot] = []
        body.reserveCapacity(existing.count + fresh.count - above.count)
        for slot in existing where !closed.contains(slot.statusID) {
            body.append(slot)
            // Positions one below the anchor's; where the row underneath is
            // too close for them, the order check in `plan` renumbers.
            for (offset, id) in (insertions[slot.statusID] ?? []).enumerated() {
                body.append(Slot(statusID: id, position: slot.position - Int64(offset + 1)))
            }
        }

        return Plan(
            slots: head + body, insertedStatusIDs: fresh,
            closedGapIDs: closed, openedGapIDs: [])
    }

    /// A page that shares no row with the cache: everything in it is newer.
    private static func planNewerWithoutOverlap(
        existing: [Slot], page fresh: [String], pageWasFull: Bool
    ) -> Plan {
        let topPosition = existing.first?.position ?? 0
        let opensGap = pageWasFull && !existing.isEmpty
        // What fills the gap later lands between the page and the old top,
        // so the page goes in well above it. Packed directly on top, as it
        // once was, the first fill had one position for forty posts.
        let reserve = opensGap ? gapReserve : 0
        var slots = numbered(
            fresh, from: topPosition + reserve + Int64(fresh.count) + 1, descending: true)
        var opened: [String] = []

        // A full page that does not reach the newest cached row means there
        // may be more between what arrived and what was cached. Insert a gap
        // rather than joining two ranges that may not touch.
        if opensGap, let anchor = fresh.last {
            let gap = Slot.gap(below: anchor, position: (slots.last?.position ?? 0) - 1)
            slots.append(gap)
            opened.append(gap.statusID)
        }

        return Plan(
            slots: slots + existing, insertedStatusIDs: fresh,
            closedGapIDs: [], openedGapIDs: opened)
    }

    // MARK: - Older

    private static func planOlder(existing: [Slot], page: [String]) -> Plan {
        let known = Set(existing.map(\.statusID))
        let fresh = page.filter { !known.contains($0) }
        guard !fresh.isEmpty else {
            return Plan(slots: existing, insertedStatusIDs: [], closedGapIDs: [], openedGapIDs: [])
        }

        let bottom = existing.last?.position ?? 0
        let appended = numbered(fresh, from: bottom - 1, descending: true)
        return Plan(
            slots: existing + appended, insertedStatusIDs: fresh,
            closedGapIDs: [], openedGapIDs: [])
    }

    // MARK: - Gap filling

    private static func planGapFill(
        existing: [Slot], page: [String], gapID: String, pageWasFull: Bool
    ) -> Plan {
        guard let gapIndex = existing.firstIndex(where: { $0.statusID == gapID }) else {
            return Plan(slots: existing, insertedStatusIDs: [], closedGapIDs: [], openedGapIDs: [])
        }

        let known = Set(existing.map(\.statusID))
        let fresh = page.filter { !known.contains($0) }

        let above = Array(existing[..<gapIndex])
        let below = Array(existing[(gapIndex + 1)...])

        // A page shorter than the limit proves the two ranges now touch, so the
        // gap closes. A full page means there is still more in between, so the
        // gap moves down rather than disappearing.
        let gapSurvives = pageWasFull && !fresh.isEmpty

        // Rows between the two neighbours: the page, and the gap if it moves.
        let needed = Int64(fresh.count + (gapSurvives ? 1 : 0))
        let upper = above.last?.position ?? 0
        let lower = below.first?.position ?? (upper - needed - 1)
        // When the neighbours are too close for the page — a gap that has
        // already moved down a few times, say — nothing fits between them
        // without landing on, or below, the rows underneath. The page goes in
        // at a step of one and the whole timeline is renumbered instead.
        let fits = upper - lower - 1 >= needed
        let step = fits ? max(1, (upper - lower) / (needed + 1)) : 1

        var filled: [Slot] = []
        var cursor = upper
        for id in fresh {
            cursor -= step
            filled.append(Slot(statusID: id, position: cursor))
        }

        var opened: [String] = []
        if gapSurvives, let anchor = fresh.last {
            cursor -= step
            let gap = Slot.gap(below: anchor, position: cursor)
            filled.append(gap)
            opened.append(gap.statusID)
        }

        let slots = above + filled + below
        return Plan(
            slots: fits ? slots : renumbered(slots),
            insertedStatusIDs: fresh,
            closedGapIDs: [gapID],
            openedGapIDs: opened
        )
    }

    /// The page is the run of posts immediately newer than the row under
    /// the gap, so it goes directly on top of that row, and the gap stays
    /// above it. It closes when the page reaches a row of the range above —
    /// the two now touch — or is short, which says nothing newer is left
    /// between them.
    private static func planGapFillFromBelow(
        existing: [Slot], page: [String], gapID: String, pageWasFull: Bool
    ) -> Plan {
        guard let gapIndex = existing.firstIndex(where: { $0.statusID == gapID }) else {
            return Plan(slots: existing, insertedStatusIDs: [], closedGapIDs: [], openedGapIDs: [])
        }

        let known = Set(existing.map(\.statusID))
        let fresh = page.filter { !known.contains($0) }
        let above = Array(existing[..<gapIndex])
        let below = Array(existing[(gapIndex + 1)...])
        let aboveIDs = Set(above.map(\.statusID))
        let reachesAbove = page.contains(where: aboveIDs.contains)
        // A full page of nothing new cannot move the gap, and keeping it
        // would ask for the same page forever: it closes.
        let gapSurvives = pageWasFull && !reachesAbove && !fresh.isEmpty

        // The page packs down onto the row under it and the gap sits just
        // under the row above, so the room between them — what the next
        // page from below needs — stays as large as it was.
        let needed = Int64(fresh.count + (gapSurvives ? 1 : 0))
        let lower = below.first?.position ?? 0
        let upper = above.last?.position ?? (lower + gapReserve + needed)
        let fits = upper - lower - 1 >= needed

        var filled: [Slot] = []
        if gapSurvives {
            var gap = existing[gapIndex]
            gap.position = upper - 1
            filled.append(gap)
        }
        for (offset, id) in fresh.enumerated() {
            filled.append(Slot(statusID: id, position: lower + Int64(fresh.count - offset)))
        }

        let slots = above + filled + below
        return Plan(
            slots: fits ? slots : renumbered(slots),
            insertedStatusIDs: fresh,
            closedGapIDs: gapSurvives ? [] : [gapID],
            openedGapIDs: []
        )
    }

    // MARK: - Helpers

    /// `ids` with every repeat after the first left out, in order.
    public static func uniqued(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    private static func numbered(
        _ ids: [String], from start: Int64, descending: Bool = true
    ) -> [Slot] {
        ids.enumerated().map { offset, id in
            Slot(statusID: id, position: descending ? start - Int64(offset) : start + Int64(offset))
        }
    }

    /// The same order, spaced `gapReserve` apart from the top row down.
    ///
    /// The top keeps its position, so a later refresh still lands above it;
    /// the spacing leaves the next few gap fills room of their own. It
    /// rewrites every row's position, which is why it is the exception
    /// rather than the way every merge numbers.
    static func renumbered(_ slots: [Slot]) -> [Slot] {
        let top = slots.first?.position ?? 0
        return slots.enumerated().map { offset, slot in
            var slot = slot
            slot.position = top - Int64(offset) * gapReserve
            return slot
        }
    }

    private static func positionsDescend(_ slots: [Slot]) -> Bool {
        zip(slots, slots.dropFirst()).allSatisfy { $0.position > $1.position }
    }

    /// Removes a status from a timeline, which is what a delete over streaming
    /// or a 404 on refetch means.
    public static func removing(_ statusID: String, from slots: [Slot]) -> [Slot] {
        slots.filter { $0.statusID != statusID }
    }

    /// Whether the cached timeline is ordered and free of duplicates. Used by
    /// the tests and by a debug assertion after every merge.
    public static func isWellFormed(_ slots: [Slot]) -> Bool {
        var seen = Set<String>()
        var lastPosition: Int64?
        for slot in slots {
            if !seen.insert(slot.statusID).inserted { return false }
            if let last = lastPosition, slot.position >= last { return false }
            lastPosition = slot.position
        }
        return true
    }
}
