// SPDX-License-Identifier: MIT

import AlohaNetwork
import CoreData
import Foundation
import OSLog
import SwiftData
import Synchronization

/// The store, in the app group so the share extension and the widgets read
/// what the app wrote.
///
/// **It is not a disposable cache.** Accounts, drafts and the send queue live
/// in it next to the cached timelines, so a store that is deleted loses posts
/// somebody has not sent yet. Three rules follow:
///
/// - Only the app may create, move or rebuild the file. An extension that
///   finds no store, or one it cannot read, gets an empty in-memory container
///   for that call and leaves the file alone — the Lock Screen widget runs
///   before the first unlock, when the file is unreadable but very much there.
/// - Even the app never deletes a store: one it cannot open is moved aside to
///   `AlohaSocial.unopenable-<time>.store`, so it can still be recovered. One
///   that fails for a reason that passes — a full disk, a store a newer build
///   wrote — is not even moved: this session runs in memory and leaves it.
/// - Each process opens the store once. A widget timeline used to stand up
///   three or four containers on the same file.
public enum StoreContainer {
    public static let appGroupIdentifier = "group.social.aloha.client"

    public static let schema = Schema(versionedSchema: AlohaSchemaV1.self)

    /// Who is opening the store, which decides what it may do to the file.
    public enum Role: Hashable, Sendable {
        /// The app: creates, adopts and, as a last resort, rebuilds it.
        case app
        /// An extension or intent that writes — the share extension's drafts,
        /// the widget's favourite. Never creates or rebuilds.
        case writer
        /// A process that only shows what the app wrote. Opened read-only.
        case reader
    }

    /// Why a container is empty rather than the store.
    public enum Fallback: String, Sendable {
        case noStoreYet
        case unreadable
        case unopenable
        /// The disk is full. The file is very likely fine.
        case outOfSpace
        /// Written by a newer build — an older TestFlight build installed
        /// over a newer one. That build can read it again.
        case newerVersion
    }

    enum Opened {
        case store(ModelContainer)
        case fallback(ModelContainer, Fallback)

        var container: ModelContainer {
            switch self {
            case .store(let container), .fallback(let container, _): container
            }
        }

        var fallback: Fallback? {
            if case .fallback(_, let reason) = self { return reason }
            return nil
        }
    }

    private static let logger = Logger(subsystem: "social.aloha.app", category: "store")
    private static let opened = Mutex<[Role: ModelContainer]>([:])

    static var processIsApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// This process's store, opened once and shared by every caller.
    ///
    /// In the app it is the store everything is written to; in an extension a
    /// writer that never creates or rebuilds the file. `inMemory` builds a
    /// fresh, unshared container — for tests and the mock mode.
    public static func make(inMemory: Bool = false) -> ModelContainer {
        if inMemory { return memoryContainer() }
        return shared(role: processIsApp ? .app : .writer)
    }

    /// The store for reading only. In the app this is the same container
    /// `make()` returns; elsewhere it is opened read-only, so a widget or the
    /// notification service cannot write to — or migrate — the app's store.
    public static func reader() -> ModelContainer {
        shared(role: processIsApp ? .app : .reader)
    }

    private static func shared(role: Role) -> ModelContainer {
        opened.withLock { cache in
            if let container = cache[role] { return container }
            let result = open(at: storeURL(), role: role)
            // A fallback is not kept: the next call, after the first unlock or
            // once the app has made the store, should find the real one.
            if case .store(let container) = result { cache[role] = container }
            return result.container
        }
    }

    /// Why this container stands in for a store that could not be opened, or
    /// nil when it is the store, or was asked to be in memory.
    ///
    /// The app has to know: such a container says there are no accounts, and
    /// nothing may be thrown away on its word.
    public static func fallback(of container: ModelContainer) -> Fallback? {
        container.configurations.lazy.compactMap { configuration in
            configuration.name.hasPrefix(fallbackName)
                ? Fallback(rawValue: String(configuration.name.dropFirst(fallbackName.count)))
                : nil
        }.first
    }

    /// Names the configuration of a stand-in, followed by the reason.
    private static let fallbackName = "fallback-"

    private static func emptied(_ reason: Fallback) -> Opened {
        .fallback(memoryContainer(name: fallbackName + reason.rawValue), reason)
    }

    /// Whether the folder still holds stores that were moved aside, and may
    /// be put back: their accounts are not in the store that replaced them.
    public static func hasStoresMovedAside() -> Bool {
        !asideCopies(in: storeURL().deletingLastPathComponent()).isEmpty
    }

    /// Opens the store at `url` as `role` may.
    static func open(at url: URL, role: Role) -> Opened {
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: url.path)

