// SPDX-License-Identifier: MIT

import XCTest

@testable import AlohaSocialWatch

final class WatchCacheTests: XCTestCase {
    @MainActor
    func testDelayedWriteCannotRestoreCacheAfterSignOut() async {
        let accountID = UUID()
        let entry = WatchCache.Entry(accountID: accountID, updatedAt: Date(), items: ["private"])
        let (stream, continuation) = AsyncStream<Void>.makeStream()

        WatchCache.clear()
        let generation = WatchCache.generation
        let delayedWrite = Task.detached {
            for await _ in stream { break }
            await WatchCache.save(entry, as: .conversations, ifGeneration: generation)
        }

        WatchCache.clear()
        continuation.yield(())
        continuation.finish()
        await delayedWrite.value

        let cached: WatchCache.Entry<String>? = WatchCache.load(
            .conversations, accountID: accountID)
        XCTAssertNil(cached)
        WatchCache.clear()
    }

    @MainActor
    func testInFlightFetchCannotUpdateFeedAfterSignOut() async {
        let accountID = UUID()
        let feed = WatchFeed<WatchCacheTestItem>(.timeline)
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (response, responseContinuation) = AsyncStream<Void>.makeStream()

        WatchCache.clear()
        let load = Task {
            await feed.load(accountID: accountID) {
                startedContinuation.yield(())
                startedContinuation.finish()
                for await _ in response { break }
                return [WatchCacheTestItem(id: UUID())]
            }
        }

        for await _ in started { break }
        WatchCache.clear()
        responseContinuation.yield(())
        responseContinuation.finish()
        await load.value

        XCTAssertTrue(feed.items.isEmpty)
        WatchCache.clear()
    }

    @MainActor
    func testOlderRefreshCannotOverwriteNewerResult() async {
        let accountID = UUID()
        let olderID = UUID()
        let newerID = UUID()
        let feed = WatchFeed<WatchCacheTestItem>(.timeline)
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (response, responseContinuation) = AsyncStream<Void>.makeStream()

        WatchCache.clear()
        let olderLoad = Task {
            await feed.load(accountID: accountID) {
                startedContinuation.yield(())
                startedContinuation.finish()
                for await _ in response { break }
                return [WatchCacheTestItem(id: olderID)]
            }
        }

        for await _ in started { break }
        await feed.load(accountID: accountID) {
            [WatchCacheTestItem(id: newerID)]
        }
        responseContinuation.yield(())
        responseContinuation.finish()
        await olderLoad.value

        XCTAssertEqual(feed.items.map(\.id), [newerID])
        let cached: WatchCache.Entry<WatchCacheTestItem>? = WatchCache.load(
            .timeline, accountID: accountID)
        XCTAssertEqual(cached?.items.first?.id, Optional(newerID))
        WatchCache.clear()
    }

    @MainActor
    func testOlderFailureCannotClearNewerLoadingState() async {
        let accountID = UUID()
        let feed = WatchFeed<WatchCacheTestItem>(.timeline)
        let (olderStarted, olderStartedContinuation) = AsyncStream<Void>.makeStream()
        let (olderResponse, olderResponseContinuation) = AsyncStream<Void>.makeStream()
        let (newerStarted, newerStartedContinuation) = AsyncStream<Void>.makeStream()
        let (newerResponse, newerResponseContinuation) = AsyncStream<Void>.makeStream()

        WatchCache.clear()
        let olderLoad = Task {
            await feed.load(accountID: accountID) {
                olderStartedContinuation.yield(())
                olderStartedContinuation.finish()
                for await _ in olderResponse { break }
                throw WatchCacheTestError.expected
            }
        }
        for await _ in olderStarted { break }

        let newerID = UUID()
        let newerLoad = Task {
            await feed.load(accountID: accountID) {
                newerStartedContinuation.yield(())
                newerStartedContinuation.finish()
                for await _ in newerResponse { break }
                return [WatchCacheTestItem(id: newerID)]
            }
        }
        for await _ in newerStarted { break }

        olderResponseContinuation.yield(())
        olderResponseContinuation.finish()
        await olderLoad.value

        XCTAssertTrue(feed.isLoading)
        XCTAssertFalse(feed.isShowingCache)

        newerResponseContinuation.yield(())
        newerResponseContinuation.finish()
        await newerLoad.value

        XCTAssertEqual(feed.items.map(\.id), [newerID])
        XCTAssertFalse(feed.isShowingCache)
        WatchCache.clear()
    }
}

private struct WatchCacheTestItem: Codable, Identifiable, Sendable {
    let id: UUID
}

private enum WatchCacheTestError: Error {
    case expected
}
