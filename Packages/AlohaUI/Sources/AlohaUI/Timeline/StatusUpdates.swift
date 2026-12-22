// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaStore
import Foundation
import SwiftUI

nonisolated extension Status {
    /// This post with a newer copy of it put in: in its place, or inside the
    /// boost that wraps it. Any other post is left as it is.
    func following(_ updated: Status) -> Status {
        if id == updated.id { return updated }
        guard reblog?.value.id == updated.id else { return self }
        var wrapper = self
        wrapper.reblog = Box(updated)
        return wrapper
    }
}

extension View {
    /// Runs `perform` for every post of this account that was changed — liked,
    /// muted, voted on, or put back because the server refused — so a screen
    /// holding its own copies of posts can follow. The timeline and the
    /// thread do the same (`TimelineStatusUpdate`).
    func onStatusUpdated(
        for session: AccountSession, perform: @escaping (Status) -> Void
    ) -> some View {
        modifier(StatusUpdateListener(accountID: session.id, perform: perform))
    }
}

/// Listens for as long as the view exists, also under a pushed screen, as
/// `onStatusesRemoved` does.
private struct StatusUpdateListener: ViewModifier {
    let accountID: UUID
    let perform: (Status) -> Void
    @State private var listener = Listener()

    func body(content: Content) -> some View {
        let _ = listener.update(accountID: accountID, perform: perform)
        content
    }

    @MainActor
    private final class Listener {
        private var accountID: UUID?
        private var perform: ((Status) -> Void)?
        private var subscription: NotificationSubscription?

        func update(accountID: UUID, perform: @escaping (Status) -> Void) {
            self.accountID = accountID
            self.perform = perform
            guard subscription == nil else { return }
            subscription = TimelineModel.observeStatusUpdates { [weak self] update in
                guard let self, update.accountID == self.accountID else { return }
                self.perform?(update.status)
            }
        }
    }
}
