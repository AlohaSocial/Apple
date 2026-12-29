// SPDX-License-Identifier: MIT

import AlohaModels
import Dispatch
import Foundation
import Observation

/// What the watch last saw, kept in a file of its own so a screen opens on
/// something even where there is no connection at all (docs/09 §4).
///
/// A wrist is the place a phone is most often out of reach and Wi-Fi least
/// often there, and every screen used to open on a spinner that never ended.
/// Each list is one small JSON file in the app's own container: twenty posts
/// or notifications, written after every refresh that worked and read before
/// the next one starts. It is a cache, not a store — nothing in it is ever
/// the only copy of anything.
nonisolated enum WatchCache {
    enum Kind: String, CaseIterable {
        case timeline, mentions, notifications, conversations
    }

    /// One list, with whose it is and when it was fetched.
    struct Entry<Item: Codable>: Codable {
        var accountID: UUID
        var updatedAt: Date
        var items: [Item]
    }

    private static let storage = Storage()

    static var generation: UInt64 { storage.generation }

    /// The list `kind` last held for `accountID`, or nil: another account's
    /// posts are not this account's timeline.
    static func load<Item: Codable>(_ kind: Kind, accountID: UUID) -> Entry<Item>? {
        storage.load(kind, accountID: accountID)
    }

    static func save<Item: Codable & Sendable>(
        _ entry: Entry<Item>, as kind: Kind, ifGeneration generation: UInt64
    ) async {
        await storage.save(entry, as: kind, ifGeneration: generation)
    }

    /// Everything, when the phone signs out or switches account.
    static func clear() {
        storage.clear()
    }
}

private nonisolated final class Storage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.alohasocial.watch-cache", qos: .utility)
    private var epoch: UInt64 = 0

    var generation: UInt64 { queue.sync { epoch } }

    func load<Item: Codable>(
        _ kind: WatchCache.Kind, accountID: UUID
    ) -> WatchCache.Entry<Item>? {
        queue.sync {
            let decoder = AlohaJSON.makeDecoder()
            guard let url = file(for: kind), let data = try? Data(contentsOf: url),
                let entry = try? decoder.decode(WatchCache.Entry<Item>.self, from: data),
                entry.accountID == accountID
            else { return nil }
            return entry
        }
    }

    func save<Item: Codable & Sendable>(
        _ entry: WatchCache.Entry<Item>, as kind: WatchCache.Kind, ifGeneration expected: UInt64
    ) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }
                guard expected == self.epoch,
                    let directory = self.directory,
                    let url = self.file(for: kind),
                    let data = try? AlohaJSON.makeEncoder().encode(entry)
                else { return }
                try? FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true)
                // Complete protection is the right class for private posts and handles.
                try? data.write(to: url, options: [.atomic, .completeFileProtection])
            }
        }
    }

    func clear() {
        queue.sync {
            epoch &+= 1
            guard let directory else { return }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "WatchCache", directoryHint: .isDirectory)
    }

    private func file(for kind: WatchCache.Kind) -> URL? {
        directory?.appending(path: "\(kind.rawValue).json", directoryHint: .notDirectory)
    }
}

extension WatchCache.Entry: Sendable where Item: Sendable {}

/// A list a watch screen shows: the cached copy at once, then the server's
/// answer when it comes, and what to say when it did not.
@MainActor
@Observable
final class WatchFeed<Item: Codable & Sendable & Identifiable> {
    private(set) var items: [Item] = []
    /// When `items` came from the server; nil until anything has.
    private(set) var updatedAt: Date?
    /// True from the start, so an empty list does not say "nothing yet" in
    /// the moment before the first load begins.
    private(set) var isLoading = true
    /// The last refresh failed, so what is on screen is the cache.
    private(set) var isShowingCache = false

    private let kind: WatchCache.Kind
    private var loadedAccount: UUID?
    private var loadGeneration: UInt64 = 0

    init(_ kind: WatchCache.Kind) {
        self.kind = kind
    }

    /// Shows the cache first — instantly, from the file — and then asks the
    /// server. A failure keeps the cache on screen and says how old it is.
    func load(accountID: UUID?, fetch: () async throws -> [Item]) async {
        guard let accountID else { return }
        loadGeneration &+= 1
        let currentLoad = loadGeneration
        let cacheGeneration = WatchCache.generation
        if loadedAccount != accountID {
            loadedAccount = accountID
            let cached: WatchCache.Entry<Item>? = WatchCache.load(kind, accountID: accountID)
            items = cached?.items ?? []
            updatedAt = cached?.updatedAt
            isShowingCache = false
        }

        isLoading = true
        defer {
            if loadGeneration == currentLoad { isLoading = false }
        }
        do {
            let fresh = try await fetch()
            // The phone may have switched account while the request was out.
            guard loadGeneration == currentLoad, loadedAccount == accountID,
                WatchCache.generation == cacheGeneration, !Task.isCancelled
            else {
                return
            }
            let now = Date()
            items = fresh
            updatedAt = now
            isShowingCache = false
            let entry = WatchCache.Entry(accountID: accountID, updatedAt: now, items: fresh)
            // Encoding twenty posts is not free on a watch; it happens off
            // the main thread, after the list has already been drawn.
            await WatchCache.save(entry, as: kind, ifGeneration: cacheGeneration)
        } catch {
            guard loadGeneration == currentLoad, loadedAccount == accountID,
                WatchCache.generation == cacheGeneration, !Task.isCancelled
            else {
                return
            }
            isShowingCache = true
        }
    }
}
