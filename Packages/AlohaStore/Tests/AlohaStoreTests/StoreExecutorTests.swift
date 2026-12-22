// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import SwiftData
import Synchronization
import Testing

@testable import AlohaStore

extension TimelineStore {
    fileprivate func isOnMainThread() -> Bool { Thread.isMainThread }
}
extension SupportStore {
    fileprivate func isOnMainThread() -> Bool { Thread.isMainThread }
}
extension AccountStore {
    fileprivate func isOnMainThread() -> Bool { Thread.isMainThread }
}

@Suite("Stores off the main thread")
@MainActor
struct StoreExecutorTests {
    private let container = StoreContainer.make(inMemory: true)

    private func status(_ id: String) -> Status {
        Status(
            id: id, createdAt: Date(timeIntervalSince1970: 1_700_000_000), content: "<p>\(id)</p>",
            account: Account(id: "1", username: "alice", acct: "alice@example.test"))
    }

    @Test("A store made and called on the main actor does its work elsewhere")
    func runsOffMain() async {
        let timelines = TimelineStore(modelContainer: container)
        let support = SupportStore(modelContainer: container)
        let accounts = AccountStore(modelContainer: container)
        #expect(await !timelines.isOnMainThread())
        #expect(await !support.isOnMainThread())
        #expect(await !accounts.isOnMainThread())
        // Still so once a call has come back to the main actor.
        #expect(await !timelines.isOnMainThread())
    }

    /// Views apply these in `onReceive`, which stops the app when it is
    /// called on any other thread. And a caller that awaited the write may
    /// count on the lists having heard.
    @Test("What the store announces arrives on the main thread, before the call returns")
    func announcesOnMain() async throws {
        let account = UUID()
        let heard = Mutex<[Bool]>([])
        let tokens = [TimelineStatusUpdate.notification, TimelineStatusRemoval.notification].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: nil) { note in
                let id =
                    (note.object as? TimelineStatusUpdate)?.accountID
                    ?? (note.object as? TimelineStatusRemoval)?.accountID
                guard id == account else { return }
                heard.withLock { $0.append(Thread.isMainThread) }
            }
        }
        defer { for token in tokens { NotificationCenter.default.removeObserver(token) } }
        let store = TimelineStore(modelContainer: container)

        try await store.updateStatus(accountID: account, status: status("1"))
        #expect(heard.withLock { $0 } == [true])
        try await store.deleteStatus(accountID: account, serverID: "1")
        #expect(heard.withLock { $0 } == [true, true])
    }

    @Test("Two stores writing the same file at once lose nothing")
    func concurrentWrites() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "StoreExecutorTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let opened = StoreContainer.open(at: directory.appending(path: "test.store"), role: .app)
        #expect(opened.fallback == nil)
        let timelines = TimelineStore(modelContainer: opened.container)
        let support = SupportStore(modelContainer: opened.container)
        let account = UUID()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<30 {
                let post = status("\(number)")
                group.addTask { try await timelines.upsert(status: post, accountID: account) }
                group.addTask {
                    try await timelines.write(
                        page: [post], accountID: account, timelineKey: "tag:\(number)",
                        direction: .cold, pageWasFull: false)
                }
                group.addTask {
                    _ = try await support.advanceMarker(
                        accountID: account, timeline: "list:\(number)", to: "\(number)")
                }
            }
            try await group.waitForAll()
        }

        let ids = (0..<30).map(String.init)
        #expect(try await timelines.statuses(accountID: account, ids: ids).count == 30)
        for number in ids {
            #expect(
                try await support.marker(accountID: account, timeline: "list:\(number)") == number)
        }
    }
}
