// SPDX-License-Identifier: MIT

import Foundation
import Observation

/// How far the video on screen has played, as a fraction.
///
/// An object rather than `@State` of the screen around it: it moves several
/// times a second, and only a view that reads it is drawn again for it. Held
/// as state of the pager, each tick laid out every page, caption and button.
@MainActor
@Observable
final class PlaybackProgress {
    var fraction: Double = 0
}

/// The countdown of the story on screen, twenty steps a second, read by its
/// progress bar alone.
@MainActor
@Observable
final class StoryClock {
    private(set) var elapsed: Double = 0

    static let step: Double = 0.05

    func reset() { elapsed = 0 }

    func fraction(of duration: Double) -> Double {
        min(1, elapsed / max(0.1, duration))
    }

    /// Counts on from where it stands. True once `duration` is reached, false
    /// when cancelled before — which is how a held story stops: nothing runs
    /// while it is paused.
    func run(for duration: Double) async -> Bool {
        while elapsed < duration {
            do {
                try await Task.sleep(for: .seconds(Self.step))
            } catch {
                return false
            }
            elapsed += Self.step
        }
        return !Task.isCancelled
    }
}
