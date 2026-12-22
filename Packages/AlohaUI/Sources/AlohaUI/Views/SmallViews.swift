// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

/// Your drafts: a section of the Drafts tab on your own profile, and, opened
/// from a composer, a list to pick one from.
public struct DraftsView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    @State private var drafts: [DraftSnapshot] = []
    @State private var reopening: DraftSnapshot?
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Set when the list is opened from a composer: a chosen draft goes to
    /// it rather than to a composer of its own.
    private let onPick: ((DraftSnapshot) -> Void)?
    /// The draft the opening composer is itself writing, left out of the
    /// list: choosing it would only reopen what is already open.
    private let excluding: UUID?

    public init(session: AccountSession) {
        self.session = session
        self.onPick = nil
        self.excluding = nil
    }

    /// The list as a picker, for the composer's Drafts entry (docs/07 §5).
    init(
        session: AccountSession, excluding: UUID?,
        onPick: @escaping (DraftSnapshot) -> Void
    ) {
        self.session = session
        self.onPick = onPick
        self.excluding = excluding
    }

    private var shownDrafts: [DraftSnapshot] {
        guard let excluding else { return drafts }
        return drafts.filter { $0.id != excluding }
    }

    public var body: some View {
        if onPick == nil { profileSection } else { pickerList }
    }

    /// The drafts inside the profile's own scroll view: a stack, not a
    /// list, so it scrolls with the profile. Without a list's swipe, a
    /// draft is deleted from its context menu.
    private var profileSection: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let errorMessage {
                errorStrip(errorMessage)
            }
            ForEach(shownDrafts) { draft in
                Button {
                    Task { await reopen(draft) }
                } label: {
                    row(draft)
                        .padding(.vertical, AlohaMetrics.space2)
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    Text(
                        "Opens the draft in the composer", bundle: .module,
                        comment: "Drafts row hint")
                )
                .contextMenu { deleteButton(draft) }
                .accessibilityActions { deleteButton(draft) }
                Divider()
            }
            if shownDrafts.isEmpty && !isLoading && errorMessage == nil {
                ProfileSectionNote(
                    text: Text(
                        "A post you close without sending is saved here.",
                        bundle: .module, comment: "Drafts explanation"))
            } else if shownDrafts.isEmpty && isLoading {
                SkeletonListRow(text: 2)
            }
        }
        .task(id: DraftSync.shared.state(for: session.id).revision) { await load() }
        .sheet(item: $reopening, onDismiss: reload) { draft in
            ComposerView(session: session, draft: draft)
        }
    }

    private func deleteButton(_ draft: DraftSnapshot) -> some View {
        Button(role: .destructive) {
            Task { await delete([draft]) }
        } label: {
            Label {
                Text("Delete draft", bundle: .module, comment: "Drafts row action")
            } icon: {
                Image(systemName: "trash")
            }
        }
    }

    private var pickerList: some View {
        List {
            if let errorMessage {
                errorStrip(errorMessage)
            }

            ForEach(shownDrafts) { draft in
                Button {
                    Task { await reopen(draft) }
                } label: {
                    row(draft)
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    Text(
                        "Opens the draft in the composer", bundle: .module,
                        comment: "Drafts row hint"))
            }
            .onDelete { offsets in
                let shown = shownDrafts
                let targets = offsets.compactMap { shown.indices.contains($0) ? shown[$0] : nil }
                Task { await delete(targets) }
            }

            if shownDrafts.isEmpty && !isLoading && errorMessage == nil {
                ContentUnavailableView {
                    Text("No drafts", bundle: .module, comment: "Empty drafts")
                } description: {
                    Text(
                        "A post you close without sending is saved here.",
                        bundle: .module, comment: "Drafts explanation")
                }
            }
        }
        .alohaGround(palette)
        .overlay {
            if isLoading && shownDrafts.isEmpty {
                SkeletonListRow(text: 4)
            }
        }
        .navigationTitle(Text("Drafts", bundle: .module, comment: "Screen title"))
        // Read again whenever sync brought a draft in from another device
        // or took one away (docs/14 §7).
        .task(id: DraftSync.shared.state(for: session.id).revision) { await load() }
        .alohaRefreshable {
            if DraftSync.shared.isEnabled(for: session) {
                await DraftSync.shared.sync(session)
            }
            await load()
        }
        // Whatever the composer did — posted it, saved it again, kept it —
        // this list has to show what is now true.
        .sheet(item: $reopening, onDismiss: reload) { draft in
            ComposerView(session: session, draft: draft)
        }
    }

    private func reload() {
        Task { await load() }
    }

    private func row(_ draft: DraftSnapshot) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            Text(
                draft.text.isEmpty
                    ? String(
                        localized: "Empty draft", bundle: .module, comment: "Draft with no text")
                    : draft.text
            )
            .font(.subheadline)
            .lineLimit(3)

            if draft.isSyncConflictCopy {
                Label {
                    Text(
                        "Changed on two devices at once. This is the older version, kept so nothing is lost.",
                        bundle: .module,
                        comment: "Drafts row note on a copy draft sync kept after a conflict")
                } icon: {
                    Image(systemName: "doc.on.doc")
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryLabel)
            }

            if draft.attachmentsLeftOnOtherDevice > 0 {
                Label {
                    Text(
                        "^[\(draft.attachmentsLeftOnOtherDevice) attachment](inflect: true) stayed on the device this was written on.",
                        bundle: .module,
                        comment: "Drafts row note: media that could not sync with the draft")
                } icon: {
                    Image(systemName: AlohaSymbol.media)
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryLabel)
            }

            if let reason = draft.lastSendError {
                Label {
                    Text(reason)
                } icon: {
                    Image(systemName: AlohaSymbol.warning)
                }
                .font(.caption)
                .foregroundStyle(palette.destructive)
            }

            HStack(spacing: AlohaMetrics.space2) {
                Text(draft.updatedAt, format: .relative(presentation: .named))
                if draft.queuedForSend {
                    Label {
                        Text(
                            "Will post when you're online", bundle: .module,
                            comment: "Queued draft state")
                    } icon: {
                        Image(systemName: AlohaSymbol.offline)
                    }
                }
                if !draft.uploadedMediaIDs.isEmpty {
                    Label {
                        Text(
                            "^[\(draft.uploadedMediaIDs.count) attachment](inflect: true)",
                            bundle: .module, comment: "Draft attachment count")
                    } icon: {
                        Image(systemName: AlohaSymbol.media)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A queued draft comes off the queue while it is open, or the send queue
    /// could post it half-edited behind the composer's back. The composer
    /// still knows it was waiting, and asks when it closes. Posting it
    /// removes it.
    ///
    /// The draft is read again, and claimed while it is: this list may be
    /// older than the queue's last pass, and a post opened as it goes out —
    /// or after — would be posted a second time.
    private func reopen(_ draft: DraftSnapshot) async {
        guard SendQueue.claim(draft.id) else {
            errorMessage = SendQueue.isBeingSent
            return
        }
        defer { SendQueue.release(draft.id) }
        var opened = draft
        do {
            guard let current = try await session.supportStore.draft(id: draft.id) else {
                await load()
                return
            }
            opened = current
        } catch {
            // A store that cannot be read says nothing about the draft; what
            // the list has is still the person's text.
        }
        if opened.queuedForSend {
            var unqueued = opened
            unqueued.queuedForSend = false
            _ = try? await session.supportStore.saveDraft(unqueued)
        }
        if let onPick {
            onPick(opened)
        } else {
            reopening = opened
        }
    }

    private func errorStrip(_ message: String) -> some View {
        AlohaErrorStrip(message: message) {
            Task { await load() }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            drafts = try await session.supportStore.drafts(accountID: session.id)
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func delete(_ targets: [DraftSnapshot]) async {
        for draft in targets {
            do {
                try await session.supportStore.deleteDraft(id: draft.id)
                drafts.removeAll { $0.id == draft.id }
            } catch {
                errorMessage = String(
                    localized: "The draft could not be deleted. Please try again.", bundle: .module)
            }
        }
    }
}

/// One row per held sender, with their count and latest post — being asked
/// about each notification in turn is what makes a filtered inbox worse than an
/// unfiltered one (docs/05 §6).
public struct NotificationRequestsView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    @State private var requests: [NotificationRequest] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(session: AccountSession) {
        self.session = session
    }

    public var body: some View {
        List {
            if let errorMessage {
                errorStrip(errorMessage)
            }

            ForEach(requests) { request in
                VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                    AccountRow(
                        account: request.account, localHost: session.snapshot.instanceHost)

                    Text(
                        "^[\(request.notificationsCount) activity](inflect: true) held",
                        bundle: .module, comment: "Notification request count"
                    )
                    .font(.caption)
                    .foregroundStyle(palette.secondaryLabel)

                    HStack(spacing: AlohaMetrics.space3) {
                        Button {
                            Task { await accept(request) }
                        } label: {
                            Text(
                                "Show these", bundle: .module,
                                comment: "Notification request action")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            Task { await dismiss(request) }
                        } label: {
                            Text(
                                "Stop asking", bundle: .module,
                                comment: "Notification request action")
                        }
                        .controlSize(.small)
                    }
                }
            }

            if requests.isEmpty && !isLoading && errorMessage == nil {
                ContentUnavailableView {
                    Text("Nothing held", bundle: .module, comment: "Empty notification requests")
                } description: {
                    Text(
                        "Activities your policy holds back appear here, one row per sender.",
                        bundle: .module, comment: "Notification requests explanation")
                }
            }
        }
        .alohaGround(palette)
        .overlay {
            if isLoading && requests.isEmpty {
                SkeletonListRow(person: 4)
            }
        }
        .navigationTitle(Text("Filtered activities", bundle: .module, comment: "Screen title"))
        .toolbar {
            // A screenful decided at once: the server takes `id[]` and skips
            // an id that has gone stale, so one old row never loses the rest
            // (Mastodon 4.3's routes, and Aloha Social's).
            if requests.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            Task { await decideAll(accept: true) }
                        } label: {
                            Label {
                                Text(
                                    "Show all", bundle: .module,
                                    comment: "Notification requests bulk action")
                            } icon: {
                                Image(systemName: "checkmark.circle")
                            }
                        }
                        Button(role: .destructive) {
                            Task { await decideAll(accept: false) }
                        } label: {
                            Label {
                                Text(
                                    "Stop asking for all",
                                    bundle: .module, comment: "Notification requests bulk action")
                            } icon: {
                                Image(systemName: "xmark.circle")
                            }
                        }
                    } label: {
                        Label {
                            Text(
                                "All requests", bundle: .module,
                                comment: "Notification requests bulk menu")
                        } icon: {
                            Image(systemName: "checklist")
                        }
                    }
                }
            }
        }
        .task { await load() }
        .alohaRefreshable { await load() }
    }

    private func errorStrip(_ message: String) -> some View {
        AlohaErrorStrip(message: message) {
            Task { await load() }
        }
    }

    /// Every row leaves at once, and every one comes back if refused.
    private func decideAll(accept: Bool) async {
        let all = requests
        guard !all.isEmpty else { return }
        requests = []
        let ids = all.map(\.id)
        do {
            _ = try await session.client.send(
                accept
                    ? Endpoint.notificationInbox.acceptAll(ids)
                    : Endpoint.notificationInbox.dismissAll(ids))
            errorMessage = nil
        } catch {
            requests = all
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            requests = try await session.client.decode(
                LossyArray<NotificationRequest>.self,
                from: Endpoint.notifications.requests
            ).elements
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func accept(_ request: NotificationRequest) async {
        await decide(request) {
            _ = try await session.client.send(Endpoint.notifications.acceptRequest(request.id))
        }
    }

    private func dismiss(_ request: NotificationRequest) async {
        await decide(request) {
            _ = try await session.client.send(Endpoint.notifications.dismissRequest(request.id))
        }
    }

    /// The row leaves at once and comes back if the server refuses: a request
    /// that vanished on a failed answer was a request nobody ever saw again.
    private func decide(
        _ request: NotificationRequest, send: () async throws -> Void
    ) async {
        guard let index = requests.firstIndex(where: { $0.id == request.id }) else { return }
        requests.remove(at: index)
        do {
            try await send()
            errorMessage = nil
        } catch {
            if !requests.contains(where: { $0.id == request.id }) {
                requests.insert(request, at: min(index, requests.count))
            }
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Resolves `@alice@example.social` through the reading account's own server,
/// so the profile opens with that reader's relationship state.
public struct ResolvingProfileView: View {
    private let handle: String
    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var accountID: String?
    @State private var failed = false

    public init(
        handle: String, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.handle = handle
        self.session = session
        self.onAction = onAction
    }

    public var body: some View {
        Group {
            if let accountID {
                ProfileView(accountID: accountID, session: session, onAction: onAction)
            } else if failed {
                ContentUnavailableView {
                    Text(
                        "Couldn't find them", bundle: .module, comment: "Profile resolution failure"
                    )
                } description: {
                    Text(
                        "Your server couldn't look up @\(handle).",
                        bundle: .module, comment: "Profile resolution failure detail")
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await resolve() }
    }

    private func resolve() async {
        if let account = try? await session.client.decode(
            Account.self, from: Endpoint.accounts.lookup(acct: handle))
        {
            accountID = account.id
            return
        }
        // Falls through to a resolving search, which is what reaches an account
        // this server has not cached yet.
        if let results = try? await session.client.decode(
            SearchResults.self,
            from: Endpoint.search.search(handle, type: "accounts", resolve: true, limit: 1)),
            let account = results.accounts.first
        {
            accountID = account.id
            return
        }
        failed = true
    }
}
