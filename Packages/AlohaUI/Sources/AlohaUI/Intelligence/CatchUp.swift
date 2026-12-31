// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaIntelligence
import AlohaModels
import AlohaStore
import SwiftUI

/// When "Catch me up" is offered, and the record of one put away
/// (docs/10 §5).
///
/// Offered only where the on-device model is available, only above a marker
/// — Home's, or the notifications' — and only once enough has piled up above
/// it to be worth a summary. Putting it away, or getting one, is remembered for
/// that marker, so it comes back the next time the reader has been away, not
/// the next time the screen is drawn.
enum CatchUpOffer {
    enum Place: String, Sendable {
        case home, activity

        /// How much has to be waiting before a summary beats scrolling.
        var minimumUnread: Int {
            switch self {
            case .home: 15
            case .activity: 10
            }
        }
    }

    /// `isAvailable` is asked last, and only when everything else says yes:
    /// this is read on every redraw of Home, and the model's availability is
    /// the system's to answer.
    static func shouldOffer(
        unreadCount: @autoclosure () -> Int, place: Place,
        isAvailable: @autoclosure () -> Bool, markerID: String?, dismissedMarkerID: String?
    ) -> Bool {
        guard let markerID, markerID != dismissedMarkerID,
            unreadCount() >= place.minimumUnread
        else { return false }
        return isAvailable()
    }

    static func dismissedKey(accountID: UUID, place: Place) -> String {
        "aloha.catchUp.\(place.rawValue).\(accountID.uuidString)"
    }

    static func dismissedMarker(
        accountID: UUID, place: Place, defaults: UserDefaults = .standard
    ) -> String? {
        defaults.string(forKey: dismissedKey(accountID: accountID, place: place))
    }

    static func dismiss(
        markerID: String, accountID: UUID, place: Place, defaults: UserDefaults = .standard
    ) {
        defaults.set(markerID, forKey: dismissedKey(accountID: accountID, place: place))
    }
}

// MARK: - Home

extension TimelineModel {
    /// How many posts arrived above the visit's marker: on screen above the
    /// "caught up" divider, and waiting behind the new-posts pill. Zero with
    /// no marker, which is every feed but your own Home.
    var unreadSinceMarkerCount: Int {
        guard visitMarkerID != nil else { return 0 }
        return Self.statusCountAboveDivider(rows) + pendingNewCount
    }

    /// The posts above the visit's marker, newest first: the ones held behind
    /// the pill, then the ones on screen above the divider. The catch-up's
    /// input, before `CatchUpSelection` leaves out what it must.
    var postsSinceMarker: [Status] {
        guard visitMarkerID != nil else { return [] }
        let shown = Set(rows.map(\.id))
        let held = pendingRows.filter { !shown.contains($0.id) }.compactMap(\.status)
        return held + Self.statusesAboveDivider(rows)
    }

    /// Counted without building anything: this is read on every redraw of
    /// the timeline. Zero where there is no divider.
    nonisolated static func statusCountAboveDivider(_ rows: [TimelineRow]) -> Int {
        var count = 0
        for row in rows {
            switch row {
            case .caughtUpDivider: return count
            case .status: count += 1
            case .gap: continue
            }
        }
        return 0
    }

    nonisolated static func statusesAboveDivider(_ rows: [TimelineRow]) -> [Status] {
        guard
            let divider = rows.firstIndex(where: {
                if case .caughtUpDivider = $0 { return true }
                return false
            })
        else { return [] }
        return rows[..<divider].compactMap(\.status)
    }
}

extension View {
    /// The quiet "Catch me up" pill over your own Home, under the new-posts
    /// pill, and the summary it opens (docs/10 §5).
    func catchUpOffer(
        _ model: TimelineModel, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void
    ) -> some View {
        modifier(TimelineCatchUp(model: model, session: session, onAction: onAction))
    }
}

