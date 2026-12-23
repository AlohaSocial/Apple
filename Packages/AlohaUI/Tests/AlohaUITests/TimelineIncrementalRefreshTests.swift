// SPDX-License-Identifier: MIT
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

@Suite("Timeline polls and shared refreshes")
@MainActor
struct TimelineIncrementalRefreshTests {
    // MARK: - Where a refresh starts

    @Test("A poll asks only for what is newer while the last full fetch is recent")
    func pollIsIncrementalWhileRecent() {
        let now = Date()
        let anchor = TimelineModel.refreshAnchor(
            wantsOnlyNewPosts: true, direction: .newer, pagesOnlyByLink: false,
            newestKnownID: "42", lastFullRefresh: now.addingTimeInterval(-60), now: now)
        #expect(anchor == .immediatelyAfter("42"))
    }

    @Test("The head is fetched in full for a pull, a first fetch, a cold merge, and now and then")
    func headIsFetchedWhenItMatters() {
        let now = Date()
        let recent = now.addingTimeInterval(-60)
        func anchor(
            wants: Bool = true, direction: TimelineMerge.Direction = .newer,
            byLink: Bool = false, newest: String? = "42", last: Date? = recent
        ) -> PageAnchor {
            TimelineModel.refreshAnchor(
                wantsOnlyNewPosts: wants, direction: direction, pagesOnlyByLink: byLink,
                newestKnownID: newest, lastFullRefresh: last, now: now)
        }
        #expect(anchor(wants: false) == .cold)
        #expect(anchor(direction: .cold) == .cold)
        #expect(anchor(byLink: true) == .cold)
        #expect(anchor(newest: nil) == .cold)
        #expect(anchor(last: nil) == .cold)
        let stale = now.addingTimeInterval(-TimelineModel.reconcileInterval - 1)
        #expect(anchor(last: stale) == .cold)
    }

    // MARK: - Incremental polls

    @Test("A poll fetches only the posts above the newest, with since_id")
    func pollFetchesOnlyNewPosts() async throws {
        let (models, server, made, _) = try await makeModels(statusCount: 100)
        let transport = try #require(made as? RecordingTransport)
        let model = models[0]
        await model.appear()
        model.readerIsAtTop = true
        await server.publishPosts(3)
        await transport.reset()

        await model.refreshNewPosts()

        let asked = await transport.timelineQueries
        #expect(asked.count == 1)
        #expect(asked.first?["since_id"] == "1000")
        #expect(Array(rowIDs(model).prefix(4)) == ["1003", "1002", "1001", "1000"])
        #expect(!rowIDs(model).contains { $0.hasPrefix("gap:") })

        // Nothing new: the next poll starts from the newest post fetched.
        await transport.reset()
        await model.refreshNewPosts()
        #expect(await transport.timelineQueries.first?["since_id"] == "1003")
    }

    /// More arrived than one page holds: the page goes on top with a gap
    /// under it, as a head fetch that does not reach the rows does, and
    /// filling the gap brings the rest. Nothing is skipped.
    @Test("A full page from a poll opens a gap, and nothing between is lost")
    func fullPollPageOpensGap() async throws {
        let (models, server, made, _) = try await makeModels(statusCount: 100)
        let transport = try #require(made as? RecordingTransport)
        let model = models[0]
        await model.appear()
        model.readerIsAtTop = true
        await server.publishPosts(100)
        await transport.reset()

        await model.refreshNewPosts()

        #expect(await transport.timelineQueries.first?["since_id"] == "1000")
        let gap = try #require(rowIDs(model).first { $0.hasPrefix("gap:") })
        #expect(Array(rowIDs(model).prefix(Endpoint.homeTimelineLimit)) == newestFirst(1061...1100))

        #expect(!gap.isEmpty)
        for _ in 0..<5 {
            guard let next = rowIDs(model).first(where: { $0.hasPrefix("gap:") }) else { break }
            await model.fillGap(id: next, fromBelow: false)
        }
        let ids = rowIDs(model)
        #expect(!ids.contains { $0.hasPrefix("gap:") })
        #expect(Array(ids.prefix(140)) == newestFirst(961...1100))
    }

    @Test("A pull fetches the whole head even right after a poll")
    func pullFetchesTheHead() async throws {
        let (models, _, made, _) = try await makeModels(statusCount: 100)
        let transport = try #require(made as? RecordingTransport)
        let model = models[0]
        await model.appear()
        await model.refreshNewPosts()
        await transport.reset()

        await model.refresh(revealingArrivals: true)

        let asked = await transport.timelineQueries
        #expect(asked.count == 1)
        #expect(asked.first?["since_id"] == nil)
    }

    @Test("A media feed polled here asks for one upstream page, not several")
    func mediaPollTakesOnePage() async throws {
        let (models, server, made, _) = try await makeModels(
            statusCount: 100, key: TimelineKey(mode: .photos, source: .home))
        let transport = try #require(made as? RecordingTransport)
        let model = models[0]
        await model.appear()
        #expect(await eventually { !model.isPagingOlder && !model.isRefreshing })
        await server.publishPosts(100)
        await transport.reset()

        await model.refreshNewPosts()

        let asked = await transport.timelineQueries
        #expect(asked.count == 1)
        #expect(asked.first?["since_id"] != nil)
    }

