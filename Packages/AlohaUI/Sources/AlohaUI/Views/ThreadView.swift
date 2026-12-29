// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

public struct ThreadView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// Set where this thread is the whole of a window of its own.
    @Environment(\.titlesWindowByAuthor) private var titlesWindowByAuthor
    @State private var isShowingSummary = false
    /// The opened photo post's own colours, found in what the app already
    /// holds (`PhotoTintSource`), for the page's wash.
    @State private var photoColours: PhotoColours?
    /// The wash worked out from those colours, kept rather than recomputed
    /// for every row that asks for its ground (`rowGround`).
    @State private var tint: PhotoTint?

    private let statusID: String
    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var focused: Status?
    /// The selected post (`statusListNavigation`).
    @State private var selectedID: String?
    /// Whether the screen is showing, rather than under one pushed over it.
    @State private var isOnScreen = false
    /// The post being read went while another screen covered this one.
    @State private var focusedWasRemoved = false
    @State private var ancestors: [Status] = []
    @State private var descendants: [Status] = []
    /// The replies' shape — depth, branches, folds — worked out whenever the
    /// replies change rather than in the body (`ThreadLayout`).
    @State private var layout = ThreadLayout()
    /// How many posts the author's own run through this conversation has —
    /// worked out with the replies' shape, not in the body (`SelfThread`).
    @State private var selfThreadLength = 0
    /// Folds the reader opened, this visit.
    @State private var expandedFolds: Set<String> = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Hidden replies the reader chose to look at anyway, this visit.
    @State private var revealedHidden: Set<String> = []
    /// The reader's filters, in the thread context. What a hide filter
    /// matched is left out of the conversation around the post; the post
    /// itself was asked for by name and stays, behind its warning if it has
    /// one.
    @State private var verdicts = FilterVerdicts(context: .thread)

    public init(
        statusID: String, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.statusID = statusID
        self.session = session
        self.onAction = onAction
    }

    public var body: some View {
        ScrollViewReader { proxy in
            SelectableList(selection: $selectedID) {
                if !ancestors.isEmpty {
                    Section {
                        ForEach(ancestors) { status in
                            row(status, isFocused: false)
                        }
                    }
                }

                if let focused {
                    Section {
                        row(focused, isFocused: true)
                            .id("focused")
                            .listRowSeparator(.hidden)
                        PostDetailFooter(
                            status: focused, session: session,
                            onAction: onAction,
                            onOpenProfile: { account in
                                onAction(.openProfile(account))
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(rowGround)
                        .listRowSeparator(.hidden)
                        if selfThreadLength >= SelfThread.minimumLength {
                            readAsArticleRow
                        }
                    }
                }

                if !descendants.isEmpty, layout.count == descendants.count {
                    Section {
                        ForEach(layout.rows(expanded: expandedFolds)) { entry in
                            replyRow(entry)
                        }
                    }
                }

                if isLoading {
                    SkeletonListRow(person: 3)
                        .listRowBackground(rowGround)
                        .listRowSeparator(.hidden)
                }

                if let errorMessage {
                    errorStrip(errorMessage)
                }
            }
            .listStyle(.plain)
            .statusListNavigation(
                selection: $selectedID, ids: navigableIDs,
                status: { id in navigableStatus(id) }, onAction: onAction,
                open: { id in
                    // The post being read is already open.
                    guard id != focused?.id, let status = navigableStatus(id) else { return }
                    onAction(.open(status))
                },
                refresh: { _ = await load() }
            )
            .photoTintGround(tint, palette: palette)
            .loadsPhotoColours(of: tintAttachment, into: $photoColours, accountID: session.id)
            .onChange(of: tintInputs, initial: true) { tint = makeTint() }
            .environment(\.filterVerdicts, verdicts)
            .navigationTitle(windowTitle)
            #if os(macOS)
                .navigationSubtitle(windowSubtitle)
            #endif
            #if os(macOS) || os(iOS)
                // A reply where the thread ends: one line to write in,
                // pinned above the keyboard, sent without a sheet or a
                // window opening over what is being answered. It answers the
                // opened post. The button beside it opens the full composer
                // with what was written, for anything more than words.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let focused {
                        QuickPostField(session: session, replyTo: focused) { draft in
                            onAction(.reply(focused, draft: draft))
                        } onPosted: { _ in
                            Task { _ = await load() }
                        }
                        .padding(.horizontal, AlohaMetrics.space3)
                        .padding(.vertical, AlohaMetrics.space2)
                        .frame(maxWidth: ReadingMeasure.width)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                    }
                }
            #endif
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .task {
                let filling = await load()
                // The focused status lands in a stable position with its
                // ancestors already laid out above it — no jump.
                if !ancestors.isEmpty { proxy.scrollTo("focused", anchor: .top) }
                await refill(after: filling)
            }
            .alohaRefreshable { await load() }
            .toolbar {
                // The bar is the system's own material and draws its own
                // controls; asking for a second layer of glass inside it is
                // exactly the nesting the platform warns against. The post's
                // link is shared from the action row under it, the way every
                // app a reader already uses does it, so the bar carries only
                // the one action the page itself has.
                // A long post, or a link to read, opens in the reader from
                // here as well as from its menu: an opened post is where a
                // long read is most likely to start.
                if let focused, ReadingTime.suitsReader(focused) {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            onAction(.read(focused))
                        } label: {
                            Label {
                                Text("Reader view", bundle: .module, comment: "Thread action")
                            } icon: {
                                Image(systemName: "doc.plaintext")
                            }
                        }
                    }
                }
                if canSummarise {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isShowingSummary = true
                        } label: {
                            Label {
                                Text("Summarize thread", bundle: .module, comment: "Thread action")
                            } icon: {
                                Image(systemName: AlohaSymbol.sparkles)
                            }
                        }
                    }
                }
            }
            .sheet(isPresented: $isShowingSummary) {
                SummarySheet(passages: passages, intelligence: environment.intelligence)
            }
            .onReceive(
                NotificationCenter.default.publisher(for: StatusActions.replyVisibilityChanged)
            ) { note in
                guard let reply = note.object as? Status,
                    let index = descendants.firstIndex(where: { $0.id == reply.id })
                else { return }
                // The same post in the same place: the shape is unchanged.
                descendants[index] = reply
                if reply.isHiddenByAuthor { revealedHidden.remove(reply.id) }
            }
            // The post being read keeps up with what has just happened to it:
            // a favourite, a boost, a bookmark, an edit, a vote. The actions
            // under an opened post write to the store, and without this the
            // counts beside their glyphs — and the filled heart itself —
            // stayed as they were when the screen loaded.
            .onReceive(
                NotificationCenter.default.publisher(for: TimelineStatusUpdate.notification)
            ) { note in
                guard let update = note.object as? TimelineStatusUpdate,
                    update.accountID == session.id
                else { return }
                apply(update.status)
            }
            .onStatusesRemoved(for: session) { removal in
                // The post being read, deleted or its author blocked, takes
                // the screen with it; anything else in the conversation
                // just leaves it.
                if let focused, removal.removes(focused) {
                    // Under a pushed screen — the author's profile, where the
                    // block was made — closing now would close that too. It
                    // waits for the way back.
                    if isOnScreen { dismiss() } else { focusedWasRemoved = true }
                    return
                }
                withAnimation {
                    ancestors.removeAll { removal.removes($0) }
                    setDescendants(descendants.filter { !removal.removes($0) })
                }
            }
            .onAppear {
                isOnScreen = true
                if focusedWasRemoved { dismiss() }
            }
            .onDisappear { isOnScreen = false }
        }
    }

    /// Puts a newer copy of one post where this screen holds it — the focused
    /// post, the ancestors above it, or the replies below — keeping a boost's
    /// wrapper around the post it boosts.
    private func apply(_ updated: Status) {
        if let current = focused,
            current.id == updated.id || current.reblog?.value.id == updated.id
        {
            var next = current
            if next.id == updated.id {
                next = updated
            } else {
                next.reblog = Box(updated)
            }
            focused = next
        }
        ancestors = Self.replacing(updated, in: ancestors)
        descendants = Self.replacing(updated, in: descendants)
    }

    private static func replacing(_ updated: Status, in statuses: [Status]) -> [Status] {
        statuses.map { status in
            if status.id == updated.id { return updated }
            guard status.reblog?.value.id == updated.id else { return status }
            var wrapper = status
            wrapper.reblog = Box(updated)
            return wrapper
        }
    }

    /// The picture the page is tinted by: the opened post's first, when it
    /// is a photo post whose picture is on show.
    private var tintAttachment: MediaAttachment? {
        focused.flatMap {
            PhotoTintSource.attachment(of: $0, policy: session.settings.sensitiveMediaPolicy)
        }
    }

    /// A photo post's thread takes a soft ground from its picture, as Music
    /// does from album art — unless the reader has asked for plain, firm
    /// grounds, or there is no picture to take it from.
    private func makeTint() -> PhotoTint? {
        guard tintAttachment != nil, let photoColours,
            PhotoTintSource.allows(
                reduceTransparency: reduceTransparency, contrast: contrast,
                theme: environment.theme)
        else { return nil }
        return PhotoTint.page(
            from: PhotoTintSource.swatches(photoColours),
            ground: palette.backgroundComponents, isDark: colorScheme == .dark)
    }

    /// Everything the wash depends on, so it is worked out again only when
    /// one of them changes.
    private var tintInputs: [AnyHashable] {
        [
            photoColours, tintAttachment?.id, colorScheme, contrast, reduceTransparency,
            environment.theme, palette.backgroundComponents,
        ]
    }

    /// Rows let the wash show through; without one they paint the theme's
    /// ground as they always have.
    private var rowGround: Color { tint == nil ? palette.background : .clear }

    /// Only where a summary saves reading: a post and one reply is quicker to
    /// read than to have summarised.
    private var canSummarise: Bool {
        environment.intelligence.availability.isAvailable && focused != nil
            && ancestors.count + descendants.count >= 2
    }

    /// The thread in reading order, each post as "who: what", so the summary
    /// can say who argued what rather than flattening everyone into one voice.
    private var passages: [String] {
        let parser = StatusHTMLParser()
        return (ancestors + (focused.map { [$0] } ?? []) + descendants).map { status in
            let post = status.displayed
            return "\(post.account.bestDisplayName): \(parser.plainText(post.content))"
        }
    }

    /// A reply the thread's author put away (Aloha Social's `hide_reply`):
    /// collapsed, still there, one tap from being read. Hiding is the
    /// author's choice about their own conversation, not a verdict on the
    /// reply, so it is never removed outright.
    private func hiddenReplyRow(_ status: Status) -> some View {
        HStack(spacing: AlohaMetrics.space3) {
            Image(systemName: "eye.slash")
                .foregroundStyle(palette.tertiaryLabel)
            Text(
                "Reply hidden by the author", bundle: .module,
                comment: "Collapsed hidden reply in a thread"
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryLabel)
            Spacer(minLength: 0)
            Button {
                withAnimation { _ = revealedHidden.insert(status.id) }
            } label: {
                Text("Show", bundle: .module, comment: "Reveal a hidden reply")
            }
            .font(.footnote)
            if status.canHide == true {
                Button {
                    onAction(.hideReply(status))
                } label: {
                    Text(
                        "Unhide", bundle: .module, comment: "Show a hidden reply to everybody again"
                    )
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, AlohaMetrics.space3)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(rowGround)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func row(_ status: Status, isFocused: Bool) -> some View {
        let row = StatusRow(
            status: status,
            policy: session.settings.sensitiveMediaPolicy,
            localHost: session.snapshot.instanceHost,
            filterWarning: verdicts.warning(for: status),
            // The opened post's actions are the bar under it, spread across the
            // width where a thumb reaches them — not a second, squeezed row of
            // the same five inside the text column.
            showActions: !isFocused,
            // The thread's own shape says "this is a reply"; repeating it on
            // every row was noise.
            showsContextLine: isFocused,
            canReact: session.capabilities.emojiReactions,
            isOwn: status.displayed.account.id == session.snapshot.serverAccountID,
            showsCounts: session.settings.showPopularityCounts,
            selectableText: isFocused,
            // The exact moment is under the post, with what it came from.
            showsTimestamp: !isFocused,
            // No accent rule in a thread: it is drawn outside the row's inset
            // and reads as a stripe on the screen's edge, not as "this is
            // yours".
            showsOwnMarker: false,
            // The timestamp bar underneath the post already carries the
            // overflow menu; the header must not repeat it.
            showsMoreMenu: !isFocused,
            // The opened post is read like the timeline: its words and media
            // get the full reading width instead of the narrow column beside
            // the avatar. A thread's replies stay compact so the conversation
            // keeps its shape.
            presentation: isFocused ? .timeline : .compact,
            onAction: onAction
        )
        // The post being read keeps its long press for selecting its words;
        // every other post in the thread answers it as a timeline row does.
        if isFocused {
            styled(row, id: status.id, isFocused: true)
        } else {
            styled(
                row.statusRowInteractions(status, session: session, onAction: onAction),
                id: status.id, isFocused: false)
        }
    }

    /// The posts j and k walk, in the order they are drawn: the ones above,
    /// the one being read, and the replies that are showing.
    private var navigableIDs: [String] {
        var ids = ancestors.map(\.id)
        if let focused { ids.append(focused.id) }
        guard layout.count == descendants.count else { return ids }
        for entry in layout.rows(expanded: expandedFolds) {
            guard case .reply(let index, _, _) = entry, descendants.indices.contains(index)
            else { continue }
            let reply = descendants[index]
            if !reply.isHiddenByAuthor || revealedHidden.contains(reply.id) {
                ids.append(reply.id)
            }
        }
        return ids
    }

    private func navigableStatus(_ id: String) -> Status? {
        if focused?.id == id { return focused }
        return ancestors.first { $0.id == id } ?? descendants.first { $0.id == id }
    }

    private func styled(_ row: some View, id: String, isFocused: Bool) -> some View {
        row
            .listRowInsets(
                EdgeInsets(
                    top: isFocused ? 12 : 0, leading: 16, bottom: isFocused ? 4 : 0,
                    trailing: 16)
            )
            // The opened post sits on the page rather than in a card: an opened
            // post is not one item among others, it is the screen, and a raised
            // block with a painted rail down its edge read as a selected row
            // that never got selected. What marks it out is its size and the
            // chrome underneath it.
            .statusListRow(id, ground: rowGround)
    }

    /// "Post" in a column; the author in a window of its own, where the
    /// title is what tells one open window from the next.
    private var windowTitle: Text {
        if titlesWindowByAuthor, let focused {
            return Text(verbatim: focused.displayed.account.bestDisplayName)
        }
        return Text("Post", bundle: .module, comment: "Thread screen title")
    }

    private var windowSubtitle: Text {
        if titlesWindowByAuthor, let focused {
            return Text(verbatim: "@" + focused.displayed.account.acct)
        }
        return Text(verbatim: "")
    }

    private func errorStrip(_ message: String) -> some View {
        AlohaErrorStrip(message: message) {
            Task { await load() }
        }
        .listRowBackground(rowGround)
    }

    /// The replies and their shape, always together, so the rows never read
    /// a layout built for a different list. Editing a post in place keeps
    /// its id and its parent, so `apply` and a hidden reply changing need
    /// not come through here.
    private func setDescendants(_ replies: [Status]) {
        descendants = replies
        layout = ThreadLayout(focusedID: statusID, descendants: replies)
        selfThreadLength =
            focused.map {
                SelfThread.unroll(
                    ancestors: ancestors, focused: $0.displayed, descendants: replies
                ).count
            } ?? 0
    }

    /// Where the author wrote a thread to themselves, it can be read in one
    /// go: their posts as one article, everybody else's replies left out.
    private var readAsArticleRow: some View {
        NavigationLink(value: Route.threadReader(statusID: statusID)) {
            Label {
                Text(
                    "Read all \(selfThreadLength) posts as an article",
                    bundle: .module, comment: "Thread screen: unroll the author's own thread")
            } icon: {
                Image(systemName: "doc.plaintext")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.accent)
            .padding(.vertical, AlohaMetrics.space2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16))
        .listRowBackground(palette.background)
        .listRowSeparator(.hidden)
    }

    /// One row under the opened post: a reply with its thread lines, or the
    /// fold a deep or long branch collapses into.
    @ViewBuilder
    private func replyRow(_ entry: ThreadLayout.Row) -> some View {
        switch entry {
        case .reply(let index, let indent, let depth):
            if descendants.indices.contains(index) {
                let status = descendants[index]
                Group {
                    if status.isHiddenByAuthor, !revealedHidden.contains(status.id) {
                        hiddenReplyRow(status)
                    } else {
                        row(status, isFocused: false)
                    }
                }
                .padding(.leading, ThreadLines.width(for: indent))
                .background(alignment: .leading) { ThreadLines(levels: indent) }
                // The indentation is drawn, so it is said as well: without
                // it a screen reader hears a flat list of replies with no
                // way to tell an answer to the post from an aside under one.
                .accessibilityValue(
                    depth > 1
                        ? Text(
                            "Reply, level \(depth)", bundle: .module, comment: "Thread reply depth")
                        : Text("Reply", bundle: .module, comment: "Thread reply depth"))
            }
        case .more(let anchorID, let count, let indent):
            Button {
                withAnimation { _ = expandedFolds.insert(anchorID) }
            } label: {
                Label {
                    Text(
                        "Show ^[\(count) more reply](inflect: true)",
                        bundle: .module,
                        comment: "Thread fold row: replies collapsed in a deep or long branch")
                } icon: {
                    Image(systemName: "arrow.turn.down.right")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(palette.accent)
                .padding(.vertical, AlohaMetrics.space3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, ThreadLines.width(for: indent))
            .background(alignment: .leading) { ThreadLines(levels: indent) }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(rowGround)
        }
    }

    /// The link preview of the focused post, for one the server had not built
    /// a card for when it was written.
    ///
    /// Fetched **beside** the status rather than after it, and applied before
    /// fresh network content is committed to the view. Existing cached content
    /// can be displayed first; the refreshed post and preview arrive together
    /// rather than applying the preview as a separate network update.
    ///
    /// Only here, and only for the one post being read: asking makes the
    /// server build and cache the preview, so a timeline that asked per row
    /// would be a request storm for a decoration. A post with no link answers
    /// `{}`, which decodes to a card with no URL and is not drawn (docs/05 §4).
    private static func withCard(_ status: Status, _ card: Card?) -> Status {
        guard let card, card.url != nil else { return status }
        let displayed = status.displayed
        guard displayed.card == nil, displayed.mediaAttachments.isEmpty else { return status }

        // A boosted post's card belongs to the post, not to the boost, so it
        // goes on whichever of the two is actually being read. `Box` holds its
        // value immutably, so the wrapper is rebuilt rather than mutated.
        var updated = status
        if let boosted = updated.reblog?.value {
            var inner = boosted
            inner.card = card
            updated.reblog = Box(inner)
        } else {
            updated.card = card
        }
        return updated
    }

    /// The conversation's own server, and Bluesky, are read in the background
    /// when a thread is opened; while that is new the answer says
    /// `X-Social-Thread-Filling`, and the replies it finds arrive if the app
    /// asks again. A bounded number of times, then pull to refresh.
    private func refill(after filling: SocialFilling) async {
        let policy = FillingRetryPolicy()
        var attempt = 1
        var filling = filling
        while let delay = policy.delay(after: attempt, filling: filling) {
            do {
                try await Task.sleep(for: delay)
                let (context, response) = try await session.client.decodeWithResponse(
                    StatusContext.self,
                    from: Endpoint.statuses.context(statusID, includingHidden: true))
                await verdicts.warm(context.ancestors + context.descendants)
                withAnimation(.easeOut(duration: 0.2)) {
                    ancestors = verdicts.kept(context.ancestors)
                    setDescendants(verdicts.kept(context.descendants))
                }
                filling = SocialFilling(response)
                attempt += 1
            } catch {
                // Cancelled by leaving the screen, or a failed extra ask:
                // what the first answer brought stays on screen either way.
                return
            }
        }
    }

    @discardableResult
    private func load() async -> SocialFilling {
        isLoading = true
        defer { isLoading = false }

        // A timeline already stored this post. Keep it readable while the
        // server refreshes its counts and context, including when offline.
        if focused == nil {
            focused = try? await session.timelineStore.statuses(
                accountID: session.id, ids: [statusID])[statusID]
        }

        do {
            async let statusTask = session.client.decode(
                Status.self, from: Endpoint.statuses.status(statusID))
            // Hidden replies included: the thread shows them collapsed, one tap
            // from being read, rather than as if they had never been written.
            async let contextTask = session.client.decodeWithResponse(
                StatusContext.self,
                from: Endpoint.statuses.context(statusID, includingHidden: true))
            // Beside the other two, not after them: the card has to be in hand
            // before the first draw or it arrives as a jump.
            async let cardTask = try? await session.client.decode(
                Card.self, from: Endpoint.statuses.card(statusID))

            let status = Self.withCard(try await statusTask, await cardTask)
            let (context, response) = try await contextTask
            // Decided before anything is committed, so the thread arrives
            // filtered in one update rather than in two.
            await verdicts.prepare(
                [status] + context.ancestors + context.descendants, session: session)
            if focused?.id != status.id {
                ReadingSignals.forSession(session)?.opened(status)
            }
            focused = status
            ancestors = verdicts.kept(context.ancestors)
            setDescendants(verdicts.kept(context.descendants))
            errorMessage = nil

            try? await session.timelineStore.updateStatus(
                accountID: session.id, status: status)
            return SocialFilling(response)
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
            return SocialFilling()
        }
    }
}

/// The vertical rules left of an indented reply, one per level, so a reader
/// can follow a branch down the screen rather than judge indentation by eye
/// (docs/05 §4). Rows in a thread have no vertical inset, so the rules of
/// consecutive replies meet and read as one line per branch.
struct ThreadLines: View {
    @Environment(\.alohaPalette) private var palette

    /// Each level steps in by this much, as the indentation always has.
    static let step: CGFloat = 12

    let levels: Int

    static func width(for levels: Int) -> CGFloat { CGFloat(levels) * step }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<max(levels, 0), id: \.self) { _ in
                Rectangle()
                    .fill(palette.separator)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .frame(width: Self.step, alignment: .center)
            }
        }
        .accessibilityHidden(true)
    }
}