        if role != .app, !exists {
            logger.notice("no store yet; this process does not create one")
            return emptied(.noStoreYet)
        }
        if exists, !isReadable(url) {
            // Data protection before the first unlock, most likely. The file
            // is fine; it just cannot be read yet.
            logger.notice("the store cannot be read yet; leaving it as it is")
            return emptied(.unreadable)
        }
        if exists, writtenByNewerBuild(at: url) {
            // Opening it would succeed, and that is the danger: SwiftData's
            // lightweight inference migrates a store backwards as readily as
            // forwards, and drops whatever this build's model does not have.
            logger.fault(
                "the store was written by a newer build; leaving it as it is, this session runs in memory"
            )
            return emptied(.newerVersion)
        }
        if role == .app {
            try? manager.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        let errors: [any Error]
        switch tryOpen(at: url, role: role) {
        case .success(let container): return .store(container)
        case .failure(let failure): errors = failure.errors
        }

        guard role == .app else {
            return emptied(.unopenable)
        }
        // Moving the store aside signs the person out and puts their drafts
        // and send queue out of the app's reach. Worth it for a file that will
        // never open; not for one that fails today and opens tomorrow.
        if let passing = passingFailure(at: url, errors: errors) {
            logger.fault(
                "the store cannot be opened (\(String(describing: passing), privacy: .public)); leaving it in place, this session runs in memory"
            )
            return emptied(passing)
        }
        // Readable and still unopenable: a model this build cannot read, or a
        // damaged file. The app moves it aside — not away — and starts again.
        logger.fault("the store cannot be opened; moving it aside and starting a new one")
        guard moveAside(url) else {
            logger.fault("the store could not be moved aside; this session runs in memory")
            return emptied(.unopenable)
        }
        if case .success(let container) = tryOpen(at: url, role: role) {
            return .store(container)
        }
        logger.fault("a new store failed too; this session runs in memory")
        return emptied(.unopenable)
    }

    /// Why the store failed to open, when the reason is one that passes and
    /// the file should therefore stay exactly where it is.
    static func passingFailure(at url: URL, errors: [any Error]) -> Fallback? {
        if errors.contains(where: isOutOfSpace) || isVolumeNearlyFull(at: url) {
            return .outOfSpace
        }
        if let version = storedVersion(at: url), version > newestKnownVersion {
            return .newerVersion
        }
        return nil
    }

