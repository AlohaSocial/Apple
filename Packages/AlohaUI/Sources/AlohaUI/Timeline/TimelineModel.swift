// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import OSLog
import Observation

/// Drives one timeline: cache-first paint, anchored paging, gap handling, and
/// the client-side filtering a server without the narrowings forces.
@MainActor
@Observable
public final class TimelineModel {
    /// Assigned once per change, through `commit`: every assignment rebuilds
    /// the index over up to five hundred rows and redraws the list.
    public private(set) var rows: [TimelineRow] = [] {
        didSet {
            index = TimelineIndex(rows: rows, webLinks: webLinks)
            if key.mode == .shorts { shorts = Self.shorts(in: index.statuses) }
        }
    }
    /// The posts Shorts has a page for, kept because the pager asks several
    /// times for every page it draws. Empty in every other mode.
    private(set) var shorts: [Status] = []
    /// What the view needs from `rows` besides the rows themselves — ids in
    /// order, a lookup by id, the rotor entries — derived once per change of
    /// `rows`, not on every evaluation of the view's body.
    private(set) var index = TimelineIndex(rows: [], webLinks: [:])
    public private(set) var isRefreshing = false
    public private(set) var isPagingOlder = false
    /// Whether a fetch has finished at least once, with or without posts.
    /// Before that an empty list is one still loading, not one with nothing
    /// in it, and saying "Nothing here yet" over it was a flash of the wrong
    /// screen on every cold open.
    public private(set) var hasCompletedFirstLoad = false
    public private(set) var errorMessage: String?
    public private(set) var isOffline = false
    /// New content never moves the scroll position; it waits behind this
    /// (docs/05 §3).
    public private(set) var pendingNewCount = 0
    /// The rows waiting behind the pill. Readable for the catch-up, which
    /// summarises them with the rest of what arrived (`postsSinceMarker`).
    private(set) var pendingRows: [TimelineRow] = []

    public let key: TimelineKey
    private let session: AccountSession
    private var nextCursor: URL?
    private var refreshTask: Task<Void, Never>?
    /// Set while the cached rows are being read; the view restores the
    /// reading position again once it clears.
    private var cacheLoad: Task<Void, Never>?
    var isReadingCache: Bool { cacheLoad != nil }
    /// Whether the refresh under way fetches only what is newer than the
    /// newest post (`refreshNewPosts`), which a full refresh cannot wait for.
    @ObservationIgnored private var refreshTaskIsIncremental = false
    private var lastRefresh: Date?
    /// When the head of the timeline was last fetched in full — the only
    /// fetch that brings edits, deletions and moved counts of posts already
    /// on screen (see `refreshAnchor`).
    @ObservationIgnored private var lastFullRefresh: Date?
    /// The newest post any refresh has fetched, filtered out here or not:
    /// where the next poll asks the server to start (`since_id`).
    @ObservationIgnored private var newestFetchedID: String?
    /// Set by a gap on a timeline that pages only by link: the next refresh
    /// reloads from the top instead of merging (see `fillGap`).
    @ObservationIgnored private var replacesCacheOnNextRefresh = false
    @ObservationIgnored private var statusUpdates: NotificationSubscription?
    @ObservationIgnored private var statusRemovals: NotificationSubscription?
    /// When the server last confirmed an interaction with a status, per id.
    /// A page fetched *before* that moment carries the older copy and must
    /// not overwrite the confirmation again (see `performRefresh`).
    @ObservationIgnored private var confirmations: [String: Date] = [:]
    /// Statuses with an optimistic copy on screen whose server answer has
    /// not arrived, and since when. Every page is older than that answer, so
    /// none may overwrite the copy (`TimelineStatusUpdate.isProvisional`).
    @ObservationIgnored private var inFlight: [String: Date] = [:]

    /// Where the reader left off when this visit began: the newest home post
    /// they had seen. The timeline opens there and the "caught up" divider
    /// sits above it, and both stay put for the visit while the saved marker
    /// moves on underneath (docs/08 §7).
    public private(set) var visitMarkerID: String?
    /// The home marker as saved, locally and on the server. Only ever moves
    /// to a newer post.
    @ObservationIgnored private var savedMarkerID: String?
    /// Whether the reader's own scrolling has saved a marker this visit, after
    /// which a marker read back late must not move the divider under them.
    @ObservationIgnored private var markerMovedThisVisit = false
    /// The posts on screen, reported by the rows as they come and go, so the
    /// topmost of them can be saved as the marker, and a gap knows which
    /// side of it the reader is on.
    @ObservationIgnored private var visibleStatusIDs: Set<String> = []
    /// Gaps with a fill under way, so a second tap does not ask twice.
    @ObservationIgnored private var fillingGapIDs: Set<String> = []
    @ObservationIgnored private var markerSaveTask: Task<Void, Never>?
    /// The post at the top of the screen when the reader was last here, in
    /// every feed, not only the home one. The model outlives its view when
    /// the shell keeps it (`FeedModels`) — an iPhone Duo folding swaps the
    /// whole shell — and a view built again over it scrolls back here.
    @ObservationIgnored public var readingAnchorID: String?
    @ObservationIgnored private var lastMarkerSave = Date.distantPast
    /// Whether the list is scrolled to its very top, reported by the view.
    /// Only there may new posts go straight into the list: anywhere else they
    /// would move what the reader is looking at, so they wait behind the
    /// pill (docs/05 §3). A list starts at the top.
    @ObservationIgnored public var readerIsAtTop = true
    /// The web links in each post, by row id, for the VoiceOver links rotor
    /// (docs/12 §3). Filled as pages arrive, from the parse the rich-text
    /// cache does anyway, because the view cannot parse inside its body.
    public private(set) var webLinks: [String: [URL]] = [:] {
        didSet { index = TimelineIndex(rows: rows, webLinks: webLinks) }
    }

    /// How the rows are laid out, reported by the view, so a prefetch asks
    /// for the sizes the rows will ask for and lands in the same cache entry.
    @ObservationIgnored public var prefetchGeometry = PrefetchGeometry()

    /// A row the list should put back at the top of the screen: rows were
    /// just added above the one the reader was on (`fillGap` from below),
    /// and they are reading down from it, not up from what arrived.
    public private(set) var keepInPlace: KeepInPlace?

    public struct KeepInPlace: Equatable, Sendable {
        public let statusID: String
        /// Distinguishes two requests for the same row.
        let serial: Int
    }

    /// Each status's filter verdict, decided once per content rather than on
    /// every evaluation of the row — the same object every other list of
    /// posts filters with, in this timeline's context.
    let verdicts: FilterVerdicts

    private let logger = Logger(subsystem: "social.aloha.app", category: "timeline")