/// What a summary sheet is opened with: the items, and where each of their
/// references leads.
struct CatchUpRequest: Identifiable {
    let id = UUID()
    let kind: CatchUpKind
    let items: [CatchUpItem]
    /// The person each reference is about, for its link's label.
    let authors: [String: String]
    /// The marker it was offered for, put away once there is a summary.
    let markerID: String?
}

/// How asking for a summary ended.
enum CatchUpOutcome {
    case digest(CatchUpDigest)
    /// Every post is one a summary must leave out.
    case nothingToSummarize
    /// `canRetry` is false where asking again would only get the same answer:
    /// the model declined, or cannot take this much (docs/10 §3).
    case failed(message: String, canRetry: Bool)

    /// Whether the offer has been answered. A failure that may pass has not:
    /// the offer stays, so the summary can be asked for again.
    var settlesOffer: Bool {
        if case .failed(_, canRetry: true) = self { return false }
        return true
    }

    static func summarize(
        _ request: CatchUpRequest, with intelligence: any IntelligenceProviding
    ) async -> CatchUpOutcome {
        guard !request.items.isEmpty else { return .nothingToSummarize }
        do {
            return .digest(try await intelligence.catchUp(request.items, kind: request.kind))
        } catch {
            let canRetry =
                switch IntelligenceError.classify(error) {
                case .refused, .contextExceeded, .unavailable: false
                default: true
                }
            return .failed(
                message: IntelligenceMessages.summaryFailure(error)
                    ?? IntelligenceMessages.summaryFailure(IntelligenceError.failed) ?? "",
                canRetry: canRetry)
        }
    }
}

private struct TimelineCatchUp: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let model: TimelineModel
    let session: AccountSession
    let onAction: (StatusRowAction) -> Void

    @State private var dismissedMarkerID: String?
    @State private var request: CatchUpRequest?
    /// A post chosen in the sheet, opened once the sheet has gone.
    @State private var opening: Status?

    private var isOffered: Bool {
        model.key.mode == .home && model.key.source == .home
            && CatchUpOffer.shouldOffer(
                unreadCount: model.unreadSinceMarkerCount, place: .home,
                isAvailable: environment.intelligence.availability.isAvailable,
                markerID: model.visitMarkerID, dismissedMarkerID: dismissedMarkerID)
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if isOffered {
                    CatchUpPill(onOpen: open) { dismiss(model.visitMarkerID) }
                        // Below the new-posts pill when there is one.
                        .padding(.top, model.pendingNewCount > 0 ? 48 : AlohaMetrics.space2)
                        .transition(
                            reduceMotion
                                ? AnyTransition.opacity
                                : .opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isOffered)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.2), value: model.pendingNewCount > 0
            )
            // The marker itself arrives after the first frame, from the
            // store or the server, so this is read well before it matters.
            .task(id: session.id) {
                dismissedMarkerID = CatchUpOffer.dismissedMarker(
                    accountID: session.id, place: .home)
            }
            .sheet(item: $request, onDismiss: openChosen) { request in
                CatchUpSheet(
                    request: request, intelligence: environment.intelligence,
                    onSettled: { dismiss(request.markerID) }
                ) { reference in
                    opening = model.postsSinceMarker.first { $0.id == reference }
                }
            }
    }

    /// The post a link in the sheet chose, once the sheet has gone.
    private func openChosen() {
        guard let status = opening else { return }
        opening = nil
        onAction(.open(status))
    }

    private func open() {
        let posts = model.postsSinceMarker.filter { model.filterWarning(for: $0) == nil }
        let items = CatchUpSelection.items(
            fromNewestFirst: posts, excludingAuthorID: session.snapshot.serverAccountID)
        let authors = Dictionary(
            items.map { ($0.reference, $0.author) }, uniquingKeysWith: { first, _ in first })
        request = CatchUpRequest(
            kind: .timeline, items: items, authors: authors, markerID: model.visitMarkerID)
    }

    private func dismiss(_ marker: String?) {
        guard let marker else { return }
        CatchUpOffer.dismiss(markerID: marker, accountID: session.id, place: .home)
        dismissedMarkerID = marker
    }
}

