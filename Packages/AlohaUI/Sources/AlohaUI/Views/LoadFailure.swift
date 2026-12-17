// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation

/// What a failed load has to say for itself.
///
/// A cancelled request is not a failure: the screen went away, a refresh
/// replaced it, a search moved on. Shown, it read "Canceled." over a screen
/// that was fine; ignored, a screen with nothing loaded yet kept its skeleton
/// spinning forever. Each screen asks here, and on `nil` puts back the state
/// it had before the load started.
enum LoadFailure {
    /// The plain message for `error` — the server's, where it gave one — or
    /// nil when the request was only cancelled.
    static func message(for error: any Error) -> String? {
        if isCancellation(error) { return nil }
        return (error as? APIError)?.errorDescription ?? error.localizedDescription
    }

    /// Whether `error` only says the work was called off.
    static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? URLError { return error.code == .cancelled }
        guard let error = error as? APIError else { return false }
        switch error {
        case .cancelled: return true
        case .transport(let underlying): return underlying.code == .cancelled
        default: return false
        }
    }
}
