// SPDX-License-Identifier: MIT

import AlohaModels
import CoreData
import Foundation
import SwiftData
import Testing

@testable import AlohaStore

private func scratchStore() throws -> (root: URL, store: URL) {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "aloha-open-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return (root, root.appending(path: "AlohaSocial.store"))
}

/// A store with one account in it, written the way a build from before the
/// migration plan wrote it: the plain schema, no plan.
private func seedStore(at url: URL) throws {
    let container = try ModelContainer(
        for: StoreContainer.schema,
        configurations: [ModelConfiguration(schema: StoreContainer.schema, url: url)])
    let context = ModelContext(container)
    context.insert(
        AccountRecord(
            instanceHost: "example.social", apiBase: URL(string: "https://example.social/")!,
            handle: "alice", displayName: "Alice", serverAccountID: "1",
            capabilities: .minimal(apiBase: URL(string: "https://example.social/")!)))
    let draft = DraftRecord(accountID: UUID(), text: "not sent yet")
    draft.queuedForSend = true
    context.insert(draft)
    try context.save()
}

/// A store written by a build one schema version ahead, with a change this
/// build cannot migrate back from: a draft's text became a number.
private func seedNewerStore(at url: URL) throws {
    let model = try #require(
        NSManagedObjectModel.makeManagedObjectModel(for: AlohaSchemaV1.models)?.copy()
            as? NSManagedObjectModel)
    let text = try #require(model.entitiesByName["DraftRecord"]?.attributesByName["text"])
    text.attributeType = .integer64AttributeType
    text.defaultValue = 0
    model.versionIdentifiers = ["2.0.0"]
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let added = try coordinator.addPersistentStore(type: .sqlite, at: url)
    try coordinator.remove(added)
}

/// A store written by a newer build whose only change is one more model:
/// a change lightweight inference makes in either direction, so this build
/// would open it without complaint and drop the new model's rows.
private func seedStoreWithAddedModel(at url: URL, version: String) throws {
    let model = try #require(
        NSManagedObjectModel.makeManagedObjectModel(for: AlohaSchemaV1.models)?.copy()
            as? NSManagedObjectModel)
    let future = NSEntityDescription()
    future.name = "FutureRecord"
    future.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
    let note = NSAttributeDescription()
    note.name = "note"
    note.attributeType = .stringAttributeType
    note.isOptional = true
    future.properties = [note]
    model.entities.append(future)
    model.versionIdentifiers = [version]
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
    let added = try coordinator.addPersistentStore(type: .sqlite, at: url)
    try coordinator.remove(added)
}

private func storedEntities(at url: URL) throws -> Set<String> {
    let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(
        type: .sqlite, at: url)
    let hashes = try #require(metadata[NSStoreModelVersionHashesKey] as? [String: Any])
    return Set(hashes.keys)
}

private func removeStore(at url: URL) throws {
    for suffix in ["", "-wal", "-shm"] {
        let file = URL(fileURLWithPath: url.path + suffix)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }
}

private func accountCount(in container: ModelContainer) throws -> Int {
    try ModelContext(container).fetchCount(FetchDescriptor<AccountRecord>())
}

