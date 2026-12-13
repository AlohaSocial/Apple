// SPDX-License-Identifier: MIT
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

@Suite("Timeline paging and gaps")
@MainActor
struct TimelinePagingTests {
    // MARK: - Past the cache's cap

    /// The rows on screen were whatever the cache handed back, and the
    /// cache keeps five hundred on Home: the list stopped there while the
    /// next page was asked for forever.
    @Test("Scrolling goes on past the rows the cache keeps")
    func pagingPastTheCap() async throws {
        let total = CachePolicy.homeTimelineLimit + 200
        let (model, _, session) = try await makeModel(statusCount: total)
        await model.appear()

        var pages = 0
        while model.canLoadOlder, pages < 40 {
            await model.loadOlder()
            pages += 1
        }

        let ids = model.rows.compactMap(\.status).map(\.id)
        #expect(ids.count == total)
        #expect(ids == (0..<total).map { String(1000 - $0) })
        #expect(!model.canLoadOlder)
        // What is kept for next launch is still capped.
        let cached = try await session.timelineStore.cachedTimeline(
            accountID: session.id, timelineKey: model.key.storageKey)
        #expect(cached.count == CachePolicy.homeTimelineLimit)
    }

    // MARK: - Where was I

    /// Away for a hundred and fifty posts: the refresh brings the newest
    /// forty and a gap. Filled from the top, as gaps were, the posts loaded
    /// joined the forty and never the post the reader was on. Filled from
    /// below, three pages connect them.
    @Test("Coming back fills the gap above the reader from below, until it closes")
    func catchUpFromBelow() async throws {
        let (model, server, _) = try await makeModel(statusCount: 100)
        await model.appear()
        #expect(model.rows.compactMap(\.status).count == Endpoint.homeTimelineLimit)
        // Reading, below the top, at the post they last saw.
        model.readerIsAtTop = false
        model.noteRow("1000", isVisible: true)

        await server.publishPosts(150)
        await model.refresh()
        #expect(model.pendingNewCount == Endpoint.homeTimelineLimit)

        await model.catchUpAboveReader()

        // Nothing moved under the reader; what arrived waits behind the pill.
        #expect(model.rows.compactMap(\.status).first?.id == "1000")
        #expect(model.pendingNewCount == 150)
        model.revealPendingRows()
        let ids = model.rows.compactMap(\.status).map(\.id)
        #expect(ids == newestFirst(961...1150))
        #expect(!model.rows.contains { if case .gap = $0 { true } else { false } })
    }

    @Test("A gap the reader is below fills from below and keeps their post in place")
    func tappedGapBelowReader() async throws {
        let (model, server, _) = try await makeModel(statusCount: 100)
        await model.appear()
        // At the top, so the new posts go straight in, gap and all.
        model.readerIsAtTop = true
        await server.publishPosts(100)
        await model.refresh()
        let gapID = try #require(gapIDs(model).first)

        // Scrolled down past the gap to where they had been.
        model.readerIsAtTop = false
        model.noteRow("1000", isVisible: true)
        await model.fillGap(id: gapID)

        let ids = rowIDs(model)
        let gapIndex = try #require(ids.firstIndex(of: gapID))
        // The forty just newer than the reader's post, directly on top of
        // it, with the gap still above them.
        let belowGap: [String] = Array(ids[(gapIndex + 1)...].prefix(41))
        #expect(belowGap == newestFirst(1000...1040))
        #expect(model.keepInPlace?.statusID == "1000")
    }

    @Test("A gap the reader is above fills from above, as it always did")
    func tappedGapAboveReader() async throws {
        let (model, server, _) = try await makeModel(statusCount: 100)
        await model.appear()
        model.readerIsAtTop = true
        await server.publishPosts(100)
        await model.refresh()
        let gapID = try #require(gapIDs(model).first)

        model.noteRow("1100", isVisible: true)
        await model.fillGap(id: gapID)

        let ids = rowIDs(model)
        #expect(Array(ids.prefix(80)) == newestFirst(1021...1100))
        #expect(model.keepInPlace == nil)
    }

