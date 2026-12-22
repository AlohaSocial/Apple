// SPDX-License-Identifier: MIT

import Foundation

/// The composers on screen now, so the app can save what each one holds
/// when it is about to quit.
///
/// A composer saves its draft when it goes, but on the Mac ⌘Q does not wait
/// for it: the save runs in a task, and the process can be gone before the
/// task does. The Mac app asks for the drafts to be saved before it lets the
/// quit go ahead (`saveAll(within:)`).
@MainActor
public enum OpenComposers {
    private struct Entry {
        weak var model: ComposerModel?
    }

    private static var entries: [Entry] = []

    /// A composer is on screen with this model, as it appears and again
    /// after a full-screen cover such as the camera has taken it away.
    static func note(_ model: ComposerModel) {
        entries.removeAll { $0.model == nil || $0.model === model }
        entries.append(Entry(model: model))
    }

    /// The composer has gone — closed, posted, or switched to another
    /// draft — and saved on its way out; it has nothing left to save.
    static func forget(_ model: ComposerModel) {
        entries.removeAll { $0.model == nil || $0.model === model }
    }

    static var models: [ComposerModel] { entries.compactMap(\.model) }

    /// Whether a composer on screen holds this draft, whose words are then
    /// still the person's to change: the send queue leaves it alone.
    static func holds(_ draftID: UUID) -> Bool {
        models.contains { $0.draftID == draftID }
    }

    /// Whether there is any composer whose draft quitting could lose.
    public static var isEmpty: Bool { models.isEmpty }

    /// Saves every open composer's draft, waiting at most `limit`: quitting
    /// must not hang on a store that does not answer. Each is saved under
    /// its own draft id, so a save made before replaces this one rather than
    /// adding a second copy, and a post that went out saves nothing.
    public static func saveAll(within limit: Duration) async {
        await save(models, within: limit)
    }

    static func save(_ models: [ComposerModel], within limit: Duration) async {
        guard !models.isEmpty else { return }
        let gate = OneShot()
        await withCheckedContinuation { continuation in
            gate.continuation = continuation
            Task { @MainActor in
                for model in models { await model.preserveDraft() }
                gate.open()
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                gate.open()
            }
        }
    }

    /// Lets the wait end once: the saves finishing, or the time running out.
    private final class OneShot {
        var continuation: CheckedContinuation<Void, Never>?

        func open() {
            continuation?.resume()
            continuation = nil
        }
    }
}

/// Work that should finish even if the app is on its way to the background:
/// the system is asked to let the process run until it is done or until it
/// says time is up, whichever comes first. iOS can suspend an app the moment
/// its last scene leaves the screen, and a draft half-saved then is lost.
/// The Mac suspends no app that way; quitting is the delegate's to hold up.
enum ExpiringActivity {
    @MainActor
    static func run(_ reason: String, _ work: @escaping @MainActor @Sendable () async -> Void) {
        #if os(macOS)
            Task { @MainActor in await work() }
        #else
            let done = DispatchSemaphore(value: 0)
            // The block runs on a queue of the system's own, and the process
            // may be suspended as soon as it returns: it waits for the work,
            // or for the system's word that the time is up.
            ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
                if expired {
                    done.signal()
                } else {
                    _ = done.wait(timeout: .now() + 25)
                }
            }
            Task { @MainActor in
                await work()
                done.signal()
            }
        #endif
    }
}
