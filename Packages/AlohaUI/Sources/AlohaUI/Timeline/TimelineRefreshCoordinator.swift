// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation

/// One fetch-and-write per timeline at a time, per account.
///
/// Every window keeps its own `TimelineModel` — its own rows, scroll
/// position and pill — and every one of them hears the same poll. Each used
/// to fetch the same head and write it to the same store. Now the first to
/// ask does the work and the others wait for it and merge what it brought
/// into their own rows.
@MainActor
final class TimelineRefreshCoordinator {
    /// What a shared refresh hands every model waiting on it.
    struct Result: Sendable {
        var harvest: TimelineModel.Harvest
        /// When the page was asked for, so each model can tell which of its
        /// own interactions the page is older than.
        var requestedAt: Date
    }

    private struct Key: Hashable {
        let timelineKey: String
        let anchor: PageAnchor
        /// A cold refresh replaces the cache; a merge must not be joined by
        /// one that expects it replaced, nor the other way round.
        let replacesCache: Bool
    }

    private var inFlight: [Key: Task<Result, any Error>] = [:]

    /// How many refreshes are under way, for tests.
    var inFlightCount: Int { inFlight.count }

    /// Runs `work` unless the same refresh is already under way, in which case
    /// it waits for that one instead. A head fetch under way also serves a
    /// request for only what is newer than some post: it reaches at least as
    /// far, and the merge opens a gap where it does not.
    ///
    /// - Returns: the result, and whether it was another caller's — that
    ///   caller already wrote it to the store.
    func run(
        timelineKey: String, anchor: PageAnchor, replacesCache: Bool,
        work: @escaping @MainActor () async throws -> Result
    ) async throws -> (result: Result, joined: Bool) {
        let key = Key(timelineKey: timelineKey, anchor: anchor, replacesCache: replacesCache)
        let head = Key(timelineKey: timelineKey, anchor: .cold, replacesCache: replacesCache)
        if let running = inFlight[key] ?? inFlight[head] {
            return (try await running.value, true)
        }
        let task = Task { @MainActor in
            defer { inFlight[key] = nil }
            return try await work()
        }
        inFlight[key] = task
        return (try await task.value, false)
    }
}