    // MARK: - Several windows

    /// Three windows on one account's Home: a poll used to fetch the head
    /// three times and write it to the store three times.
    @Test("Windows on the same timeline share one fetch and keep their own rows")
    func windowsShareOneFetch() async throws {
        let (models, server, made, session) = try await makeModels(
            statusCount: 100, windows: 3, transport: { HeldTransport(inner: $0) })
        let gate = try #require(made as? HeldTransport)
        for model in models { await model.appear() }
        await server.publishPosts(2)
        models[0].readerIsAtTop = true
        models[1].readerIsAtTop = false
        models[2].readerIsAtTop = true

        await gate.reset()
        await gate.close()
        let refreshes = models.map { model in Task { await model.refresh() } }
        var held = 0
        for _ in 0..<300 where held < 1 {
            held = await gate.heldCount
            if held < 1 { try await Task.sleep(for: .milliseconds(10)) }
        }
        // Give the other two the chance to ask as well, which they must not.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await gate.heldCount == 1)
        await gate.open()
        for refresh in refreshes { await refresh.value }

        #expect(await gate.timelineRequests == 1)
        #expect(Array(rowIDs(models[0]).prefix(2)) == ["1002", "1001"])
        #expect(Array(rowIDs(models[2]).prefix(2)) == ["1002", "1001"])
        // The reader of the second window was scrolled down: theirs wait
        // behind the pill, as they would have alone.
        #expect(models[1].pendingNewCount == 2)
        #expect(rowIDs(models[1]).first == "1000")
        #expect(session.timelineRefreshes.inFlightCount == 0)
    }

    @Test("A poll joins a head fetch under way rather than asking again")
    func pollJoinsHeadFetch() async throws {
        let (models, server, made, _) = try await makeModels(
            statusCount: 100, windows: 2, transport: { HeldTransport(inner: $0) })
        let gate = try #require(made as? HeldTransport)
        for model in models {
            await model.appear()
            model.readerIsAtTop = true
        }
        await server.publishPosts(1)

        await gate.reset()
        await gate.close()
        let pull = Task { await models[0].refresh(revealingArrivals: true) }
        for _ in 0..<300 where await gate.heldCount < 1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let poll = Task { await models[1].refreshNewPosts() }
        try await Task.sleep(for: .milliseconds(100))
        await gate.open()
        await pull.value
        await poll.value

        #expect(await gate.timelineRequests == 1)
        #expect(rowIDs(models[1]).first == "1001")
    }

    // MARK: - Helpers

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

    private func eventually(
        within timeout: Duration = .seconds(60), _ condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Models for `windows` windows on one account's timeline, over one
    /// session and store, as a Mac with several windows has.
    private func makeModels(
        statusCount: Int, key: TimelineKey = TimelineKey(mode: .home, source: .home),
        windows: Int = 1,
        transport wrap: (MockAPIServer) -> any HTTPTransport = { RecordingTransport(inner: $0) }
    ) async throws -> (
        models: [TimelineModel], server: MockAPIServer, transport: any HTTPTransport,
        session: AccountSession
    ) {
        let server = MockAPIServer(configuration: .mastodon43, statusCount: statusCount)
        let container = StoreContainer.make(inMemory: true)
        let accounts = AccountStore(modelContainer: container)
        let base = try #require(URL(string: "https://cloud.example.test/"))
        let snapshot = try await accounts.addAccount(
            instanceHost: "cloud.example.test", apiBase: base,
            account: Account(id: "1", username: "alice", acct: "alice"),
            capabilities: .minimal(apiBase: base))
        let transport = wrap(server)
        let session = AccountSession(
            snapshot: snapshot, token: "test-token", transport: transport,
            timelines: TimelineStore(modelContainer: container),
            support: SupportStore(modelContainer: container), accounts: accounts)
        let models = (0..<windows).map { _ in TimelineModel(key: key, session: session) }
        return (models, server, transport, session)
    }
}

/// The mock server, noting the query of every timeline request.
private actor RecordingTransport: HTTPTransport {
    let inner: MockAPIServer
    private(set) var timelineQueries: [[String: String]] = []

    init(inner: MockAPIServer) { self.inner = inner }

    func reset() { timelineQueries = [] }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let url = request.url, url.path().contains("/timelines/") {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            timelineQueries.append(
                Dictionary(
                    items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first }
                ))
        }
        return try await inner.send(request)
    }
}

/// The mock server, with timeline requests counted, and held until `open`
/// while closed.
private actor HeldTransport: HTTPTransport {
    let inner: MockAPIServer
    private var isClosed = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var timelineRequests = 0

    init(inner: MockAPIServer) { self.inner = inner }

    var heldCount: Int { held.count }

    func reset() { timelineRequests = 0 }
    func close() { isClosed = true }

    func open() {
        isClosed = false
        let waiting = held
        held = []
        for continuation in waiting { continuation.resume() }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url?.path().contains("/timelines/") == true {
            timelineRequests += 1
            if isClosed { await withCheckedContinuation { held.append($0) } }
        }
        return try await inner.send(request)
    }
}
