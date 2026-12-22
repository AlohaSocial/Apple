// SPDX-License-Identifier: MIT

import Dispatch
import SwiftData

/// Runs a store's calls on a queue of its own.
///
/// `@ModelActor` gives an actor SwiftData's default executor, which runs each
/// call on the thread that made it. From main-actor code — a timeline
/// opening, a poll, a like — that is the main thread: up to five hundred
/// posts were read, decoded and written between two frames. Making the store
/// elsewhere does not help; who calls it is what counts.
///
/// So the stores conform to `ModelActor` by hand, with this in place of the
/// default. One serial queue per store, and the context is used on it alone.
final class StoreExecutor: SerialModelExecutor, @unchecked Sendable {
    // `@unchecked`: the context is not `Sendable`, and is only ever reached
    // through the actor whose calls this queue runs one at a time.
    let modelContext: ModelContext
    private let queue = DispatchSerialQueue(label: "social.aloha.app.store", qos: .userInitiated)

    init(_ container: ModelContainer) {
        modelContext = ModelContext(container)
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }

    func asUnownedSerialExecutor() -> UnownedSerialExecutor {
        UnownedSerialExecutor(ordinary: self)
    }

    func checkIsolated() {
        dispatchPrecondition(condition: .onQueue(queue))
    }
}