@Suite("Opening the shared store")
struct StoreOpeningTests {
    @Test("An extension never creates the store the app has not made yet")
    func extensionDoesNotCreate() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }

        for role in [StoreContainer.Role.writer, .reader] {
            let opened = StoreContainer.open(at: store, role: role)
            #expect(opened.fallback == .noStoreYet)
        }
        #expect(!FileManager.default.fileExists(atPath: store.path))
    }

    @Test("The app creates it, and an extension then reads what the app wrote")
    func appCreatesExtensionReads() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedStore(at: store)

        let reader = StoreContainer.open(at: store, role: .reader)
        #expect(reader.fallback == nil)
        #expect(try accountCount(in: reader.container) == 1)
    }

    @Test("A store written before the migration plan opens under it, data intact")
    func planOpensOlderStore() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedStore(at: store)

        let opened = StoreContainer.open(at: store, role: .app)
        #expect(opened.fallback == nil)
        #expect(try accountCount(in: opened.container) == 1)
        let drafts = try ModelContext(opened.container).fetch(FetchDescriptor<DraftRecord>())
        #expect(drafts.map(\.text) == ["not sent yet"])
    }

    @Test("A file that cannot be read yet is left exactly as it is")
    func unreadableIsLeftAlone() throws {
        let (root, store) = try scratchStore()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: store.path)
            try? FileManager.default.removeItem(at: root)
        }
        // Plain bytes rather than a live database, whose own log could still
        // be landing in the file while the test reads it.
        let before = Data("a store that is there and cannot be read".utf8)
        try before.write(to: store)
        // What data protection does before the first unlock, as far as a
        // test can say it: the bytes are there and cannot be read.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: store.path)

        for role in [StoreContainer.Role.app, .writer, .reader] {
            #expect(StoreContainer.open(at: store, role: role).fallback == .unreadable)
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: store.path)
        #expect(try Data(contentsOf: store) == before)
    }

    /// The app must be able to tell a stand-in from the store: it has no
    /// accounts, and nothing may be deleted on its word.
    @Test("A container that stands in for the store says so, and why")
    func standInIsRecognised() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }

        let missing = StoreContainer.open(at: store, role: .writer).container
        #expect(StoreContainer.fallback(of: missing) == .noStoreYet)

        try seedNewerStore(at: store)
        let newer = StoreContainer.open(at: store, role: .app).container
        #expect(StoreContainer.fallback(of: newer) == .newerVersion)

        #expect(StoreContainer.fallback(of: StoreContainer.make(inMemory: true)) == nil)
        let fresh = StoreContainer.open(at: root.appending(path: "New.store"), role: .app)
        #expect(StoreContainer.fallback(of: fresh.container) == nil)
    }

    @Test("An extension that cannot open the store leaves it for the app")
    func extensionNeverRebuilds() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let garbage = Data("not a database at all".utf8)
        try garbage.write(to: store)

        #expect(StoreContainer.open(at: store, role: .writer).fallback == .unopenable)
        #expect(try Data(contentsOf: store) == garbage)
    }

    @Test("The app moves an unopenable store aside rather than deleting it")
    func appMovesAside() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let garbage = Data("not a database at all".utf8)
        try garbage.write(to: store)

        let opened = StoreContainer.open(at: store, role: .app)

        #expect(opened.fallback == nil)
        #expect(try accountCount(in: opened.container) == 0)
        let aside = StoreContainer.asideCopies(in: root)
        #expect(aside.count == 1)
        #expect(try aside.first.map { try Data(contentsOf: $0) } == garbage)
    }

    @Test("A second failure keeps the copy the first one moved aside")
    func secondFailureKeepsFirstCopy() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Data("the first store that would not open".utf8)
        let second = Data("the second store that would not open".utf8)

        try first.write(to: store)
        _ = StoreContainer.open(at: store, role: .app)
        try removeStore(at: store)
        try second.write(to: store)
        _ = StoreContainer.open(at: store, role: .app)

        let kept = try StoreContainer.asideCopies(in: root).map { try Data(contentsOf: $0) }
        #expect(Set(kept) == [first, second])
    }

    @Test("Only the newest few copies moved aside are kept")
    func asideCopiesAreBounded() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        for day in 0..<5 {
            try Data("store \(day)".utf8).write(to: store)
            try Data("log \(day)".utf8).write(to: URL(fileURLWithPath: store.path + "-wal"))
            #expect(
                StoreContainer.moveAside(store, now: start.addingTimeInterval(Double(day) * 86_400))
            )
        }

        let copies = StoreContainer.asideCopies(in: root)
        #expect(copies.count == StoreContainer.keptAsideCopies)
        let kept = try copies.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        #expect(kept == ["store 2", "store 3", "store 4"])
        // A copy goes with its log, and a pruned one takes its log along.
        let logs = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasSuffix("-wal") }
        #expect(logs.count == StoreContainer.keptAsideCopies)
    }

    @Test("Two failures in the same second each keep their own copy")
    func sameSecondDoesNotOverwrite() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        try Data("one".utf8).write(to: store)
        #expect(StoreContainer.moveAside(store, now: now))
        try Data("two".utf8).write(to: store)
        #expect(StoreContainer.moveAside(store, now: now))

        #expect(StoreContainer.asideCopies(in: root).count == 2)
    }

    @Test("A store that cannot be moved stays where it is, with its log")
    func failedMoveLeavesStoreInPlace() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("a store".utf8)
        let log = Data("its log".utf8)
        let logURL = URL(fileURLWithPath: store.path + "-wal")
        try bytes.write(to: store)
        try log.write(to: logURL)

        struct Refused: Error {}
        // The store moves and its log does not: the store has to come back.
        let moved = StoreContainer.moveAside(store) { from, to in
            if from.path.hasSuffix("-wal") { throw Refused() }
            try FileManager.default.moveItem(at: from, to: to)
        }

        #expect(!moved)
        #expect(try Data(contentsOf: store) == bytes)
        #expect(try Data(contentsOf: logURL) == log)
        #expect(StoreContainer.asideCopies(in: root).isEmpty)
    }

    @Test("A store a newer build wrote is left in place, and this run is in memory")
    func newerStoreIsLeftAlone() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedNewerStore(at: store)

        let opened = StoreContainer.open(at: store, role: .app)

        #expect(opened.fallback == .newerVersion)
        #expect(try accountCount(in: opened.container) == 0)
        #expect(StoreContainer.storedVersion(at: store) == Schema.Version(2, 0, 0))
        #expect(StoreContainer.asideCopies(in: root).isEmpty)
    }

    @Test(
        "A newer build that only added a model is not migrated backwards",
        arguments: ["2.0.0", "1.0.0"])
    func addedModelIsNotDropped(version: String) throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedStoreWithAddedModel(at: store, version: version)
        #expect(StoreContainer.writtenByNewerBuild(at: store))

        for role in [StoreContainer.Role.app, .reader] {
            let opened = StoreContainer.open(at: store, role: role)
            #expect(opened.fallback == .newerVersion)
        }
        #expect(try storedEntities(at: store).contains("FutureRecord"))
        #expect(StoreContainer.asideCopies(in: root).isEmpty)
    }

    @Test("A store this build wrote is not taken for a newer one")
    func ownStoreIsNotNewer() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedStore(at: store)
        #expect(!StoreContainer.writtenByNewerBuild(at: store))

        let opened = StoreContainer.open(at: store, role: .app)
        #expect(opened.fallback == nil)
        #expect(try accountCount(in: opened.container) == 1)

        // Written again under the migration plan, as the app writes it.
        #expect(!StoreContainer.writtenByNewerBuild(at: store))
    }

    @Test("A full disk is recognised however deep the error says it")
    func outOfSpaceIsRecognised() {
        let cocoa = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        let sqlite = NSError(domain: NSSQLiteErrorDomain, code: 13)
        let wrapped = NSError(
            domain: NSCocoaErrorDomain, code: 134_110,
            userInfo: [NSUnderlyingErrorKey: sqlite])
        let inUserInfo = NSError(
            domain: NSCocoaErrorDomain, code: 256, userInfo: [NSSQLiteErrorDomain: 13])
        let damaged = NSError(domain: NSSQLiteErrorDomain, code: 26)
        let migration = NSError(domain: NSCocoaErrorDomain, code: 134_140)

        for error in [cocoa, posix, sqlite, wrapped, inUserInfo] {
            #expect(StoreContainer.isOutOfSpace(error))
        }
        for error in [damaged, migration] {
            #expect(!StoreContainer.isOutOfSpace(error))
        }
    }

    @Test("Schema versions read from a store's metadata")
    func versionsParse() {
        #expect(StoreContainer.parseVersion("2.0.0") == Schema.Version(2, 0, 0))
        #expect(StoreContainer.parseVersion("1.2") == Schema.Version(1, 2, 0))
        #expect(StoreContainer.parseVersion("") == nil)
        #expect(StoreContainer.parseVersion("v2") == nil)
        #expect(StoreContainer.parseVersion(nil) == nil)
        #expect(StoreContainer.newestKnownVersion == AlohaSchemaV1.versionIdentifier)
    }

    @Test("A reader cannot write to the app's store")
    func readerIsReadOnly() throws {
        let (root, store) = try scratchStore()
        defer { try? FileManager.default.removeItem(at: root) }
        try seedStore(at: store)

        let reader = StoreContainer.open(at: store, role: .reader).container
        let context = ModelContext(reader)
        context.insert(DraftRecord(accountID: UUID(), text: "from a widget"))
        #expect(throws: (any Error).self) { try context.save() }
    }
}