    public init(key: TimelineKey, session: AccountSession) {
        self.key = key
        self.session = session
        verdicts = FilterVerdicts(context: FilterVerdicts.context(for: key.source))
        statusUpdates = Self.observeStatusUpdates { [weak self] update in
            guard let self, update.accountID == self.session.id else { return }
            let now = Date()
            Self.pruneConfirmations(&self.confirmations, now: now)
            Self.pruneConfirmations(&self.inFlight, now: now)
            self.confirmations[update.status.id] = now
            if update.isProvisional {
                self.inFlight[update.status.id] = now
            } else {
                self.inFlight[update.status.id] = nil
            }
            self.rows = Self.replacing(update.status, in: self.rows)
            self.pendingRows = Self.replacing(update.status, in: self.pendingRows)
        }
        // A post deleted, or its author blocked or muted, leaves the rows
        // now rather than at the next refresh — and leaves the rows held
        // behind the new-posts pill, which would otherwise bring it back.
        statusRemovals = StatusRemovals.observe { [weak self] removal in
            guard let self, removal.accountID == self.session.id else { return }
            let kept = Self.removing(removal, from: self.rows)
            if kept.count != self.rows.count { self.commit(kept) }
            guard !self.pendingRows.isEmpty else { return }
            self.pendingRows = Self.removing(removal, from: self.pendingRows)
            let known = Set(self.rows.map(\.id))
            self.pendingNewCount =
                self.pendingRows.compactMap(\.status).filter { !known.contains($0.id) }.count
        }

        // Load the "caught up" marker for the home timeline.
        if tracksReadingPosition {
            Task { await loadCaughtUpMarker() }
        }
    }

    /// Only your own home feed has a marker; every other list opens at the
    /// top and keeps no reading position.
    private var tracksReadingPosition: Bool { key.mode == .home && key.source == .home }

    /// Loads the home marker: the local one first, so the divider is there
    /// at once, then the server's, which is how another device's reading
    /// reaches this one. The marker was written to the server but only ever
    /// read back locally, so cross-device sync went one way (docs/08 §7).
    private func loadCaughtUpMarker() async {
        var local: String?
        do {
            local = try await session.supportStore.marker(
                accountID: session.id, timeline: "home")
        } catch {
            logger.debug(
                "could not load home marker: \(String(describing: error), privacy: .public)")
        }
        if let local, !local.isEmpty { adoptLoadedMarker(local) }

        let server = try? await session.client.decode(
            MarkerSet.self, from: Endpoint.markers.read
        ).home?.lastReadID
        guard let newest = Self.newestMarker(local: savedMarkerID, server: server),
            newest != savedMarkerID
        else { return }
        _ = try? await session.supportStore.advanceMarker(
            accountID: session.id, timeline: "home", to: newest)
        adoptLoadedMarker(newest)
    }

    /// The marker that is further along. Neither copy may move the other
    /// backwards — the same rule the store and the server keep.
    nonisolated static func newestMarker(local: String?, server: String?) -> String? {
        let local = local.flatMap { $0.isEmpty ? nil : $0 }
        let server = server.flatMap { $0.isEmpty ? nil : $0 }
        switch (local, server) {
        case (nil, nil): return nil
        case (let only?, nil), (nil, let only?): return only
        case (let local?, let server?):
            return SupportStore.isNewer(server, than: local) ? server : local
        }
    }

    /// A marker read back from the store or the server. It becomes where this
    /// visit opens and where its divider sits — unless the reader has already
    /// scrolled on, in which case it only moves the saved marker forward.
    private func adoptLoadedMarker(_ id: String) {
        if let saved = savedMarkerID, !SupportStore.isNewer(id, than: saved) { return }
        savedMarkerID = id
        guard !markerMovedThisVisit else { return }
        visitMarkerID = id
        commit(rows)
    }

    /// The app came back from the background: what the reader saw last time
    /// is now where they left off, and another device may have read further.
    public func beginNewVisit() async {
        guard tracksReadingPosition else { return }
        markerSaveTask?.cancel()
        await saveReadingMarker()
        markerMovedThisVisit = false
        if let savedMarkerID, savedMarkerID != visitMarkerID {
            visitMarkerID = savedMarkerID
            commit(rows)
        }
        await loadCaughtUpMarker()
    }

    // MARK: - Reading position