/// Small and quiet: glass without a tint, a muted sparkle, and a close
/// button beside it.
private struct CatchUpPill: View {
    @Environment(\.alohaPalette) private var palette

    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                Label {
                    Text("Catch me up", bundle: .module, comment: "Offer to summarize missed posts")
                } icon: {
                    Image(systemName: AlohaSymbol.sparkles)
                        .foregroundStyle(palette.accent)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.secondaryLabel)
                .padding(.leading, AlohaMetrics.space3)
                .padding(.trailing, AlohaMetrics.space1)
                .padding(.vertical, AlohaMetrics.space2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(
                Text(
                    "Summarizes the posts since you last read, on this device",
                    bundle: .module, comment: "Catch me up accessibility hint")
            )
            .accessibilityIdentifier("catchUpPill")

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryLabel)
                    .padding(.horizontal, AlohaMetrics.space2)
                    .padding(.vertical, AlohaMetrics.space2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text("Not now", bundle: .module, comment: "Dismiss the catch me up offer"))
        }
        .padding(.trailing, AlohaMetrics.space1)
        .alohaGlassEffect(.regular.interactive(), in: Capsule())
    }
}

// MARK: - Activities

/// One activity as the catch-up's input, and what its link opens.
struct ActivityCatchUpEntry {
    enum Target {
        case status(Status)
        case account(Account)
    }

    let item: CatchUpItem
    let target: Target
    /// Who did it, for the link's label: the first of them.
    let person: String
}

enum ActivityCatchUpInput {
    /// The activities, newest first as the list holds them, as items oldest
    /// first. A mention in a direct message is left out entirely; a post
    /// behind a content warning or with sensitive media is named without its
    /// words (`CatchUpSelection.admits`).
    static func entries(flat notifications: [MastodonNotification]) -> [ActivityCatchUpEntry] {
        let parser = StatusHTMLParser()
        return notifications.reversed().compactMap { notification in
            entry(
                reference: notification.id, kind: notification.type,
                people: [notification.account], count: 1, status: notification.status,
                parser: parser)
        }
    }

    static func entries(
        groups: [NotificationGroup], accounts: [String: Account], statuses: [String: Status]
    ) -> [ActivityCatchUpEntry] {
        let parser = StatusHTMLParser()
        return groups.reversed().compactMap { group in
            entry(
                reference: group.id, kind: group.type,
                people: group.sampleAccountIDs.compactMap { accounts[$0] },
                count: group.notificationsCount,
                status: group.statusID.flatMap { statuses[$0] }, parser: parser)
        }
    }

    private static func entry(
        reference: String, kind: NotificationKind, people: [Account], count: Int,
        status: Status?, parser: StatusHTMLParser
    ) -> ActivityCatchUpEntry? {
        guard let first = people.first, let action = phrase(kind) else { return nil }
        if let status, status.displayed.visibility == .direct || status.visibility == .direct {
            return nil
        }
        let others = max(count, people.count) - 1
        let who =
            others > 0
            ? "\(first.bestDisplayName) and \(others) other\(others == 1 ? "" : "s")"
            : first.bestDisplayName
        var text = action
        if let status, CatchUpSelection.admits(status) {
            let words = CatchUpSelection.plain(parser.plainText(status.displayed.content))
            if !words.isEmpty { text += ": \(words)" }
        }
        let target: ActivityCatchUpEntry.Target = status.map { .status($0) } ?? .account(first)
        return ActivityCatchUpEntry(
            item: CatchUpItem(reference: reference, author: who, text: text), target: target,
            person: first.bestDisplayName)
    }

    /// What happened, in the model's language: this is its input, never
    /// shown. Kinds a summary has nothing to say about are left out.
    static func phrase(_ kind: NotificationKind) -> String? {
        switch kind {
        case .mention: "mentioned you"
        case .reblog: "boosted your post"
        case .favourite: "favorited your post"
        case .follow: "followed you"
        case .followRequest: "asked to follow you"
        case .poll: "a poll ended"
        case .status: "posted"
        case .update: "edited a post"
        case .storyReaction: "reacted to your story"
        case .storyComment: "answered your story"
        case .tagged: "tagged you in a photo"
        default: nil
        }
    }
}