    /// SwiftData wraps the Core Data error and does not always pass its
    /// cause on, so the error is the first thing asked and the disk itself
    /// the second (`isVolumeNearlyFull`).
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
            (NSPOSIXErrorDomain, Int(ENOSPC)),
            (NSSQLiteErrorDomain, sqliteFull):
            return true
        default:
            break
        }
        if (error.userInfo[NSSQLiteErrorDomain] as? Int) == sqliteFull { return true }
        var underlying = error.underlyingErrors
        if let detailed = error.userInfo[NSDetailedErrorsKey] as? [any Error] {
            underlying += detailed
        }
        return underlying.contains(where: isOutOfSpace)
    }

    /// `SQLITE_FULL`, which Core Data reports in the SQLite error domain.
    private static let sqliteFull = 13

    /// Less room than SQLite needs to open, migrate or check a store of this
    /// size: at most a few megabytes for a journal and a migration copy.
    static let nearlyFullThreshold: Int64 = 20 * 1_024 * 1_024

    private static func isVolumeNearlyFull(at url: URL) -> Bool {
        let values = try? url.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard let available = values?.volumeAvailableCapacity else { return false }
        return Int64(available) < nearlyFullThreshold
    }

    /// Whether a newer build wrote the store: a schema version above the
    /// newest this build knows, or an entity this build's model does not
    /// have. The second catches a newer build that only added a model and
    /// kept the version number, which opens here without an error and loses
    /// that model's rows. Nothing that cannot be read says newer.
    static func writtenByNewerBuild(at url: URL) -> Bool {
        guard
            let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
                type: .sqlite, at: url)
        else { return false }
        if let version = storedVersion(in: metadata), version > newestKnownVersion {
            return true
        }
        guard let hashes = metadata[NSStoreModelVersionHashesKey] as? [String: Any] else {
            return false
        }
        let known = Set(schema.entities.map(\.name))
        return !Set(hashes.keys).isSubset(of: known)
    }

    /// The newest schema version this build knows how to open.
    static var newestKnownVersion: Schema.Version {
        AlohaMigrationPlan.schemas.map { $0.versionIdentifier }.max() ?? Schema.Version(1, 0, 0)
    }

    /// The schema version the store says it was written with, read from its
    /// metadata without opening it. `nil` for a file that has none — damaged,
    /// or written before versions were recorded.
    static func storedVersion(at url: URL) -> Schema.Version? {
        guard
            let metadata = try? NSPersistentStoreCoordinator.metadataForPersistentStore(
                type: .sqlite, at: url)
        else { return nil }
        return storedVersion(in: metadata)
    }

    private static func storedVersion(in metadata: [String: Any]) -> Schema.Version? {
        guard let identifiers = metadata[NSStoreModelVersionIdentifiersKey] as? [Any] else {
            return nil
        }
        return identifiers.compactMap { parseVersion($0 as? String) }.max()
    }

    static func parseVersion(_ string: String?) -> Schema.Version? {
        guard let string else { return nil }
        let parts = string.split(separator: ".").map { Int($0) }
        guard (1...3).contains(parts.count), parts.allSatisfy({ ($0 ?? -1) >= 0 }) else {
            return nil
        }
        let numbers = parts.compactMap { $0 } + Array(repeating: 0, count: 3 - parts.count)
        return Schema.Version(numbers[0], numbers[1], numbers[2])
    }

    struct OpenFailure: Error {
        var errors: [any Error]
    }

    /// The migration plan first, then SwiftData's own lightweight inference: a
    /// store written by a build from before the plan existed carries a model
    /// the plan does not name, and inference is what has always opened those.
    private static func tryOpen(
        at url: URL, role: Role
    ) -> Result<ModelContainer, OpenFailure> {
        let configuration = ModelConfiguration(
            schema: schema, url: url, allowsSave: role != .reader, cloudKitDatabase: .none)
        var errors: [any Error] = []
        do {
            return .success(
                try ModelContainer(
                    for: schema, migrationPlan: AlohaMigrationPlan.self,
                    configurations: [configuration]))
        } catch {
            errors.append(error)
            logger.error(
                "store did not open with the migration plan: \(String(describing: error), privacy: .public)"
            )
        }
        do {
            return .success(try ModelContainer(for: schema, configurations: [configuration]))
        } catch {
            errors.append(error)
            logger.error("store did not open: \(String(describing: error), privacy: .public)")
            return .failure(OpenFailure(errors: errors))
        }
    }

    private static func memoryContainer(name: String? = nil) -> ModelContainer {
        do {
            return try ModelContainer(
                for: schema,
                configurations: [
                    ModelConfiguration(name, schema: schema, isStoredInMemoryOnly: true)
                ])
        } catch {
            // A memory-only container for a schema that already compiled can
            // only fail because the schema itself is wrong, which is
            // programmer error rather than a runtime condition — the one trap
            // docs/12 §1 sanctions, and a clearer crash than a force try.
            preconditionFailure("in-memory model container failed: \(error)")
        }
    }

    private static func storeURL() -> URL {
        if AppGroup.isEnabled,
            let groupURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: appGroupIdentifier)
        {
            let shared = groupURL.appending(path: "AlohaSocial.store")
            adoptLocalStoreIfNeeded(into: shared)
            return shared
        }
        // No app group entitlement (an unsigned local build, say): fall back to
        // the app's own container rather than refusing to launch.
        logger.notice("app group container unavailable; using the local container")
        return localConfiguration.url
    }

    /// The app's own container, said explicitly: SwiftData's default
    /// `groupContainer: .automatic` moves into the first app group the binary
    /// is entitled to, which is not "local" at all.
    private static var localConfiguration: ModelConfiguration {
        ModelConfiguration(schema: schema, groupContainer: .none, cloudKitDatabase: .none)
    }

    /// Whether the file's bytes can be read at all — false before the first
    /// unlock, when data protection keeps the file closed.
    static func isReadable(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 16)) != nil
    }

    /// Copies the store a build without the app group kept in the app's own
    /// container into the group, the first time the group is there, and
    /// removes the original only once every file has arrived.
    ///
    /// Accounts and drafts live in it: a fresh group store would greet everyone
    /// who updates with the sign-in screen. Only the app does this — an
    /// extension's own container never held anything worth moving.
    static func adoptLocalStoreIfNeeded(
        into shared: URL,
        from local: URL = localConfiguration.url,
        isApp: Bool = processIsApp
    ) {
        let manager = FileManager.default
        guard isApp, local != shared,
            !manager.fileExists(atPath: shared.path),
            manager.fileExists(atPath: local.path)
        else { return }
        // The write-ahead log and its index go with the store, or the last
        // writes before the update are lost on the way.
        let suffixes = ["", "-wal", "-shm"].filter {
            manager.fileExists(atPath: local.path + $0)
        }
        var copied: [URL] = []
        do {
            try manager.createDirectory(
                at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
            // The log first and the store last: a store file in the group is
            // what says the adoption happened, so it has to be the final step.
            for suffix in suffixes.reversed() {
                let target = URL(fileURLWithPath: shared.path + suffix)
                try manager.copyItem(at: URL(fileURLWithPath: local.path + suffix), to: target)
                copied.append(target)
            }
        } catch {
            // Nothing is lost: the original is still where it was, and the
            // next launch tries again.
            logger.error(
                "could not copy the local store: \(String(describing: error), privacy: .public)")
            for target in copied { try? manager.removeItem(at: target) }
            return
        }
        for suffix in suffixes {
            try? manager.removeItem(at: URL(fileURLWithPath: local.path + suffix))
        }
        logger.notice("moved the local store into the app group")
    }

    /// How many stores moved aside are kept, newest first. A second failure
    /// must not cost the copy the first one saved, and a store that fails on
    /// every launch must not fill the disk with copies of itself.
    static let keptAsideCopies = 3

    private static let asidePrefix = "AlohaSocial.unopenable-"

    /// Puts an unopenable store where a new one will not overwrite it, under
    /// a name of its own, and keeps the newest `keptAsideCopies` of them.
    ///
    /// All or nothing: the log goes with the store, or the store stays where
    /// it is with its log beside it. Returns whether it moved. Nothing here
    /// ever deletes the store it was asked to move — one that cannot be moved
    /// stays in place, and this session runs in memory instead.
    @discardableResult
    static func moveAside(
        _ url: URL, now: Date = Date(),
        move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) -> Bool {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        let stamp = asideStamp(now)
        var aside = directory.appending(path: "\(asidePrefix)\(stamp).store")
        var attempt = 1
        while manager.fileExists(atPath: aside.path) {
            attempt += 1
            aside = directory.appending(path: "\(asidePrefix)\(stamp)-\(attempt).store")
        }

        // The store first: once it has gone, nothing left behind can be
        // mistaken for it.
        var moved: [(from: URL, to: URL)] = []
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + suffix)
            let target = URL(fileURLWithPath: aside.path + suffix)
            guard manager.fileExists(atPath: source.path) else { continue }
            do {
                try move(source, target)
                moved.append((source, target))
            } catch {
                logger.error(
                    "could not move the store aside: \(String(describing: error), privacy: .public)"
                )
                // A log left beside a new store would be replayed into it,
                // so what did move goes back.
                for item in moved.reversed() { try? move(item.to, item.from) }
                return false
            }
        }
        pruneAsideCopies(in: directory)
        return true
    }

    /// Sorts in time order as text, and says when it happened to whoever
    /// opens the folder to recover it.
    private static func asideStamp(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(timeZone: .gmt)
                .year().month().day().time(includingFractionalSeconds: false)
                .dateTimeSeparator(.standard)
        )
        .replacingOccurrences(of: ":", with: "")
    }

    /// The stores moved aside, oldest first.
    static func asideCopies(in directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return
            names
            .filter { $0.hasPrefix(asidePrefix) && $0.hasSuffix(".store") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { directory.appending(path: $0) }
    }

    private static func pruneAsideCopies(in directory: URL) {
        let copies = asideCopies(in: directory)
        for store in copies.dropLast(keptAsideCopies) {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(fileURLWithPath: store.path + suffix))
            }
        }
    }
}