    /// A post row came on screen, or went. The marker is saved a moment after
    /// the scrolling stops, so a fling past fifty posts writes once, and at
    /// most every ten seconds; leaving the screen or the app saves at once
    /// (docs/08 §7).
    public func noteRow(_ statusID: String, isVisible: Bool) {
        if isVisible {
            visibleStatusIDs.insert(statusID)
            // Only as rows arrive, never as they leave: when the shell is
            // rebuilt every row leaves at once, in no particular order, and
            // the anchor has to be the one the reader was looking at.
            if let top = topmostVisibleStatusID { readingAnchorID = top }
        } else {
            visibleStatusIDs.remove(statusID)
        }
        guard tracksReadingPosition else { return }
        let delay = max(2, 10 - Date().timeIntervalSince(lastMarkerSave))
        markerSaveTask?.cancel()
        markerSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.saveReadingMarker()
        }
    }

    /// The newest post on screen. In a newest-first list that is the topmost
    /// one, and it is what Mastodon's home marker means: the last post read.
    var topmostVisibleStatusID: String? {
        guard !visibleStatusIDs.isEmpty else { return nil }
        return index.statusIDs.first(where: visibleStatusIDs.contains)
    }

    /// Saves the topmost visible post as the home marker, locally and on the
    /// server — only ever forwards.
    ///
    /// This used to save the row *below* the divider, once per session. In a
    /// newest-first list that row is older than the marker, so the store
    /// refused it while the copy in memory moved back, and the next launch
    /// restored to a post the reader had long scrolled past.
    ///
    /// Async because the local marker lives in an actor — the store — and a
    /// marker that is only saved off the main actor is the one thing this
    /// must not do.
    public func saveReadingMarker() async {
        guard tracksReadingPosition, let top = topmostVisibleStatusID,
            Self.movesMarkerForward(to: top, from: savedMarkerID)
        else { return }
        savedMarkerID = top
        markerMovedThisVisit = true
        lastMarkerSave = Date()
        do {
            _ = try await BackgroundWork.finishingInBackground("marker") {
                try await session.supportStore.advanceMarker(
                    accountID: session.id, timeline: "home", to: top)
            }
        } catch {
            logger.debug(
                "could not advance local home marker: \(String(describing: error), privacy: .public)"
            )
        }
        // The server keeps the marker other devices read; a failure here is
        // retried by the next save, which carries the newer post anyway.
        do {
            _ = try await session.client.send(Endpoint.markers.write(home: top, notifications: nil))
        } catch {
            logger.debug(
                "could not sync home marker: \(String(describing: error), privacy: .public)")
        }
    }

    nonisolated static func movesMarkerForward(to candidate: String, from saved: String?) -> Bool {
        guard let saved, !saved.isEmpty else { return true }
        return SupportStore.isNewer(candidate, than: saved)
    }

    /// The rows with the "caught up" divider above the visit's marker, and
    /// nowhere else. None when the marker is the newest post — there is
    /// nothing new above it to divide from — or not loaded.
    nonisolated static func placingDivider(
        in rows: [TimelineRow], above markerID: String?
    ) -> [TimelineRow] {
        var placed = rows.filter {
            if case .caughtUpDivider = $0 { return false }
            return true
        }
        guard let markerID,
            let index = placed.firstIndex(where: { $0.status?.id == markerID }),
            placed[..<index].contains(where: { $0.status != nil })
        else { return placed }
        placed.insert(.caughtUpDivider(above: markerID), at: index)
        return placed
    }

    /// The one way rows change wholesale: the divider placed, then a single
    /// assignment, so the index and the list are rebuilt once.
    private func commit(_ newRows: [TimelineRow]) {
        rows = Self.placingDivider(in: newRows, above: visitMarkerID)
    }

    /// Store updates arrive on whichever thread posted them; the model only
    /// hears them on the main actor. The subscription ends when the returned
    /// object goes.
    nonisolated static func observeStatusUpdates(
        _ receive: @escaping @MainActor @Sendable (TimelineStatusUpdate) -> Void
    ) -> NotificationSubscription {
        NotificationSubscription(name: TimelineStatusUpdate.notification) { notification in
            guard let update = notification.object as? TimelineStatusUpdate else { return }
            Task { @MainActor in receive(update) }
        }
    }

    nonisolated static func replacing(_ updated: Status, in rows: [TimelineRow]) -> [TimelineRow] {
        rows.map { row in
            guard var status = row.status else { return row }
            if status.id == updated.id { return .status(updated) }
            if status.reblog?.value.id == updated.id {
                status.reblog = Box(updated)
                return .status(status)
            }
            return row
        }
    }

    /// Every status in `updates`, keyed by id, replaced in one pass — as a
    /// post, or inside a boost of it.
    nonisolated static func replacing(
        _ updates: [String: Status], in rows: [TimelineRow]
    ) -> [TimelineRow] {
        guard !updates.isEmpty else { return rows }
        return rows.map { row in
            guard var status = row.status else { return row }
            if let updated = updates[status.id] { return .status(updated) }
            if let inner = status.reblog?.value.id, let updated = updates[inner] {
                status.reblog = Box(updated)
                return .status(status)
            }
            return row
        }
    }

    /// The rows less every post the removal names: by id, a boost of one of
    /// them, and for a block or mute everything the person wrote or boosted.
    /// Gaps and the caught-up divider stay where they are — they mark places
    /// in the list, not posts.
    nonisolated static func removing(
        _ removal: TimelineStatusRemoval, from rows: [TimelineRow]
    ) -> [TimelineRow] {
        rows.filter { row in
            guard let status = row.status else { return true }
            return !removal.removes(status)
        }
    }

    /// Interaction confirmations only have to outlive a page that was still
    /// in flight when the confirmation landed, so they are time-boxed and
    /// pruned on every store.
    nonisolated static func pruneConfirmations(_ stamps: inout [String: Date], now: Date) {
        stamps = stamps.filter { now.timeIntervalSince($0.value) < 60 }
    }

    private var storageKey: String { key.storageKey }

    /// `only_video` is not implemented consistently by all compatible
    /// servers. Never render an image or audio status as a Short.
    nonisolated static func shorts(in statuses: [Status]) -> [Status] {
        statuses.filter { $0.displayed.mediaAttachments.contains(where: { $0.isVideo }) }
    }

    // MARK: - Loading

    /// Paints from cache instantly; refreshes only if the cache is stale.
    public func appear() async {
        if rows.isEmpty { await loadFromCache() }
        await refreshIfStale(olderThan: 60)
        await catchUpAboveReader()
    }

    /// A refresh unless one landed within `interval` — on appearing, and on
    /// coming back to the foreground.
    public func refreshIfStale(olderThan interval: TimeInterval) async {
        let isStale = lastRefresh.map { Date().timeIntervalSince($0) > interval } ?? true
        if isStale { await refresh() }
    }

    public func loadFromCache() async {
        if let cacheLoad {
            await cacheLoad.value
            return
        }
        let task = Task { await readCache() }
        cacheLoad = task
        await task.value
        cacheLoad = nil
    }

    /// The cached rows painted first: a page, and more than any screen shows.
    nonisolated static let firstCachedRows = 40

    /// Two steps: the top of the cache, on screen after decoding and parsing
    /// forty posts rather than five hundred, and then the rest under it.
    ///
    /// Only where the list opens inside those rows. A reader who left off
    /// further down would see the top first and then be thrown to their post;
    /// for them the whole cache is read before anything is shown, as ever.
    private func readCache() async {
        do {
            let head = try await session.timelineStore.cachedHead(
                accountID: session.id, timelineKey: storageKey, limit: Self.firstCachedRows)
            await verdicts.load(from: session)
            let opensAt = await openingStatusID()
            let showsHead =
                head.isWhole || opensAt == nil || head.rows.contains { $0.status?.id == opensAt }
            if showsHead {
                await warm(head.rows)
                commit(Self.appending(applyFilters(to: head.rows), to: rows))
            }
            guard !head.isWhole else { return }

            let cached = try await session.timelineStore.cachedTimeline(
                accountID: session.id, timelineKey: storageKey)
            let rest = showsHead ? Self.rows(in: cached, below: head.rows) : cached
            await warm(rest)
            commit(Self.appending(applyFilters(to: rest), to: rows))
        } catch {
            logger.error("cache read failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func warm(_ rows: [TimelineRow]) async {
        let statuses = rows.compactMap(\.status)
        await verdicts.warm(statuses)
        await indexLinks(statuses)
    }

    /// The post the view will scroll to as the rows come in, if any: the
    /// marker, read here because the one `init` asked for may not be back.
    private func openingStatusID() async -> String? {
        guard tracksReadingPosition, session.settings.restoreTimelinePosition else { return nil }
        if let visitMarkerID { return visitMarkerID }
        let marker = try? await session.supportStore.marker(
            accountID: session.id, timeline: "home")
        return marker.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What follows the last of `head` in the cache. The cache may have moved
    /// on between the two reads, so it is found by id rather than counted.
    nonisolated static func rows(
        in cached: [TimelineRow], below head: [TimelineRow]
    ) -> [TimelineRow] {
        let shown = Set(head.map(\.id))
        guard let last = cached.lastIndex(where: { shown.contains($0.id) }) else { return cached }
        return Array(cached[(last + 1)...])
    }

    /// Cached rows go under what is already on screen and never replace it: a
    /// post written or liked while they were read is the newer copy.
    nonisolated static func appending(
        _ cached: [TimelineRow], to rows: [TimelineRow]
    ) -> [TimelineRow] {
        let known = Set(rows.map(\.id))
        return rows + cached.filter { !known.contains($0.id) }
    }

    /// Everything that merges a fetched page waits for the rows below the
    /// first ones: they would otherwise land under the page's own older posts.
    private func cacheIsRead() async {
        if let cacheLoad { await cacheLoad.value }
    }

    /// How a refresh merges what it fetched.
    ///
    /// Every refresh fetches the **head** of the timeline — `since_id`
    /// responses never carry existing posts whose counts, flags or text have
    /// changed, and statuses are cached per id and shared between timelines,
    /// so the head is how an edited post or another source's copy of a
    /// shared one is put right. Polls are the exception: between two full
    /// fetches they ask only for what is new (`refreshAnchor`).
    ///
    /// The merge is what differs. With rows to keep it is `.newer`, even on a
    /// model's first fetch: the head goes on top of the cache and a gap opens
    /// only where the two do not meet. The first fetch used to merge cold,
    /// which kept the forty posts it fetched and dropped up to five hundred
    /// cached ones — the post the reader was on among them.
    ///
    /// Cold is for a list with nothing to keep, for a gap that can only be
    /// filled by starting again (`fillGap`), and for the first fetch of a list
    /// that pages only by link: there the cursor to the next page comes from
    /// the server, and a merged cache would leave no cursor that reaches below
    /// it.
    ///
    /// `nonisolated` and static because it reads no state: what it decides
    /// from is handed to it, so a test can pin it without a session.
    nonisolated static func refreshDirection(
        hasRows: Bool, hasFetchedBefore: Bool, pagesOnlyByLink: Bool, replacesCache: Bool
    ) -> TimelineMerge.Direction {
        guard hasRows, !replacesCache else { return .cold }
        if pagesOnlyByLink && !hasFetchedBefore { return .cold }
        return .newer
    }

    /// How long polls may fetch only what is new before one fetches the
    /// whole head again, to bring edits, deletions and counts.
    nonisolated static let reconcileInterval: TimeInterval = 300

    /// Where a refresh asks the server to start.
    ///
    /// A poll, or a post announced over the socket, wants only what is
    /// newer than the newest post fetched (`since_id`): the head again, every
    /// thirty seconds, was forty posts downloaded and decoded to find none
    /// or two. A full page back means there may be more between it and the
    /// rows, and the merge opens a gap there, as it does for a head page
    /// that does not reach the rows.
    ///
    /// Everything else — a pull, coming back to the app, a first fetch — and
    /// a poll once `reconcileInterval` has passed since the last full fetch
    /// fetches the head, because only the head carries the posts already on
    /// screen with their edits and counts.
    nonisolated static func refreshAnchor(
        wantsOnlyNewPosts: Bool, direction: TimelineMerge.Direction, pagesOnlyByLink: Bool,
        newestKnownID: String?, lastFullRefresh: Date?, now: Date
    ) -> PageAnchor {
        guard wantsOnlyNewPosts, direction == .newer, !pagesOnlyByLink,
            let newestKnownID, let lastFullRefresh,
            now.timeIntervalSince(lastFullRefresh) < reconcileInterval
        else { return .cold }
        return .immediatelyAfter(newestKnownID)
    }

    /// One refresh in flight per timeline; a second coalesces onto the first.
    ///
    /// - Parameter revealingArrivals: a pull to refresh. The pull happens at
    ///   the top, and the reader asked for what is new, so new posts go
    ///   straight into the list rather than behind the pill.
    public func refresh(revealingArrivals: Bool = false) async {
        await refresh(revealingArrivals: revealingArrivals, onlyNewPosts: false)
    }

    /// What a poll or a streamed post asks for: the posts newer than the
    /// newest one fetched, and the whole head only now and then
    /// (`refreshAnchor`).
    public func refreshNewPosts() async {
        await refresh(revealingArrivals: false, onlyNewPosts: true)
    }

    private func refresh(revealingArrivals: Bool, onlyNewPosts: Bool) async {
        await cacheIsRead()
        while let running = refreshTask {
            // A refresh fetching only new posts does not answer one that
            // wants the head; that one runs after it.
            let answers = !refreshTaskIsIncremental || onlyNewPosts
            await running.value
            if refreshTask == running { refreshTask = nil }
            if answers {
                if revealingArrivals { revealPendingRows() }
                return
            }
        }
        let task = Task {
            await performRefresh(revealingArrivals: revealingArrivals, onlyNewPosts: onlyNewPosts)
        }
        refreshTask = task
        refreshTaskIsIncremental = onlyNewPosts
        await task.value
        if refreshTask == task { refreshTask = nil }
    }

    private func performRefresh(revealingArrivals: Bool, onlyNewPosts: Bool) async {
        isRefreshing = true
        defer {
            isRefreshing = false
            hasCompletedFirstLoad = true
        }

        let direction = Self.refreshDirection(
            hasRows: rows.contains { $0.status != nil },
            hasFetchedBefore: lastRefresh != nil,
            pagesOnlyByLink: key.source.pagesOnlyByLink,
            replacesCache: replacesCacheOnNextRefresh)
        replacesCacheOnNextRefresh = false
        if direction == .cold { hasMoreOlderPosts = true }
        let anchor = Self.refreshAnchor(
            wantsOnlyNewPosts: onlyNewPosts, direction: direction,
            pagesOnlyByLink: key.source.pagesOnlyByLink,
            newestKnownID: newestFetchedID ?? mergeBase.lazy.compactMap(\.status).first?.id,
            lastFullRefresh: lastFullRefresh, now: Date())

        do {
            // Another window on the same timeline may be fetching the same
            // page; then this one waits for it rather than asking again, and
            // that one has written it to the store.
            let shared = try await session.timelineRefreshes.run(
                timelineKey: storageKey, anchor: anchor, replacesCache: direction == .cold
            ) { [self] in
                // When the page was asked for: an interaction confirmed after
                // this instant may not be in it, however late it arrives.
                let requestedAt = Date()
                let harvest = try await fetch(anchor: anchor)
                if !harvest.statuses.isEmpty || direction == .cold {
                    // A like the reader can see must survive a page that was
                    // already on the wire: confirmed after the page was asked
                    // for, or still on its way to the server. Their copies
                    // stay, in the store and here.
                    let protected = protectedStatusIDs(
                        in: harvest.statuses.map(\.displayed.id), since: requestedAt)
                    await persist(harvest, direction: direction, preserving: protected)
                }
                return TimelineRefreshCoordinator.Result(
                    harvest: harvest, requestedAt: requestedAt)
            }.result
            let harvest = shared.harvest
            let requestedAt = shared.requestedAt
            errorMessage = nil
            isOffline = false
            lastRefresh = Date()
            if harvest.wasHeadFetch {
                lastFullRefresh = lastRefresh
            } else if harvest.pageWasFull && harvest.statuses.isEmpty {
                // A media mode filtered here: a whole page of new posts and
                // none of them for it leaves no row to hang a gap under. The
                // next poll fetches the head, over-fetching as it does.
                lastFullRefresh = nil
            }
            if let newest = harvest.newestID {
                newestFetchedID = newest
            } else if direction == .cold {
                newestFetchedID = nil
            }

            guard !harvest.statuses.isEmpty || direction == .cold else { return }

            let protected = protectedStatusIDs(
                in: harvest.statuses.map(\.displayed.id), since: requestedAt)
            await verdicts.warm(harvest.statuses)
            await indexLinks(harvest.statuses)
            // Merged after the awaits, into the rows as they are now: an
            // older page or a filled gap may have landed meanwhile, and a
            // merge into the rows from before would drop it again.
            let merged = Self.merging(
                harvest.statuses, into: direction == .cold ? [] : mergeBase,
                direction: direction, pageWasFull: harvest.pageWasFull)
            // Asked again after the awaits: an interaction may have landed
            // while the merge was being written.
            let local = localCopies(
                of: protectedStatusIDs(
                    in: harvest.statuses.map(\.displayed.id), since: requestedAt))
            let incoming = Self.replacing(local, in: applyFilters(to: merged))

            if direction == .cold || !rows.contains(where: { $0.status != nil }) {
                pendingRows = []
                pendingNewCount = 0
                commit(incoming)
                nextCursor = harvest.nextCursor
                hasMoreOlderPosts = harvest.pageWasFull || harvest.nextCursor != nil
                // A media mode filtered here can find nothing in the newest
                // pages of a server that has plenty further down; an empty
                // list with no row to scroll to would never ask again.
                if !incoming.contains(where: { $0.status != nil }), hasMoreOlderPosts {
                    Task { await loadOlder() }
                }
            } else {
                let knownIDs = Set(rows.map(\.id))
                let arrivals = incoming.filter { $0.status != nil && !knownIDs.contains($0.id) }
                let showsDirectly =
                    arrivals.isEmpty || revealingArrivals || readerIsAtTop
                    || !session.settings.showNewPostsPill
                if showsDirectly {
                    pendingRows = []
                    pendingNewCount = 0
                    commit(incoming)
                } else {
                    // Hold new rows behind a pill rather than moving what the
                    // person is reading — but not the updated counts and flags
                    // of the rows already on screen alongside them.
                    var fresh: [String: Status] = [:]
                    for status in harvest.statuses.map(\.displayed)
                    where !protected.contains(status.id) {
                        fresh[status.id] = status
                    }
                    commit(Self.replacing(local, in: Self.replacing(fresh, in: rows)))
                    pendingRows = incoming
                    pendingNewCount = arrivals.count
                }
            }

            // Promoting optional capabilities can finish just behind the
            // rows without holding the first screen hostage. The page's rich
            // text cannot: it was parsed above, before the rows were handed
            // over, so no row changes height after its first layout.
            await session.latchCapabilities(observing: harvest.statuses)
        } catch {
            await handle(error)
        }
    }

    /// Statuses among `ids` whose copy on screen is newer than a page asked
    /// for at `requestedAt`.
    private func protectedStatusIDs(in ids: [String], since requestedAt: Date) -> Set<String> {
        let now = Date()
        Self.pruneConfirmations(&confirmations, now: now)
        Self.pruneConfirmations(&inFlight, now: now)
        return Set(
            ids.filter { id in
                inFlight[id] != nil || (confirmations[id].map { $0 > requestedAt } ?? false)
            })
    }

    /// The copies on screen, or held behind the pill, of the given statuses.
    private func localCopies(of ids: Set<String>) -> [String: Status] {
        guard !ids.isEmpty else { return [:] }
        var copies: [String: Status] = [:]
        for row in pendingRows + rows {
            guard let shown = row.status?.displayed, ids.contains(shown.id) else { continue }
            copies[shown.id] = shown
        }
        return copies
    }

    /// A post this account just made. Shown at once on the feeds where it
    /// belongs: Home, the account's own media modes, and any pending rows come
    /// along so nothing is lost.
    public func insertOwn(_ status: Status) async {
        guard key.source == .home else { return }
        guard rows.contains(where: { $0.id == status.id }) == false else { return }
        switch key.mode {
        case .home: break
        case .photos:
            guard status.mediaAttachments.contains(where: { $0.type == .image }) else { return }
        case .video, .shorts:
            // The server-side only_video filter is best-effort on older
            // Social versions, so enforce the contract locally as well.
            guard status.mediaAttachments.contains(where: { $0.isVideo }) else { return }
        case .news, .audio: return
        }
        await BackgroundWork.finishingInBackground("timeline") {
            try? await session.timelineStore.write(
                page: [status], accountID: session.id, timelineKey: storageKey,
                direction: .newer, pageWasFull: false)
        }
        commit([.status(status)] + rows)
        if !pendingRows.isEmpty { pendingRows.insert(.status(status), at: 0) }
    }

    public func revealPendingRows() {
        guard !pendingRows.isEmpty else { return }
        commit(pendingRows)
        pendingRows = []
        pendingNewCount = 0
    }

    /// Rows from a merge that also holds the posts waiting behind the pill —
    /// paging older, filling a gap. The pill keeps them: shown here, they
    /// would land above the reader and push the list down under them.
    private func commitMerged(_ incoming: [TimelineRow]) {
        guard pendingNewCount > 0 else {
            commit(incoming)
            pendingRows = []
            return
        }
        // Everything not on screen that lands above the newest row that is
        // waits behind the pill with the rest — a gap among the new posts
        // filled from below lands there too. What lands below it, an older
        // page, is shown: it moves nothing the reader is looking at.
        let shown = Set(rows.map(\.id))
        let firstShown =
            incoming.firstIndex { $0.status != nil && shown.contains($0.id) } ?? incoming.endIndex
        let held = incoming[..<firstShown].filter { !shown.contains($0.id) }
        let heldIDs = Set(held.map(\.id))
        commit(incoming.filter { !heldIDs.contains($0.id) })
        pendingRows = incoming
        pendingNewCount = held.filter { $0.status != nil }.count
    }

    /// What a merge adds to: the rows with the new posts held behind the
    /// pill, where there are any — they are as much a part of the timeline
    /// as the rows on screen, just not shown yet.
    private var mergeBase: [TimelineRow] { pendingRows.isEmpty ? rows : pendingRows }

    /// Writes a page into the cache, which keeps the newest few hundred rows
    /// for the next launch. A cache that cannot be written is no reason to
    /// keep the page from the reader: the rows on screen are merged in
    /// memory either way.
    ///
    /// Held to its end: the page often lands just as the app is left.
    private func persist(
        _ harvest: Harvest, direction: TimelineMerge.Direction, preserving: Set<String> = []
    ) async {
        do {
            try await BackgroundWork.finishingInBackground("timeline") {
                try await session.timelineStore.write(
                    page: harvest.statuses, accountID: session.id, timelineKey: storageKey,
                    direction: direction, pageWasFull: harvest.pageWasFull,
                    preserving: preserving)
            }
        } catch {
            logger.error("cache write failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// A page merged into the rows held in memory, by the rules the cache
    /// merges its own copy with (`TimelineMerge`).
    ///
    /// The rows on screen used to be whatever the cache handed back, and the
    /// cache keeps two hundred rows — five hundred on Home. Paging older
    /// past that wrote the page, trimmed it straight off again and showed
    /// the trimmed rows: the list stopped growing while the next page was
    /// asked for forever. In memory, scrolling goes as far as the server
    /// does.
    ///
    /// The divider is left out: `commit` places it again.
    nonisolated static func merging(
        _ page: [Status], into rows: [TimelineRow], direction: TimelineMerge.Direction,
        pageWasFull: Bool
    ) -> [TimelineRow] {
        // A row listed twice is left out the second time, so a duplicate
        // that reached the rows some other way does not outlive the merge.
        var seen = Set<String>()
        let held = rows.filter {
            if case .caughtUpDivider = $0 { return false }
            return seen.insert($0.id).inserted
        }
        // Positions only order the rows here; spaced so a merge rarely has
        // to renumber.
        let slots = held.enumerated().map { offset, row in
            TimelineMerge.Slot(
                statusID: row.id, position: Int64(held.count - offset) * 1_024,
                isGapMarker: row.status == nil)
        }
        let plan = TimelineMerge.plan(
            existing: slots, page: page.map(\.id), direction: direction, pageWasFull: pageWasFull)

        // The page's copy is the newer one; a row it does not carry keeps
        // its own.
        var byID = Dictionary(
            held.compactMap { row in row.status.map { ($0.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        for status in page {
            byID[status.id] =
                byID[status.id].map {
                    status.preservingMissingFields(from: $0)
                } ?? status
        }
        return plan.slots.compactMap { slot in
            if slot.isGapMarker { return .gap(id: slot.statusID) }
            return byID[slot.statusID].map(TimelineRow.status)
        }
    }

    /// Whether there may be older posts to fetch.
    public private(set) var hasMoreOlderPosts = true

    /// Whether `loadOlder` has anywhere to go: a cursor from the server, or
    /// a post to page below. What the list's footer offers.
    public var canLoadOlder: Bool {
        guard hasMoreOlderPosts else { return false }
        if nextCursor != nil { return true }
        return !key.source.pagesOnlyByLink && rows.contains { $0.status != nil }
    }

    /// Whether loading has settled: the first fetch is back, none is still
    /// out, and none failed — an error or the offline strip says what is
    /// really the matter. Only then is an empty feed one with nothing in it.
    public var hasSettledLoading: Bool {
        hasCompletedFirstLoad && !isRefreshing && !isPagingOlder && errorMessage == nil
            && !isOffline
    }

    /// The only time "Nothing here yet" is true.
    public var showsEmptyState: Bool {
        hasSettledLoading && !rows.contains { $0.status != nil }
    }

    /// Whether the list is empty because it is still being loaded.
    public var isLoadingFirstPage: Bool {
        !rows.contains { $0.status != nil } && (!hasCompletedFirstLoad || isRefreshing)
    }

    /// Request the next page while a screenful of cached posts remains.
    public func prefetchOlder(near statusID: String) async {
        guard let position = index.position(ofStatus: statusID),
            Self.shouldPrefetchOlder(at: position, of: index.statusIDs.count)
        else { return }
        await loadOlder()
    }

    nonisolated static func shouldPrefetchOlder(at position: Int, of count: Int) -> Bool {
        count - position - 1 < 8
    }

    /// How many older pages in a row may come back empty — a media mode
    /// filtered here, on a stretch of the timeline with no photos in it —
    /// before paging waits to be asked again. Each of them is up to
    /// `OverFetch.maximumUpstreamPages` requests.
    static let maximumEmptyOlderPages = 4

    public func loadOlder() async {
        await cacheIsRead()
        guard hasMoreOlderPosts, !isPagingOlder else { return }
        isPagingOlder = true
        defer { isPagingOlder = false }

        // Until something is found or the server runs out: a page that the
        // filter emptied added no row, and with no new row on screen nothing
        // would ever ask for the page after it. The bound keeps a feed with
        // no photos at all from walking the whole timeline at once; the
        // footer's button carries on from where it stopped.
        var previous: PageAnchor?
        for _ in 0..<Self.maximumEmptyOlderPages {
            // A page whose every post the reader's own filters hid leaves the
            // oldest row where it was; asking from it again would fetch the
            // same page.
            guard let anchor = olderAnchor(), anchor != previous else { return }
            previous = anchor
            do {
                let harvest = try await fetch(anchor: anchor)
                isOffline = false
                errorMessage = nil
                nextCursor = harvest.nextCursor
                hasMoreOlderPosts = harvest.pageWasFull || harvest.nextCursor != nil
                guard !harvest.statuses.isEmpty else {
                    // Nothing left to name an older page by but the cursor.
                    hasMoreOlderPosts = harvest.nextCursor != nil
                    continue
                }
                await persist(harvest, direction: .older)
                await verdicts.warm(harvest.statuses)
                // Parsed before the rows are drawn, so they never change height.
                await indexLinks(harvest.statuses)
                // Merged only now, after the last await, into the rows as they
                // are: a refresh may have landed during any of the awaits
                // above, and a merge into the rows from before it would put
                // them back, its new posts gone until the next refresh.
                let merged = Self.merging(
                    harvest.statuses, into: mergeBase, direction: .older,
                    pageWasFull: harvest.pageWasFull)
                let before = rows.count(where: { $0.status != nil })
                commitMerged(applyFilters(to: merged))
                await session.latchCapabilities(observing: harvest.statuses)
                // Every post on it filtered out by the reader's own filters
                // is as empty as a page with none.
                if rows.count(where: { $0.status != nil }) > before { return }
            } catch {
                await handle(error)
                return
            }
        }
    }

    /// Where the next older page starts, or `nil` where there is none.
    private func olderAnchor() -> PageAnchor? {
        guard hasMoreOlderPosts else { return nil }
        if let nextCursor { return .url(nextCursor) }
        if key.source.pagesOnlyByLink {
            // Favourites and bookmarks page by the mark's id; without the
            // server's cursor there is no older page this side can name.
            hasMoreOlderPosts = false
            return nil
        }
        guard let oldest = mergeBase.compactMap(\.status).last?.id else { return nil }
        return .olderThan(oldest)
    }

    /// Fills a hole rather than closing it blindly.
    ///
    /// From whichever side the reader is on. Above it, reading down, the
    /// posts that follow what they read are the ones under the row above
    /// (`max_id`). Below it — where the timeline opens after an absence,
    /// at the post they last saw — they are the ones just newer than the
    /// row below (`min_id`); filled from the top, as every gap once was,
    /// the posts that arrived joined the wrong end and the reader's own
    /// post stayed cut off from them.
    public func fillGap(id gapID: String) async {
        guard let index = mergeBase.firstIndex(where: { $0.id == gapID }) else { return }
        _ = await fillGap(id: gapID, fromBelow: readerIsBelow(gapAt: index))
    }

    /// Fills the gap above the reader from below, a page at a time, up to
    /// `maximumPages` — what coming back to the app after a while does, so
    /// the posts just above where the reader is are there to scroll up into.
    public func catchUpAboveReader(maximumPages: Int = 3) async {
        guard tracksReadingPosition, !key.source.pagesOnlyByLink else { return }
        for _ in 0..<maximumPages {
            guard let gapID = gapAboveReader(),
                await fillGap(id: gapID, fromBelow: true)
            else { return }
        }
    }

    /// The post the reader is on: the topmost on screen, or before any is,
    /// the one the visit opens at.
    private var readerStatusID: String? {
        topmostVisibleStatusID ?? (tracksReadingPosition ? visitMarkerID : nil)
    }

    private func readerIsBelow(gapAt gapIndex: Int) -> Bool {
        guard let reader = readerStatusID,
            let readerIndex = mergeBase.firstIndex(where: { $0.id == reader })
        else { return false }
        return readerIndex > gapIndex
    }

    /// The nearest gap above the reader, if any.
    func gapAboveReader() -> String? {
        let base = mergeBase
        guard let reader = readerStatusID,
            let readerIndex = base.firstIndex(where: { $0.id == reader })
        else { return nil }
        return base[..<readerIndex].last {
            if case .gap = $0 { return true }
            return false
        }?.id
    }

    /// Returns whether the page added anything, so a caller filling in a
    /// loop knows when to stop.
    @discardableResult
    func fillGap(id gapID: String, fromBelow: Bool) async -> Bool {
        await cacheIsRead()
        let base = mergeBase
        guard let index = base.firstIndex(where: { $0.id == gapID }),
            fillingGapIDs.insert(gapID).inserted
        else { return false }
        defer { fillingGapIDs.remove(gapID) }
        if key.source.pagesOnlyByLink {
            // No status id can name the window under the gap (see
            // `pagesOnlyByLink`), so the list is loaded again from the top.
            replacesCacheOnNextRefresh = true
            await refresh()
            return false
        }
        let above = base[..<index].compactMap(\.status).last?.id
        let below = base[(index + 1)...].lazy.compactMap(\.status).first?.id

        let anchor: PageAnchor
        let direction: TimelineMerge.Direction
        if fromBelow, let below {
            anchor = .newerThan(below)
            direction = .fillingGapFromBelow(id: gapID)
        } else {
            anchor = above.map { .olderThan($0) } ?? .cold
            direction = .fillingGap(id: gapID)
        }
        // The reader's row, to put back where it was once rows land above it.
        let reader = fromBelow && pendingNewCount == 0 ? topmostVisibleStatusID : nil

        do {
            let harvest = try await fetch(anchor: anchor)
            await persist(harvest, direction: direction)
            await verdicts.warm(harvest.statuses)
            await indexLinks(harvest.statuses)
            // After the last await, as in `loadOlder`: merged into the rows
            // from before a refresh that landed meanwhile, this commit would
            // take that refresh's posts away again.
            let before = Set(mergeBase.map(\.id))
            let merged = Self.merging(
                harvest.statuses, into: mergeBase, direction: direction,
                pageWasFull: harvest.pageWasFull)
            commitMerged(applyFilters(to: merged))
            if let reader, rows.contains(where: { $0.id == reader }) {
                keepInPlace = KeepInPlace(statusID: reader, serial: (keepInPlace?.serial ?? 0) + 1)
            }
            return mergeBase.contains { !before.contains($0.id) }
        } catch {
            await handle(error)
            return false
        }
    }

    // MARK: - Fetching

    struct Harvest: Sendable {
        var statuses: [Status]
        var pageWasFull: Bool
        var nextCursor: URL?
        /// The newest post the server sent, before filtering here.
        var newestID: String?
        /// Whether this was the head of the timeline, fetched in full.
        var wasHeadFetch = false
    }

    /// Where the server cannot narrow, the client filters and over-fetches —
    /// bounded at five upstream pages per user-visible page, stopping early on
    /// a short page so no rows are skipped (docs/06 §2).
    ///
    /// Except on a poll for new posts (`since_id`): what is newer than the
    /// newest post is one page, and a full one opens a gap rather than
    /// chasing further pages every thirty seconds.
    private func fetch(anchor: PageAnchor) async throws -> Harvest {
        let serverFilters = TimelineFilters.forMode(key.mode, capabilities: session.capabilities)
        let limit = pageLimit
        let needsClientFiltering = key.mode != .home && serverFilters.isEmpty
        // A page from `min_id` runs upwards, while the server's `next` link
        // always points further down: following it would fetch the posts
        // under the gap all over again. A page from `since_id` is a poll,
        // which takes one page and leaves the rest to a gap.
        var isUpward = false
        switch anchor {
        case .newerThan, .immediatelyAfter: isUpward = true
        case .cold, .olderThan, .url: break
        }
        let budget =
            needsClientFiltering && !isUpward
            ? min(
                OverFetch.maximumUpstreamPages,
                OverFetch.multiplier(for: key.mode, serverFilters: serverFilters))
            : 1

        var collected: [Status] = []
        // Ids already collected. A server that pages by offset hands the
        // last post of one page back as the first of the next whenever a
        // new one arrives in between, and some list a post twice outright;
        // kept twice, the list has two rows with one identity.
        var collectedIDs = Set<String>()
        var cursor: URL? = { if case .url(let url) = anchor { return url } else { return nil } }()
        var lastPageWasFull = false
        var pagesFetched = 0
        var newestID: String?

        while pagesFetched < budget {
            let page: Paginated<LossyArray<Status>>
            if let cursor {
                page = try await session.client.page(
                    LossyArray<Status>.self, following: cursor, limit: limit)
            } else {
                let endpoint = Endpoint.timelines.timeline(
                    key.source, filters: serverFilters, limit: limit, anchor: anchor)
                page = try await session.client.page(
                    LossyArray<Status>.self, from: endpoint, limit: limit)
            }

            pagesFetched += 1
            if pagesFetched == 1 { newestID = page.value.elements.first?.id }
            lastPageWasFull = page.rawCount >= limit
            cursor = page.link.next
            collected.append(
                contentsOf: page.value.elements.filter { collectedIDs.insert($0.id).inserted })

            // A short page is the last one; there is nothing more to over-fetch.
            if !lastPageWasFull || cursor == nil { break }
            if needsClientFiltering && matching(collected).count >= limit { break }
        }

        let kept = needsClientFiltering ? matching(collected) : collected
        return Harvest(
            statuses: kept, pageWasFull: lastPageWasFull, nextCursor: cursor, newestID: newestID,
            wasHeadFetch: anchor == .cold)
    }

    /// Forty on your own home feed — the most Mastodon serves of it, and
    /// what docs/08 §3 asks for — so coming back after an hour reaches
    /// further before a gap opens. The default everywhere else.
    var pageLimit: Int {
        tracksReadingPosition ? Endpoint.homeTimelineLimit : Endpoint.defaultLimit
    }

    private func matching(_ statuses: [Status]) -> [Status] {
        guard key.mode != .home else { return statuses }
        return statuses.filter { ContentClassifier.classify($0).belongs(in: key.mode) }
    }

    /// Parses a page's content before its rows are handed to the list.
    ///
    /// Off the main actor (`RichTextCache.warm`), and awaited before the
    /// commit, so every row of the page draws its final text on its first
    /// layout. It used to run just behind the commit, and each row drew a
    /// plain-text stand-in first and grew when its parse landed — a list
    /// being scrolled upwards jumped by the difference (docs/05 §3).
    ///
    /// The same pass records each post's web links for the links rotor, so
    /// that index costs no second parse.
    private func indexLinks(_ statuses: [Status]) async {
        let found = await RichTextCache.shared.warm(statuses)
        guard !found.isEmpty else { return }
        webLinks.merge(found) { _, new in new }
    }

    // MARK: - Prefetching

    /// Rows ahead, and cancel what is now behind. Bounded rather than
    /// greedy: the point is that the next screenful is ready, not that the
    /// whole timeline is downloaded (docs/05 §3). How far ahead is the
    /// playback policy's: ten on Wi-Fi, fewer on a data plan, under Low
    /// Power, and fewest under Low Data Mode.
    private var lastPrefetchIndex = 0

    public func prefetchMedia(around rowID: String) {
        guard let position = index.position(ofRow: rowID) else { return }

        let isScrollingDown = position >= lastPrefetchIndex
        lastPrefetchIndex = position
        let window = Self.prefetchWindow(
            at: position, of: rows.count,
            distance: MediaNetworkPath.shared.policy().timelinePrefetchDistance())
        let ahead = rows[window.ahead]
        let behind = rows[window.behind]

        let geometry = prefetchGeometry
        let wanted = Self.groupedBySize(ahead.flatMap { Self.prefetchRequests($0, geometry) })
        let unwanted =
            isScrollingDown && !behind.isEmpty
            ? Self.groupedBySize(behind.flatMap { Self.prefetchRequests($0, geometry) }) : []

        Task {
            for (size, urls) in wanted {
                await ImageLoader.shared.prefetch(
                    urls, targetSize: size, scale: geometry.scale, accountID: session.id)
            }
            // Only cancel on a direction change; cancelling on every row would
            // undo the work the previous row just started.
            for (size, urls) in unwanted {
                await ImageLoader.shared.cancelPrefetch(
                    urls, targetSize: size, scale: geometry.scale, accountID: session.id)
            }
        }
    }

    /// The rows worth fetching ahead of a position, and those far enough
    /// behind it to stop fetching for. Both are bounded by `distance`: every
    /// row that comes on screen asks, so all the rows ever passed need not be
    /// gone through again for each of them.
    nonisolated static func prefetchWindow(
        at position: Int, of count: Int, distance: Int
    ) -> (ahead: Range<Int>, behind: Range<Int>) {
        let behindEnd = max(0, position - distance)
        return (
            position..<min(position + distance, count),
            max(0, behindEnd - distance)..<behindEnd
        )
    }

    /// The images a row will ask for, at the sizes it will ask for them.
    ///
    /// A prefetch at one fixed 400×400 landed in a different cache entry from
    /// every request a row actually made, so it downloaded the bytes and then
    /// decoded twice. These follow `MediaGrid`'s layout: one item keeps its
    /// aspect ratio up to the row's height cap, two share a 16:9 strip, and
    /// more make squares; avatars are requested at the row's own size.
    nonisolated static func prefetchRequests(
        _ row: TimelineRow, _ geometry: PrefetchGeometry
    ) -> [(url: URL, size: CGSize)] {
        guard let status = row.status else { return [] }
        let target = status.displayed
        let width = max(geometry.contentWidth, 1)
        var requests: [(url: URL, size: CGSize)] = []

        let media = target.mediaAttachments.compactMap(\.displayImageURL)
        let mediaSize: CGSize
        switch target.mediaAttachments.count {
        case 0:
            mediaSize = .zero
        case 1:
            let aspect = max(
                target.mediaAttachments[0].displayAspectRatio, MediaGrid.minimumRowAspect)
            let height = min(width / aspect, geometry.maximumMediaHeight)
            mediaSize = CGSize(width: min(width, height * aspect), height: height)
        case 2:
            mediaSize = CGSize(width: width / 2, height: width * 9 / 16)
        default:
            mediaSize = CGSize(width: width / 2, height: width / 2)
        }
        requests += media.prefix(4).map { ($0, mediaSize) }

        if let avatar = target.account.preferredAvatarURL {
            // A boost's row draws its avatar smaller (`StatusRow.Emphasis`).
            let side = geometry.avatarSize * (status.booster != nil ? 0.82 : 1)
            requests.append((avatar, CGSize(width: side, height: side)))
        }
        if media.isEmpty, let card = target.card?.image {
            requests.append((card, CGSize(width: width, height: width / 1.91)))
        }
        return requests
    }

    /// One prefetch call per size, in first-seen order.
    nonisolated static func groupedBySize(
        _ requests: [(url: URL, size: CGSize)]
    ) -> [(size: CGSize, urls: [URL])] {
        var groups: [(size: CGSize, urls: [URL])] = []
        for request in requests {
            if let index = groups.firstIndex(where: { $0.size == request.size }) {
                groups[index].urls.append(request.url)
            } else {
                groups.append((request.size, [request.url]))
            }
        }
        return groups
    }

    // MARK: - Filters

    /// Applied when rows are set, and the verdicts cached; the cache is
    /// dropped when the next filter expiry passes, so a filter that expires
    /// stops hiding without a refetch (docs/04 §6).
    private func applyFilters(to rows: [TimelineRow]) -> [TimelineRow] {
        let settings = session.settings
        return rows.filter { row in
            guard let status = row.status else { return true }
            if !settings.showBoosts && status.isBoost { return false }
            if !settings.showReplies && status.displayed.inReplyToID != nil { return false }
            return decision(for: status) != .hide
        }
    }

    private func decision(for status: Status) -> FilterEvaluator.Decision {
        verdicts.decision(for: status)
    }

    public func filterWarning(for status: Status) -> String? {
        verdicts.warning(for: status)
    }

    // MARK: - Errors

    private func handle(_ error: any Error) async {
        guard !LoadFailure.isCancellation(error) else { return }
        await session.handle(error)

        if case APIError.transport = error {
            isOffline = true
            // Cached content stays; the strip is inline, never a blocking overlay.
            errorMessage = nil
            return
        }
        isOffline = false
        errorMessage =
            (error as? APIError)?.errorDescription
            ?? String(
                localized: "Something went wrong.", bundle: .module,
                comment: "Generic timeline error")
    }
}

/// One status's content, as far as filtering is concerned: a post that is
/// edited gets a new verdict.
struct FilterCacheKey: Hashable {
    let statusID: String
    let content: Int
    let spoiler: Int

    init(_ status: Status) {
        let target = status.displayed
        statusID = status.id
        content = target.content.hashValue
        spoiler = target.spoilerText.hashValue
    }
}

/// The layout the timeline's rows are drawn in, as the view measured it.
public struct PrefetchGeometry: Sendable, Equatable {
    /// The full width available to a timeline row's body, after its side insets.
    public var contentWidth: Double
    public var avatarSize: Double
    public var scale: Double
    public var maximumMediaHeight: Double

    public init(
        contentWidth: Double = 300, avatarSize: Double = 46, scale: Double = 2,
        maximumMediaHeight: Double? = nil
    ) {
        self.contentWidth = contentWidth
        self.avatarSize = avatarSize
        self.scale = scale
        self.maximumMediaHeight = maximumMediaHeight ?? MediaGrid.maximumRowHeight
    }
}

/// `rows` as the view reads it, derived once per change.
struct TimelineIndex {
    let statusIDs: [String]
    let statuses: [Status]
    private let statusPositions: [String: Int]
    private let rowPositions: [String: Int]
    let linkEntries: [LinkRotorEntry]

    init(rows: [TimelineRow], webLinks: [String: [URL]]) {
        let statuses = rows.compactMap(\.status)
        self.statuses = statuses
        statusIDs = statuses.map(\.id)
        statusPositions = Self.positions(of: statusIDs)
        rowPositions = Self.positions(of: rows.map(\.id))
        linkEntries = statuses.flatMap { status in
            (webLinks[status.id] ?? []).enumerated().map { index, url in
                LinkRotorEntry(
                    id: "\(status.id)-\(index)", statusID: status.id,
                    label: LinkRotorEntry.label(for: url))
            }
        }
    }

    private static func positions(of ids: [String]) -> [String: Int] {
        Dictionary(
            ids.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first })
    }

    func status(id: String) -> Status? { statusPositions[id].map { statuses[$0] } }

    /// Where a post is among the posts, gaps and the divider left out.
    func position(ofStatus id: String) -> Int? { statusPositions[id] }

    /// Where a row is among all rows.
    func position(ofRow id: String) -> Int? { rowPositions[id] }
}
