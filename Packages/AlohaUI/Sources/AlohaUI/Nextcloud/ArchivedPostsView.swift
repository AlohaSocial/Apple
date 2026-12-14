// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

/// Your archived posts: off the profile and out of every timeline, but not
/// deleted and never federated as gone (Pixelfed's notion). Unarchive puts
/// one back. A section of the Drafts tab on your own profile.
public struct ArchivedPostsView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var statuses: [Status] = []
    @State private var next: URL?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var loadID = UUID()
    @State private var restoring: Set<String> = []

    public init(session: AccountSession, onAction: @escaping (StatusRowAction) -> Void) {
        self.session = session
        self.onAction = onAction
    }

    /// The selected post (`statusListNavigation`).
    @State private var selectedID: String?

    /// A stack in the profile's own scroll view rather than a list, so it
    /// draws its own selection, and unarchiving is a button under the post
    /// instead of a swipe.
    public var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let errorMessage {
                errorRow(errorMessage)
            }

            ForEach(statuses) { status in
                StatusRow(
                    status: status,
                    policy: session.settings.sensitiveMediaPolicy,
                    localHost: session.snapshot.instanceHost,
                    isOwn: true,
                    showsCounts: session.settings.showPopularityCounts,
                    onAction: onAction
                )
                .statusListRow(status.id, ground: nil)
                .statusRowInteractions(status, session: session, onAction: onAction)
                unarchiveButton(status)
                    .onAppear {
                        if status.id == statuses.last?.id { Task { await loadMore() } }
                    }
                Divider()
            }

            if (isLoading && !statuses.isEmpty) || !restoring.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }

            if statuses.isEmpty && !isLoading && restoring.isEmpty && errorMessage == nil {
                ProfileSectionNote(
                    text: Text(
                        "Archiving takes a post off your profile without deleting it. Find it here to bring it back.",
                        bundle: .module, comment: "Archived posts explanation"))
            } else if statuses.isEmpty && isLoading {
                SkeletonListRow(person: 2)
            }
        }
        .statusListNavigation(
            selection: $selectedID, ids: statuses.map(\.id),
            status: { id in statuses.first { $0.id == id } }, onAction: onAction,
            refresh: { await load() }, isNativeList: false
        )
        .task { await load() }
        .onStatusesRemoved(for: session) { removal in
            statuses.removeAll { removal.removes($0) }
        }
    }

    private func unarchiveButton(_ status: Status) -> some View {
        Button {
            Task { await unarchive(status) }
        } label: {
            Label {
                Text("Unarchive", bundle: .module, comment: "Archived posts action")
            } icon: {
                Image(systemName: "tray.and.arrow.up")
            }
            .font(.footnote.weight(.medium))
        }
        .buttonStyle(.bordered)
        .tint(palette.accent)
        .disabled(isLoading || restoring.contains(status.id))
        .padding(.bottom, AlohaMetrics.space2)
    }

    private func errorRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Label(message, systemImage: AlohaSymbol.warning)
                .font(.footnote)
                .foregroundStyle(palette.destructive)
            Button {
                Task { await load() }
            } label: {
                Text("Retry", bundle: .module, comment: "Archived posts retry action")
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isLoading || !restoring.isEmpty)
        }
        .padding(.vertical, AlohaMetrics.space2)
    }

    private func load() async {
        guard restoring.isEmpty else { return }
        let request = UUID()
        loadID = request
        isLoading = true
        errorMessage = nil
        defer { if loadID == request { isLoading = false } }
        do {
            let page = try await session.client.page(
                LossyArray<Status>.self, from: Endpoint.statusExtras.archived(), limit: 20)
            guard !Task.isCancelled, loadID == request else { return }
            statuses = page.value.elements.map(marked)
            next = page.mayHaveMore ? page.link.next : nil
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, loadID == request else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Archived posts could not be loaded. Please try again.",
                    bundle: .module)
        }
    }

    private func loadMore() async {
        guard let next, !isLoading, restoring.isEmpty else { return }
        let request = loadID
        isLoading = true
        defer { if loadID == request { isLoading = false } }
        do {
            let page = try await session.client.page(
                LossyArray<Status>.self, following: next, limit: 20)
            guard !Task.isCancelled, loadID == request else { return }
            let known = Set(statuses.map(\.id))
            statuses += page.value.elements.filter { !known.contains($0.id) }.map(marked)
            self.next = page.mayHaveMore ? page.link.next : nil
            errorMessage = nil
        } catch {
            // The cursor is left where it was, so the next scroll tries again.
            guard !Task.isCancelled, loadID == request else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "More archived posts could not be loaded. Please try again.",
                    bundle: .module)
        }
    }

    /// The list route does not say so on each row; this screen knows.
    private func marked(_ status: Status) -> Status {
        var copy = status
        copy.archived = true
        return copy
    }

    private func unarchive(_ status: Status) async {
        guard !isLoading, let index = statuses.firstIndex(where: { $0.id == status.id }),
            restoring.insert(status.id).inserted
        else { return }
        defer { restoring.remove(status.id) }
        errorMessage = nil
        statuses.removeAll { $0.id == status.id }
        do {
            _ = try await session.client.send(Endpoint.statusExtras.unarchive(status.displayed.id))
            var updated = status.displayed
            updated.archived = false
            try? await session.timelineStore.updateStatus(accountID: session.id, status: updated)
            errorMessage = nil
        } catch {
            if !statuses.contains(where: { $0.id == status.id }) {
                statuses.insert(status, at: min(index, statuses.count))
            }
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "The post could not be restored. Please try again.", bundle: .module)
        }
    }
}