/// Retention, from docs/04 §4. Sweeping is budgeted so it cannot stall a launch.
public enum CachePolicy {
    public static let homeTimelineLimit = 500
    public static let otherTimelineLimit = 200
    public static let notificationLimit = 500
    /// How long a timeline that ages keeps its rows after its last new post.
    public static let otherTimelineLifetime: TimeInterval = 7 * 86_400
    /// How many timelines that age each account keeps, newest first.
    public static let otherTimelineCount = 30
    public static let orphanStatusLifetime: TimeInterval = 7 * 86_400
    public static let relationshipLifetime: TimeInterval = 86_400
    public static let watchPositionLifetime: TimeInterval = 30 * 86_400
    public static let maximumDeletionsPerPass = 2_000

    public static func limit(forTimelineKey key: String) -> Int {
        key == "home:home" ? homeTimelineLimit : otherTimelineLimit
    }

    /// Whether a timeline's cache is dropped once it goes unused.
    ///
    /// Each mode's view of the home timeline is kept: they are what the app
    /// opens on, and the widgets read `home:home`. So are the person's own
    /// lists — direct messages, favourites and bookmarks — which gain a post
    /// only when the person adds one, so going a week without one says
    /// nothing about whether they are still read. Everything else — a
    /// profile, a tag, a list, local and federated — ages, because the ones
    /// keyed by an id are made for every profile and tag somebody opens and
    /// would otherwise only ever grow. A key is the mode, a colon and the
    /// source; a source may contain colons of its own.
    public static func ages(timelineKey key: String) -> Bool {
        let source = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .last
        return !keptSources.contains(source.map(String.init) ?? "")
    }

    /// The sources whose timelines never age, in every mode.
    private static let keptSources: Set<String> = ["home", "direct", "favourites", "bookmarks"]
}