/// The digest's offer at the top of Activities: a row, not a pill, because
/// the list there is short and starts with what is new anyway.
struct ActivityCatchUpRow: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(AppEnvironment.self) private var environment

    let session: AccountSession
    let unreadCount: Int
    let markerID: String?
    /// Built only when asked: it reads every waiting activity's words.
    let entries: () -> [ActivityCatchUpEntry]
    let onAction: (StatusRowAction) -> Void

    @State private var dismissedMarkerID: String?
    @State private var request: CatchUpRequest?
    @State private var targets: [String: ActivityCatchUpEntry.Target] = [:]
    @State private var opening: ActivityCatchUpEntry.Target?

    init(
        session: AccountSession, unreadCount: Int, markerID: String?,
        entries: @escaping () -> [ActivityCatchUpEntry],
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.session = session
        self.unreadCount = unreadCount
        self.markerID = markerID
        self.entries = entries
        self.onAction = onAction
        // Read before the first frame, so a row put away does not flash.
        _dismissedMarkerID = State(
            initialValue: CatchUpOffer.dismissedMarker(accountID: session.id, place: .activity))
    }

    private var isOffered: Bool {
        CatchUpOffer.shouldOffer(
            unreadCount: unreadCount, place: .activity,
            isAvailable: environment.intelligence.availability.isAvailable,
            markerID: markerID, dismissedMarkerID: dismissedMarkerID)
    }

    /// Kept while its sheet is open: the row is put away once the summary is
    /// there, and a sheet hangs off a view that is still there.
    var body: some View {
        if isOffered || request != nil {
            row
                .sheet(item: $request, onDismiss: openChosen) { request in
                    CatchUpSheet(
                        request: request, intelligence: environment.intelligence,
                        onSettled: { dismiss(request.markerID) }
                    ) { reference in
                        opening = targets[reference]
                    }
                }
        }
    }

    private var row: some View {
        HStack(spacing: AlohaMetrics.space2) {
            Button(action: open) {
                HStack(spacing: AlohaMetrics.space2) {
                    Image(systemName: AlohaSymbol.sparkles)
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                    Text(
                        "Catch me up", bundle: .module,
                        comment: "Offer to summarize missed activities"
                    )
                    .font(.footnote.weight(.medium))
                    Text(
                        "^[\(unreadCount) new activity](inflect: true)",
                        bundle: .module, comment: "How many activities are new"
                    )
                    .font(.caption)
                    .foregroundStyle(palette.tertiaryLabel)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(palette.secondaryLabel)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("activityCatchUp")

            Button {
                dismiss(markerID)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.tertiaryLabel)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text("Not now", bundle: .module, comment: "Dismiss the catch me up offer"))
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 8))
    }

    /// What a link in the sheet chose, once the sheet has gone.
    private func openChosen() {
        guard let target = opening else { return }
        opening = nil
        switch target {
        case .status(let status): onAction(.open(status))
        case .account(let account): onAction(.openProfile(account))
        }
    }

    private func open() {
        let found = entries()
        targets = Dictionary(
            found.map { ($0.item.reference, $0.target) }, uniquingKeysWith: { first, _ in first })
        let authors = Dictionary(
            found.map { ($0.item.reference, $0.person) }, uniquingKeysWith: { first, _ in first })
        request = CatchUpRequest(
            kind: .activity, items: found.map(\.item), authors: authors, markerID: markerID)
    }

    private func dismiss(_ markerID: String?) {
        guard let markerID else { return }
        CatchUpOffer.dismiss(markerID: markerID, accountID: session.id, place: .activity)
        dismissedMarkerID = markerID
    }
}

// MARK: - The summary