    @Test("Home refreshes ask for forty posts")
    func homeRefreshAsksForForty() async throws {
        let (model, _, _) = try await makeModel(statusCount: 100)
        #expect(model.pageLimit == 40)
        await model.appear()
        #expect(model.rows.compactMap(\.status).count == 40)
    }

    // MARK: - Duplicates

    /// Offset paging hands the last post of one page back as the first of
    /// the next once a post arrives in between, and a server can list a post
    /// twice in one page. Each became a second row with the same id.
    @Test("A post the server lists twice is shown once")
    func serverDuplicatesAreShownOnce() async throws {
        let (model, _, _) = try await makeModel(statusCount: 120) { RepeatingTransport(inner: $0) }
        await model.appear()
        var pages = 0
        while model.canLoadOlder, pages < 10 {
            await model.loadOlder()
            pages += 1
        }

        let ids = rowIDs(model)
        #expect(Set(ids).count == ids.count)
        #expect(ids == newestFirst(881...1000))
    }

    /// A media feed filtered here collects several upstream pages into one,
    /// and the overlap between them reached the list as a second row.
    @Test("Pages collected into one by over-fetching hold each post once")
    func overFetchedPagesHoldEachPostOnce() async throws {
        let (model, _, _) = try await makeModel(
            statusCount: 120, key: TimelineKey(mode: .photos, source: .home)
        ) { RepeatingTransport(inner: $0) }
        await model.appear()
        #expect(await eventually { !model.isPagingOlder && !model.isRefreshing })
        var pages = 0
        while model.canLoadOlder, pages < 10 {
            await model.loadOlder()
            pages += 1
        }

        let ids = rowIDs(model)
        #expect(!ids.isEmpty)
        #expect(Set(ids).count == ids.count)
    }

    // MARK: - Overlapping loads

    /// An older page and a refresh both under way: whichever lands second
    /// used to commit a merge into the rows from before the first, and the
    /// first one's posts vanished until the next refresh.
    @Test("A refresh landing while an older page loads keeps both")
    func refreshDuringLoadOlderKeepsBoth() async throws {
        for _ in 0..<5 {
            var made: GatedTransport?
            let (model, server, _) = try await makeModel(statusCount: 100) {
                let transport = GatedTransport(inner: $0)
                made = transport
                return transport
            }
            let gate = try #require(made)
            await model.appear()
            model.readerIsAtTop = true
            await server.publishPosts(5)

            // Both requests held at the server, then answered together, so
            // the two merges overlap.
            await gate.close()
            let older = Task { await model.loadOlder() }
            let refresh = Task { await model.refresh() }
            var held = 0
            for _ in 0..<500 where held < 2 {
                held = await gate.heldCount
                if held < 2 { try await Task.sleep(for: .milliseconds(10)) }
            }
            #expect(held == 2)
            await gate.open()
            await older.value
            await refresh.value

            #expect(rowIDs(model) == newestFirst(921...1005))
        }
    }

    // MARK: - Media feeds

