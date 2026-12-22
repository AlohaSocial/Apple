// SPDX-License-Identifier: MIT
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

@Suite("Timeline page buffer")
@MainActor
struct TimelinePrefetchTests {
    @Test("The next page starts before the reader reaches the last post")
    func aheadOfEnd() {
        #expect(!TimelineModel.shouldPrefetchOlder(at: 11, of: 20))
        #expect(TimelineModel.shouldPrefetchOlder(at: 12, of: 20))
        #expect(TimelineModel.shouldPrefetchOlder(at: 19, of: 20))
    }

    @Test("An unknown post triggers no page request")
    func noSpuriousRequests() async throws {
        let (model, server) = try await makeModel(statusCount: Endpoint.homeTimelineLimit * 2)
        await model.appear()
        let before = await timelineRequests(server)
        await model.prefetchOlder(near: "missing")
        #expect(await timelineRequests(server) == before)
    }

    @Test("Prefetching looks at a bounded window, however long the list")
    func boundedWindow() {
        let far = TimelineModel.prefetchWindow(at: 400, of: 500, distance: 10)
        #expect(far.ahead == 400..<410)
        #expect(far.behind == 380..<390)
        let top = TimelineModel.prefetchWindow(at: 0, of: 500, distance: 10)
        #expect(top.ahead == 0..<10)
        #expect(top.behind.isEmpty)
        let end = TimelineModel.prefetchWindow(at: 499, of: 500, distance: 10)
        #expect(end.ahead == 499..<500)
        // A policy of none asks for nothing and stops nothing.
        let none = TimelineModel.prefetchWindow(at: 5, of: 500, distance: 0)
        #expect(none.ahead.isEmpty && none.behind.isEmpty)
    }

    @Test("The index knows where a row and a post are, the first of a repeated id")
    func positions() async throws {
        let (model, _) = try await makeModel(statusCount: 3)
        await model.appear()
        let posts = model.rows.compactMap(\.status)
        let rows: [TimelineRow] = [
            .status(posts[0]), .gap(id: "gap"), .status(posts[1]), .status(posts[0]),
        ]
        let index = TimelineIndex(rows: rows, webLinks: [:])
        #expect(index.position(ofRow: "gap") == 1)
        #expect(index.position(ofRow: posts[1].id) == 2)
        #expect(index.position(ofStatus: posts[1].id) == 1)
        #expect(index.position(ofStatus: posts[0].id) == 0)
        #expect(index.position(ofRow: "missing") == nil)
        #expect(index.status(id: posts[1].id) == posts[1])
    }

    @Test("A short first page never requests another page")
    func shortHistoryStopsImmediately() async throws {
        let (model, server) = try await makeModel(statusCount: 3)
        await model.appear()
        #expect(model.rows.compactMap(\.status).count == 3)
        let before = await timelineRequests(server)
        #expect(before == 1)
        let last = try #require(model.rows.compactMap(\.status).last?.id)
        await model.prefetchOlder(near: last)
        await model.prefetchOlder(near: last)
        #expect(await timelineRequests(server) == before)
    }

    @Test("A final partial page stops subsequent buffered requests")
    func finalPartialPageStops() async throws {
        let total = Endpoint.homeTimelineLimit + 5
        let (model, server) = try await makeModel(statusCount: total)
        await model.appear()
        #expect(model.rows.compactMap(\.status).count < total)
        await model.loadOlder()
        #expect(model.rows.compactMap(\.status).count == total)
        let before = await timelineRequests(server)
        await model.loadOlder()
        #expect(await timelineRequests(server) == before)
    }

    @Test("Overlapping near-end events share one older-page request")
    func overlappingRequestsAreBounded() async throws {
        let (model, server) = try await makeModel(statusCount: Endpoint.homeTimelineLimit * 3 + 5)
        await model.appear()
        await server.delayOlderPages()
        async let first: Void = model.loadOlder()
        async let second: Void = model.loadOlder()
        _ = await (first, second)
        #expect(await timelineRequests(server) == 2)
        #expect(model.rows.compactMap(\.status).count == Endpoint.homeTimelineLimit * 2)
    }

    @Test("A successful older-page retry clears the offline state")
    func retryClearsOfflineState() async throws {
        let total = Endpoint.homeTimelineLimit + 5
        let (model, server) = try await makeModel(statusCount: total)
        await model.appear()
        await server.failNextOlderPage()
        await model.loadOlder()
        let wasOffline = model.isOffline
        #expect(wasOffline)
        #expect(model.rows.compactMap(\.status).count == Endpoint.homeTimelineLimit)
        await model.loadOlder()
        #expect(!model.isOffline)
        #expect(model.errorMessage == nil)
        #expect(model.rows.compactMap(\.status).count == total)
    }

    @Test("A page is written to the shared store with the process held")
    func writesHoldTheProcess() async throws {
        let (model, _) = try await makeModel(statusCount: Endpoint.homeTimelineLimit + 5)
        let holds = Holds()
        let hold: @MainActor @Sendable (String) -> (@MainActor () -> Void) = { holds.begin($0) }
        await BackgroundWork.$holdProcess.withValue(hold) {
            await model.appear()
            #expect(holds.begun == ["timeline"])
            await model.loadOlder()
            #expect(holds.begun == ["timeline", "timeline"])
        }
        #expect(holds.open == 0)
    }

    @MainActor
    private final class Holds {
        private(set) var begun: [String] = []
        private(set) var open = 0

        func begin(_ name: String) -> (@MainActor () -> Void) {
            begun.append(name)
            open += 1
            return { self.open -= 1 }
        }
    }

    private func timelineRequests(_ server: TimelineRecordingTransport) async -> Int {
        await server.loggedPaths.filter {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "api/v1/timelines/home"
        }.count
    }

    private func makeModel(
        statusCount: Int
    ) async throws -> (TimelineModel, TimelineRecordingTransport) {
        let server = MockAPIServer(configuration: .mastodon43, statusCount: statusCount)
        let transport = TimelineRecordingTransport(server: server)
        let container = StoreContainer.make(inMemory: true)
        let accounts = AccountStore(modelContainer: container)
        let base = try #require(URL(string: "https://cloud.example.test/"))
        let snapshot = try await accounts.addAccount(
            instanceHost: "cloud.example.test", apiBase: base,
            account: Account(id: "1", username: "alice", acct: "alice"),
            capabilities: .minimal(apiBase: base))
        let session = AccountSession(
            snapshot: snapshot, token: "test-token", transport: transport,
            timelines: TimelineStore(modelContainer: container),
            support: SupportStore(modelContainer: container), accounts: accounts)
        return (TimelineModel(key: .init(mode: .home, source: .home), session: session), transport)
    }

}

private actor TimelineRecordingTransport: HTTPTransport {
    let server: MockAPIServer
    var requests: [URL] = []
    private var delaysOlderPages = false
    private var failsNextOlderPage = false

    func failNextOlderPage() { failsNextOlderPage = true }

    func delayOlderPages() { delaysOlderPages = true }
    var loggedPaths: [String] { requests.map { $0.path() } }

    init(server: MockAPIServer) { self.server = server }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if let url = request.url {
            requests.append(url)
            if failsNextOlderPage, url.query()?.contains("max_id=") == true {
                failsNextOlderPage = false
                throw APIError.transport(URLError(.notConnectedToInternet))
            }
            if delaysOlderPages, url.query()?.contains("max_id=") == true {
                try await Task.sleep(for: .milliseconds(25))
            }
        }
        return try await server.send(request)
    }
}