/// The catch-up itself: a few points, in the order things happened, each
/// with links to what it is about. Labelled as generated, never cached,
/// never shown inline (docs/10 §5).
struct CatchUpSheet: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let request: CatchUpRequest
    let intelligence: any IntelligenceProviding
    /// There is a summary, or nothing to write one from: the offer is done.
    let onSettled: () -> Void
    /// A link chosen: the reference it points at. The sheet closes itself.
    let onOpen: (String) -> Void

    /// Nil while the summary is being written.
    @State private var outcome: CatchUpOutcome?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                    Label {
                        Text("Generated summary", bundle: .module, comment: "Summary label")
                    } icon: {
                        Image(systemName: AlohaSymbol.sparkles)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.accent)

                    switch outcome {
                    case nil:
                        ProgressView()
                    case .failed(let message, canRetry: true):
                        AlohaErrorStrip(message: message) {
                            Task { await run() }
                        }
                    case .failed(let message, canRetry: false):
                        AlohaErrorStrip(message: message)
                    case .nothingToSummarize:
                        Text(
                            "There's nothing here to summarize.", bundle: .module,
                            comment: "Catch-up with no posts it may summarize"
                        )
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryLabel)
                    case .digest(let digest):
                        ForEach(digest.points) { point in
                            pointView(point)
                        }
                        footnote(digest)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AlohaMetrics.space4)
            }
            .navigationTitle(Text("Catch me up", bundle: .module, comment: "Catch-up sheet title"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done", bundle: .module, comment: "Catch-up sheet action")
                    }
                }
            }
            .task { await run() }
        }
        .presentationDetents([.medium, .large])
    }

    private func pointView(_ point: CatchUpDigest.Point) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space2) {
                Text(verbatim: "•")
                    .foregroundStyle(palette.tertiaryLabel)
                    .accessibilityHidden(true)
                Text(verbatim: point.text)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !point.references.isEmpty {
                // Small links under the point, one per post, named for its
                // author; the same author twice is numbered.
                FlowLayout(spacing: AlohaMetrics.space2) {
                    ForEach(Array(links(for: point).enumerated()), id: \.offset) { _, link in
                        Button {
                            onOpen(link.reference)
                            dismiss()
                        } label: {
                            Text(verbatim: link.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(
                            Text(
                                "Open what \(link.label) posted", bundle: .module,
                                comment: "Catch-up link to a post, named for its author"))
                    }
                }
                .padding(.leading, AlohaMetrics.space4)
            }
        }
    }

    private func links(for point: CatchUpDigest.Point) -> [(reference: String, label: String)] {
        let names = point.references.map { request.authors[$0] ?? "" }
        var seen: [String: Int] = [:]
        return zip(point.references, names).map { reference, name in
            let repeats = names.filter { $0 == name }.count > 1
            seen[name, default: 0] += 1
            let label = repeats ? "\(name) \(seen[name] ?? 1)" : name
            return (reference, label)
        }
    }

    private func footnote(_ digest: CatchUpDigest) -> some View {
        Group {
            switch request.kind {
            case .timeline:
                Text(
                    "Written on this device from ^[\(digest.coveredCount) post](inflect: true) since you last read. Posts with a content warning, sensitive media or private mentions are left out.",
                    bundle: .module, comment: "Catch-up sheet footnote for Home")
            case .activity:
                Text(
                    "Written on this device from ^[\(digest.coveredCount) activity](inflect: true) since you last looked. Private mentions are left out.",
                    bundle: .module, comment: "Catch-up sheet footnote for Activities")
            }
        }
        .font(.caption)
        .foregroundStyle(palette.tertiaryLabel)
        .padding(.top, AlohaMetrics.space2)
    }

    private func run() async {
        outcome = nil
        let ended = await CatchUpOutcome.summarize(request, with: intelligence)
        // Closed while it was being written: the offer stays.
        guard !Task.isCancelled else { return }
        outcome = ended
        if ended.settlesOffer { onSettled() }
    }
}