    /// Photos filtered here, on a server that cannot: the newest two
    /// hundred posts have no picture in them. The first fetch finds
    /// nothing, and with no tile on screen nothing ever asked again.
    @Test("A media feed keeps fetching through pages the filter emptied")
    func mediaFeedDoesNotStall() async throws {
        let (model, server, _) = try await makeModel(
            statusCount: 40, key: TimelineKey(mode: .photos, source: .home))
        await server.publishPosts(200)

        await model.appear()

        #expect(await eventually { !model.rows.isEmpty && !model.isPagingOlder })
        #expect(
            model.rows.compactMap(\.status).allSatisfy {
                !$0.displayed.mediaAttachments.isEmpty
            })
    }

    // MARK: - Empty state

    @Test("Nothing is called empty before the first load has come back")
    func emptyStateWaitsForTheFirstLoad() async throws {
        let (model, _, _) = try await makeModel(statusCount: 0)
        #expect(!model.showsEmptyState)
        #expect(model.isLoadingFirstPage)

        await model.appear()

        #expect(model.showsEmptyState)
        #expect(!model.isLoadingFirstPage)
    }

    // MARK: - Helpers

    /// Status IDs for a range, newest first, the way a timeline lists them.
    /// Spelled out with types so `#expect` does not leave the compiler to
    /// solve `reversed()` and `String.init` overloads inside the macro.
    private func newestFirst(_ range: ClosedRange<Int>) -> [String] {
        let descending: [Int] = range.reversed()
        return descending.map { (id: Int) -> String in String(id) }
    }

    private func rowIDs(_ model: TimelineModel) -> [String] {
        model.rows.filter {
            if case .caughtUpDivider = $0 { return false }
            return true
        }.map(\.id)
    }

    private func gapIDs(_ model: TimelineModel) -> [String] {
        model.rows.compactMap { row in
            if case .gap(let id) = row { return id }
            return nil
        }
    }

    private func eventually(
        within timeout: Duration = .seconds(10), _ condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func makeModel(
        statusCount: Int, key: TimelineKey = TimelineKey(mode: .home, source: .home),
        transport wrap: (MockAPIServer) -> any HTTPTransport = { $0 }
    ) async throws -> (TimelineModel, MockAPIServer, AccountSession) {
        let server = MockAPIServer(configuration: .mastodon43, statusCount: statusCount)
        let container = StoreContainer.make(inMemory: true)
        let accounts = AccountStore(modelContainer: container)
        let base = try #require(URL(string: "https://cloud.example.test/"))
        let snapshot = try await accounts.addAccount(
            instanceHost: "cloud.example.test", apiBase: base,
            account: Account(id: "1", username: "alice", acct: "alice"),
            capabilities: .minimal(apiBase: base))
        let session = AccountSession(
            snapshot: snapshot, token: "test-token", transport: wrap(server),
            timelines: TimelineStore(modelContainer: container),
            support: SupportStore(modelContainer: container), accounts: accounts)
        return (TimelineModel(key: key, session: session), server, session)
    }
}

/// The mock server, answering every timeline page as a server that pages by
/// offset does once posts arrive between two requests: the post the page is
/// asked to start under comes back as its first row. Each page also lists
/// its first post a second time at the end.
private actor RepeatingTransport: HTTPTransport {
    let inner: MockAPIServer
    /// Every post seen so far, as the server sent it, by id.
    private var seen: [String: Any] = [:]

    init(inner: MockAPIServer) { self.inner = inner }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await inner.send(request)
        guard let url = request.url, url.path().contains("/timelines/"),
            var page = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            let first = page.first
        else { return (data, response) }
        for post in page { if let id = post["id"] as? String { seen[id] = post } }
        let maxID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "max_id" }?.value
        if let maxID, let repeated = seen[maxID] as? [String: Any] {
            page.insert(repeated, at: 0)
        }
        page.append(first)
        return (try JSONSerialization.data(withJSONObject: page), response)
    }
}

/// The mock server, with timeline requests held until `open` while closed.
private actor GatedTransport: HTTPTransport {
    let inner: MockAPIServer
    private var isClosed = false
    private var held: [CheckedContinuation<Void, Never>] = []

    init(inner: MockAPIServer) { self.inner = inner }

    var heldCount: Int { held.count }

    func close() { isClosed = true }

    func open() {
        isClosed = false
        let waiting = held
        held = []
        for continuation in waiting { continuation.resume() }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if isClosed, request.url?.path().contains("/timelines/") == true {
            await withCheckedContinuation { held.append($0) }
        }
        return try await inner.send(request)
    }
}
