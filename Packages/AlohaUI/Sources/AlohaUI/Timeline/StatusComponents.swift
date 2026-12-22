// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaMedia
import AlohaModels
import AlohaNetwork
import SwiftUI

public struct PollView: View {
    @Environment(\.alohaPalette) private var palette
    /// Optional: a poll can be drawn where no account is signed in, and there
    /// is nothing to read it again with.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    @Environment(\.windowAccountID) private var windowAccountID

    private let poll: Poll
    private let onVote: ([Int]) -> Void
    @State private var selection: Set<Int> = []
    /// The poll as read again just now, until the post brings a newer one.
    @State private var refreshed: Poll?
    @State private var isRefreshing = false

    public init(poll: Poll, onVote: @escaping ([Int]) -> Void) {
        self.poll = poll
        self.onVote = onVote
    }

    private var current: Poll {
        let known = refreshed.flatMap { $0.id == poll.id ? $0 : nil } ?? poll
        return PollVotes.shared.current(known, for: voteKey)
    }

    private var voteKey: PollVotes.Key? {
        environment?.session(for: windowAccountID).map {
            PollVotes.Key(accountID: $0.id, pollID: poll.id)
        }
    }

    /// The vote is out. The choice stays as it was made, so a vote that did
    /// not go through can simply be sent again.
    private var isVoting: Bool { PollVotes.shared.isSending(voteKey) }

    public var body: some View {
        let poll = current
        VStack(alignment: .leading, spacing: RowTargets.chipSpacing) {
            ForEach(Array(poll.options.enumerated()), id: \.offset) { index, option in
                optionRow(option, index: index)
            }

            HStack(spacing: AlohaMetrics.space2) {
                Text(
                    "^[\(poll.participantCount) vote](inflect: true)",
                    bundle: .module, comment: "Poll participation count")
                if let expiresAt = poll.expiresAt {
                    Text(verbatim: "·")
                    if poll.expired {
                        Text("Closed", bundle: .module, comment: "Poll state")
                    } else {
                        Text(expiresAt, format: .relative(presentation: .named))
                    }
                }
                Spacer()
                if !poll.expired, environment?.session(for: windowAccountID) != nil {
                    refreshButton
                }
                if !poll.expired && !poll.voted && !selection.isEmpty {
                    Button {
                        onVote(Array(selection).sorted())
                    } label: {
                        Text("Vote", bundle: .module, comment: "Poll action")
                    }
                    .font(.footnote.weight(.semibold))
                    .disabled(isVoting)
                }
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryLabel)
        }
        .padding(AlohaMetrics.space3)
        .background(
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
        )
        // A vote or a refreshed timeline hands in a newer poll than the one
        // read here; that one wins.
        .onChange(of: self.poll) { refreshed = nil }
    }

    /// Reads the poll again (`GET /api/v1/polls/{id}`): an open poll's count
    /// moves while the post sits on screen.
    private var refreshButton: some View {
        Button {
            Task { await refresh() }
        } label: {
            Image(systemName: AlohaSymbol.refresh)
                .symbolEffect(.rotate, isActive: isRefreshing)
                .frame(
                    minWidth: max(28, RowTargets.minimumSide),
                    minHeight: max(28, RowTargets.minimumSide)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRefreshing)
        .accessibilityLabel(Text("Refresh results", bundle: .module, comment: "Poll action"))
    }

    private func refresh() async {
        guard let session = environment?.session(for: windowAccountID), !isRefreshing else {
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            refreshed = try await session.client.decode(
                Poll.self, from: Endpoint.statuses.poll(poll.id))
        } catch {
            await session.handle(error)
        }
    }

    private func optionRow(_ option: Poll.Option, index: Int) -> some View {
        let poll = current
        let share = poll.share(ofOptionAt: index)
        let isChosen = poll.ownVotes.contains(index)

        return Button {
            guard !poll.expired, !poll.voted, !isVoting else { return }
            if poll.multiple {
                if selection.contains(index) {
                    selection.remove(index)
                } else {
                    selection.insert(index)
                }
            } else {
                selection = [index]
            }
        } label: {
            ZStack(alignment: .leading) {
                // Results appear only once the poll is closed or the reader has
                // voted; before that, showing them tells people how to vote.
                if poll.showsResults {
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                            .fill(palette.accentMuted.opacity(0.35))
                            .frame(width: max(0, proxy.size.width * share))
                    }
                }

                HStack(spacing: AlohaMetrics.space2) {
                    if !poll.showsResults {
                        Image(
                            systemName: selection.contains(index)
                                ? (poll.multiple
                                    ? "checkmark.square.fill" : "largecircle.fill.circle")
                                : (poll.multiple ? "square" : "circle")
                        )
                        .foregroundStyle(palette.accent)
                    } else if isChosen {
                        Image(systemName: "checkmark")
                            .foregroundStyle(palette.accent)
                    }

                    Text(option.title)
                        .font(.subheadline)
                        .foregroundStyle(palette.label)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: AlohaMetrics.space2)

                    if poll.showsResults {
                        Text(share, format: .percent.precision(.fractionLength(0)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryLabel)
                    }
                }
                .padding(.horizontal, AlohaMetrics.space2)
                .padding(.vertical, AlohaMetrics.space2)
                .frame(minHeight: RowTargets.minimumSide)
            }
        }
        .buttonStyle(.plain)
        .alohaHoverTarget(
            RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(poll.showsResults ? [] : .isButton)
    }
}

public struct LinkCardView: View {
    @Environment(\.alohaPalette) private var palette

    /// A wash of the preview image's own colour, so a card belongs to the page
    /// it links to rather than being one more grey box.
    private var cardTint: AnyShapeStyle {
        guard let hash = card.blurhash, let average = BlurHash.averageColour(hash) else {
            return AnyShapeStyle(palette.surfaceRaised)
        }
        let colour = Color(red: average.red, green: average.green, blue: average.blue)
        return AnyShapeStyle(
            palette.surfaceRaised.mix(with: colour, by: 0.14))
    }

    private let card: Card
    private let isSensitive: Bool
    private let policy: SensitiveMediaPolicy
    private let onOpen: () -> Void

    @State private var isRevealed = false

    #if os(macOS)
        @AppStorage(MacOptions.linkPreviewsKey) private var loadsPreviews = false
        @State private var fetchedPicture: Image?
    #endif

    /// - Parameters:
    ///   - isSensitive: the post the card belongs to is marked sensitive. Its
    ///     preview picture is the post's media as much as an attachment is,
    ///     and is held to the same reading policy as `MediaGrid`: covered
    ///     until tapped, and under `hide_all` not drawn at all.
    public init(
        card: Card, isSensitive: Bool = false, policy: SensitiveMediaPolicy = .blur,
        onOpen: @escaping () -> Void
    ) {
        self.card = card
        self.isSensitive = isSensitive
        self.policy = policy
        self.onOpen = onOpen
    }

    private var isCovered: Bool {
        isSensitive && !policy.allowsAutomaticReveal && !isRevealed
    }

    /// `hide_all`: no picture, and not its blurhash either; the card's words
    /// still say where the link goes.
    private var isWithheld: Bool { isSensitive && !policy.drawsAtAll }

    private var hasFetchedPicture: Bool {
        #if os(macOS)
            fetchedPicture != nil
        #else
            false
        #endif
    }

    public var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 0) {
                if card.image != nil, !isWithheld {
                    RemoteImage(url: card.image, blurhash: card.blurhash)
                        .aspectRatio(1.91, contentMode: .fit)
                        .overlay {
                            if isCovered { SensitiveCover { isRevealed = true } }
                        }
                }
                #if os(macOS)
                    if card.image == nil, !isWithheld, let fetchedPicture {
                        Color.clear
                            .aspectRatio(1.91, contentMode: .fit)
                            .overlay {
                                fetchedPicture
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            }
                            .overlay {
                                if isCovered { SensitiveCover { isRevealed = true } }
                            }
                            .clipped()
                            .transition(.opacity)
                    }
                #endif
                VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                    if !card.displayProvider.isEmpty {
                        Text(card.displayProvider)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.secondaryLabel)
                    }
                    Text(card.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.label)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if !card.description.isEmpty {
                        Text(card.description)
                            .font(.caption)
                            .foregroundStyle(palette.secondaryLabel)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AlohaMetrics.space3)
            }
            .background(
                cardTint,
                in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
            )
            // The picture takes the card's corners rather than poking out of
            // them, and the card rises under the pointer on the Mac.
            .clipShape(
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous))
        }
        .buttonStyle(.plain)
        // The button reads as one element, so the cover's own tap is not
        // reachable with VoiceOver; the reveal is offered as an action.
        .accessibilityActions {
            if isCovered && !isWithheld && (card.image != nil || hasFetchedPicture) {
                Button {
                    isRevealed = true
                } label: {
                    Text(
                        "Show", bundle: .module, comment: "Reveal a sensitive link preview picture")
                }
            }
        }
        .alohaHoverTarget(
            RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
        )
        .alohaHoverLift(scale: 1.01)
        #if os(macOS)
            .task(id: loadsPreviews) {
                // A sensitive post's link is not fetched for a picture under
                // `hide_all`: it would not be drawn.
                guard loadsPreviews, card.image == nil, !isWithheld, let url = card.url
                else { return }
                let picture = await LinkPreviewLoader.shared.image(for: url)
                withAnimation(.easeOut(duration: 0.2)) { fetchedPicture = picture }
            }
        #endif
        .modifier(CardLinkDrag(url: card.url))
    }
}

/// A link card drags out as the page it links to.
private struct CardLinkDrag: ViewModifier {
    let url: URL?

    func body(content: Content) -> some View {
        #if os(watchOS)
            content
        #else
            if let url {
                content.draggable(url)
            } else {
                content
            }
        #endif
    }
}

/// Emoji reactions — Nextcloud Social, Misskey and Pleroma have these;
/// Mastodon itself does not, so the row only appears where detected.
public struct ReactionRow: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let reactions: [Status.Reaction]
    private let canAdd: Bool
    private let onToggle: (String, Bool) -> Void

    /// Nextcloud Social has emoji reactions and Mastodon does not, so the add
    /// button appears only where the server will accept one.
    public init(
        reactions: [Status.Reaction], canAdd: Bool = false,
        onToggle: @escaping (String, Bool) -> Void
    ) {
        self.reactions = reactions
        self.canAdd = canAdd
        self.onToggle = onToggle
    }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: RowTargets.chipSpacing) {
                ForEach(reactions, id: \.name) { reaction in
                    ReactionChip(reaction: reaction) {
                        onToggle(reaction.name, reaction.me)
                    }
                }
                if canAdd { addButton }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private var addButton: some View {
        Menu {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                Button {
                    onToggle(emoji, false)
                } label: {
                    Text(verbatim: emoji)
                }
            }
        } label: {
            Image(systemName: "face.smiling")
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .padding(.horizontal, AlohaMetrics.space2)
                .padding(.vertical, AlohaMetrics.space1 + 1)
                .frame(minWidth: RowTargets.minimumSide, minHeight: RowTargets.minimumSide)
                .background(palette.surfaceRaised, in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(Text("Add a reaction", bundle: .module, comment: "Reactions action"))
    }

    /// The set people actually reach for, in the order they reach for it.
    static let quickReactions = ["👍", "🎉", "❤️", "😂", "🤔", "👀", "🙏", "🔥"]
}

/// One reaction, which pops when it becomes yours.
private struct ReactionChip: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let reaction: Status.Reaction
    let onToggle: () -> Void

    @State private var isPopping = false

    var body: some View {
        Button {
            onToggle()
            guard !reduceMotion, !reaction.me else { return }
            withAnimation(.spring(response: 0.26, dampingFraction: 0.45)) { isPopping = true }
            Task {
                try? await Task.sleep(for: .milliseconds(180))
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { isPopping = false }
            }
        } label: {
            HStack(spacing: AlohaMetrics.space1) {
                Text(reaction.name)
                Text(reaction.count, format: .number)
                    .font(.caption.monospacedDigit())
                    .fontDesign(.rounded)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, AlohaMetrics.space2)
            .padding(.vertical, AlohaMetrics.space1)
            .frame(minWidth: RowTargets.minimumSide, minHeight: RowTargets.minimumSide)
            .background(
                reaction.me ? palette.accentMuted.opacity(0.3) : palette.surfaceRaised,
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(reaction.me ? palette.accent : .clear, lineWidth: 1)
            )
            .scaleEffect(isPopping ? 1.22 : 1)
        }
        .buttonStyle(.plain)
        .alohaSensoryFeedback(.impact(weight: .light), trigger: reaction.me)
        .accessibilityLabel(
            Text(
                "\(reaction.name), \(reaction.count)",
                bundle: .module, comment: "Accessibility label for an emoji reaction")
        )
        .accessibilityAddTraits(reaction.me ? [.isButton, .isSelected] : .isButton)
    }
}

/// The overflow menu on every post.
///
/// Reads the active session from the environment rather than taking it: the
/// menu sits in eight places, and what it may offer — quote, collection, archive,
/// delivery — depends on the server and on whose post this is, not on the
/// screen that shows it.
public struct StatusMenu: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.shellRequest) private var shellRequest
    @Environment(\.windowAccountID) private var windowAccountID

    private let status: Status
    private let includesActionStrip: Bool
    private let onAction: (StatusRowAction) -> Void

    /// `includesActionStrip`: whether the four actions under every post
    /// lead the menu. Off for the "···" button, which sits at the end of
    /// those very four buttons.
    public init(
        status: Status, includesActionStrip: Bool = true,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.status = status
        self.includesActionStrip = includesActionStrip
        self.onAction = onAction
    }

    private var displayed: Status { status.displayed }
    private var session: AccountSession? { environment.session(for: windowAccountID) }
    private var isOwn: Bool {
        session.map { displayed.account.id == $0.snapshot.serverAccountID } ?? false
    }
    private var isNextcloud: Bool { session?.capabilities.isNextcloudSocial ?? false }
    private var hasImages: Bool {
        displayed.mediaAttachments.contains { $0.type == .image }
    }

    public var body: some View {
        // The four actions under every post, first and in one row. A swipe
        // can perform each of them, and nothing a gesture does may exist
        // only as a gesture (docs/12 §3, Switch Control); a long press opens
        // this menu too, where these are what people reach for.
        if includesActionStrip { actionStrip }

        OpenInNewWindowButton(.thread(statusID: displayed.id))

        // Share, the post's address and its words in one submenu, so the
        // menu is one row longer rather than five: Copy Link, Copy Text and
        // Open in Browser were nowhere, and a link inside the post could not
        // be copied at all.
        Menu {
            shareGroup
        } label: {
            Label {
                Text("Share & Copy", bundle: .module, comment: "Status menu item: a submenu")
            } icon: {
                Image(systemName: AlohaSymbol.share)
            }
        }

        // A long post, or one sharing a link, can be read in a calm column
        // of its own; a short one is already as calm as it gets.
        if ReadingTime.suitsReader(status) {
            Button {
                onAction(.read(status))
            } label: {
                Label {
                    Text("Reader view", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "doc.plaintext")
                }
            }
        }

        if session?.capabilities.quotePosts == true, displayed.visibility != .direct {
            Button {
                onAction(.quote(status))
            } label: {
                Label {
                    Text("Quote", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "text.quote")
                }
            }
            // The author's quote policy shuts this reader out
            // (`quote_approval.current_user`): a quote would only ever wait.
            .disabled(displayed.viewerMayQuote == false)
            NavigationLink(value: Route.quotes(statusID: displayed.id)) {
                Label {
                    Text("Posts quoting this", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "quote.bubble")
                }
            }
        }

        Button {
            onAction(.translate(status))
        } label: {
            Label {
                Text("Translate", bundle: .module, comment: "Status menu item")
            } icon: {
                Image(systemName: AlohaSymbol.translate)
            }
        }

        // The one sign a single post carries that it sits in a self-thread:
        // it answers its own author. The thread's first post carries none, so
        // it is offered from the thread screen instead (docs/05 §4).
        if SelfThread.continuesOwnThread(status) {
            NavigationLink(value: Route.threadReader(statusID: displayed.id)) {
                Label {
                    Text("Read as article", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "doc.plaintext")
                }
            }
        }

        if displayed.isEdited {
            Button {
                onAction(.showEditHistory(status))
            } label: {
                Label {
                    Text("Edit history", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "clock.arrow.circlepath")
                }
            }
        }

        if session?.capabilities.collections == true, displayed.hasMedia {
            Button {
                onAction(.addToCollection(status))
            } label: {
                Label {
                    Text("Add to collection", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "rectangle.stack.badge.plus")
                }
            }
        }

        if !isOwn {
            Button {
                onAction(.addToList(displayed.account))
            } label: {
                Label {
                    Text("Add to list", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: AlohaSymbol.list)
                }
            }
        }

        Button {
            onAction(.muteConversation(status))
        } label: {
            Label {
                if displayed.muted {
                    Text("Unmute conversation", bundle: .module, comment: "Status menu item")
                } else {
                    Text("Mute conversation", bundle: .module, comment: "Status menu item")
                }
            } icon: {
                Image(systemName: AlohaSymbol.mute)
            }
        }

        // One post put under a filter by name (`/api/v2/filters/{id}/statuses`),
        // for the post a keyword cannot describe without catching others.
        if !isOwn, session?.capabilities.filtersV2 == true {
            Button {
                shellRequest(.open(.filterPost(statusID: displayed.id)))
            } label: {
                Label {
                    Text("Filter this post…", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                }
            }
        }

        if isOwn { ownSection }

        // The thread's author can put a reply away (`can_hide`), and bring it
        // back: hidden is collapsed for everybody, never deleted.
        if displayed.canHide == true {
            Button {
                onAction(.hideReply(status))
            } label: {
                Label {
                    if displayed.isHiddenByAuthor {
                        Text("Show reply again", bundle: .module, comment: "Status menu item")
                    } else {
                        Text("Hide reply", bundle: .module, comment: "Status menu item")
                    }
                } icon: {
                    Image(systemName: displayed.isHiddenByAuthor ? "eye" : "eye.slash")
                }
            }
        }

        // Report, block and mute are never more than two taps away, on every
        // status and every profile of somebody else (docs/11 §1.2).
        if !isOwn {
            Divider()

            Button(role: .destructive) {
                onAction(.report(status))
            } label: {
                Label {
                    Text("Report post", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: AlohaSymbol.report)
                }
            }

            Button(role: .destructive) {
                onAction(.block(status.displayed.account))
            } label: {
                Label {
                    Text(
                        "Block \(status.displayed.account.bestDisplayName)",
                        bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: AlohaSymbol.block)
                }
            }

            Button(role: .destructive) {
                onAction(.mute(status.displayed.account))
            } label: {
                Label {
                    Text(
                        "Mute \(status.displayed.account.bestDisplayName)",
                        bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: AlohaSymbol.mute)
                }
            }
        }
    }

    /// The four actions under every post, as one row at the menu's head.
    private var actionStrip: some View {
        ControlGroup {
            Button {
                onAction(.favourite(status))
            } label: {
                Label {
                    if displayed.favourited {
                        Text("Unlike", bundle: .module, comment: "Status menu item")
                    } else {
                        Text("Like", bundle: .module, comment: "Status menu item")
                    }
                } icon: {
                    Image(
                        systemName: displayed.favourited
                            ? AlohaSymbol.favouriteFilled : AlohaSymbol.favourite)
                }
            }
            Button {
                onAction(.boost(status))
            } label: {
                Label {
                    if displayed.reblogged {
                        Text("Undo boost", bundle: .module, comment: "Status menu item")
                    } else {
                        Text("Boost", bundle: .module, comment: "Status menu item")
                    }
                } icon: {
                    Image(systemName: AlohaSymbol.boost)
                }
            }
            Button {
                onAction(.reply(status))
            } label: {
                Label {
                    Text("Reply", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: AlohaSymbol.reply)
                }
            }
            Button {
                onAction(.bookmark(status))
            } label: {
                Label {
                    if displayed.bookmarked {
                        Text("Remove bookmark", bundle: .module, comment: "Status menu item")
                    } else {
                        Text("Bookmark", bundle: .module, comment: "Status menu item")
                    }
                } icon: {
                    Image(
                        systemName: displayed.bookmarked
                            ? AlohaSymbol.bookmarkFilled : AlohaSymbol.bookmark)
                }
            }
        }
    }

    /// What the "Share & Copy" submenu holds.
    @ViewBuilder
    private var shareGroup: some View {
        StatusShareLink(status: status) {
            Label {
                Text("Share…", bundle: .module, comment: "Status menu item")
            } icon: {
                Image(systemName: AlohaSymbol.share)
            }
        }

        if let address = PostLinks.address(of: status) {
            Button {
                PostLinks.copy(address)
            } label: {
                Label {
                    Text(
                        "Copy Link", bundle: .module,
                        comment: "Status menu item: the post's address")
                } icon: {
                    Image(systemName: "link")
                }
            }
        }

        Button {
            PostLinks.copy(PostLinks.text(of: status))
        } label: {
            Label {
                Text("Copy Text", bundle: .module, comment: "Status menu item: the post's words")
            } icon: {
                Image(systemName: "doc.on.doc")
            }
        }

        if let address = PostLinks.address(of: status) {
            Button {
                PostLinks.openInBrowser(address)
            } label: {
                Label {
                    Text("Open in Browser", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "safari")
                }
            }
        }

        // The post drawn as a card, for places a link does not travel well.
        // Only for a post with a link of its own: the card's code opens it.
        if displayed.url != nil {
            Button {
                onAction(.shareImage(status))
            } label: {
                Label {
                    Text("Share as image", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "photo.on.rectangle")
                }
            }
        }

        // SwiftUI does not say which link inside the text a secondary click
        // landed on, so every link the post holds is offered here, each to
        // open or to copy.
        PostLinksMenu(status: status)
    }

    /// Everything only the author can do, in one group.
    @ViewBuilder
    private var ownSection: some View {
        Divider()

        Button {
            onAction(.pin(status))
        } label: {
            Label {
                if displayed.pinned {
                    Text("Unpin from profile", bundle: .module, comment: "Status menu item")
                } else {
                    Text("Pin to profile", bundle: .module, comment: "Status menu item")
                }
            } icon: {
                Image(systemName: displayed.pinned ? "pin.slash" : AlohaSymbol.pin)
            }
        }

        Button {
            onAction(.edit(status))
        } label: {
            Label {
                Text("Edit", bundle: .module, comment: "Status menu item")
            } icon: {
                Image(systemName: AlohaSymbol.edit)
            }
        }

        if isNextcloud {
            Button {
                onAction(.archive(status))
            } label: {
                Label {
                    if displayed.archived == true {
                        Text("Unarchive", bundle: .module, comment: "Status menu item")
                    } else {
                        Text("Archive", bundle: .module, comment: "Status menu item")
                    }
                } icon: {
                    Image(systemName: "archivebox")
                }
            }

            Button {
                onAction(.showDelivery(status))
            } label: {
                Label {
                    Text("Delivery", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                }
            }

            if hasImages {
                Button {
                    onAction(.tagPeople(status))
                } label: {
                    Label {
                        Text("Tag people", bundle: .module, comment: "Status menu item")
                    } icon: {
                        Image(systemName: "person.crop.rectangle")
                    }
                }
            }
        }

        if session?.capabilities.quotePosts == true {
            Button {
                onAction(.quoteControls(status))
            } label: {
                Label {
                    Text("Who may quote this", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "quote.closing")
                }
            }
        }

        // Aloha Social's own `reply_policy`, only on its own posts — which is
        // where the server answers with one.
        if isNextcloud, displayed.replyPolicy != nil {
            Menu {
                ForEach(ReplyPolicy.allCases, id: \.self) { policy in
                    Button {
                        onAction(.setReplyPolicy(status, policy))
                    } label: {
                        if displayed.replyAudience == policy {
                            Label {
                                ReplyPolicyLabel(policy: policy)
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        } else {
                            ReplyPolicyLabel(policy: policy)
                        }
                    }
                }
            } label: {
                Label {
                    Text("Who can reply", bundle: .module, comment: "Status menu item")
                } icon: {
                    Image(systemName: "arrowshape.turn.up.left.2")
                }
            }
        }

        Button {
            onAction(.redraft(status))
        } label: {
            Label {
                Text("Delete & redraft", bundle: .module, comment: "Status menu item")
            } icon: {
                Image(systemName: "arrow.uturn.backward.circle")
            }
        }

        Button(role: .destructive) {
            onAction(.delete(status))
        } label: {
            Label {
                Text("Delete", bundle: .module, comment: "Status menu item")
            } icon: {
                Image(systemName: AlohaSymbol.delete)
            }
        }
    }
}

/// A post's link, handed to the system share sheet by SwiftUI itself.
///
/// This replaced presenting `UIActivityViewController` on the window's root
/// view controller, which failed silently whenever a sheet was already up —
/// the root was busy presenting it — and gave the controller no popover
/// anchor, which UIKit requires on iPad. `ShareLink` needs neither. A post
/// without a URL has nothing to share, so nothing is drawn.
struct StatusShareLink<ShareLabel: View>: View {
    let status: Status
    @ViewBuilder let label: () -> ShareLabel

    var body: some View {
        if let url = status.displayed.url {
            ShareLink(item: url, label: label)
        }
    }
}

/// "Links in This Post": each web link the post holds, to open in the
/// browser or to copy. A view of its own so the post's HTML is parsed when
/// the menu is built, not for every row the menu sits under.
private struct PostLinksMenu: View {
    let status: Status

    var body: some View {
        let links = PostLinks.webLinks(in: status)
        if !links.isEmpty {
            Divider()
            Menu {
                ForEach(links, id: \.self) { url in
                    Menu {
                        Button {
                            PostLinks.openInBrowser(url)
                        } label: {
                            Text(
                                "Open Link in Browser",
                                bundle: .module, comment: "Status menu item: a link in the post")
                        }
                        Button {
                            PostLinks.copy(url)
                        } label: {
                            Text(
                                "Copy Link Address", bundle: .module,
                                comment: "Status menu item: a link in the post"
                            )
                        }
                    } label: {
                        Text(verbatim: PostLinks.title(for: url))
                    }
                }
            } label: {
                Label {
                    Text(
                        "Links in This Post", bundle: .module,
                        comment: "Status menu item: a submenu")
                } icon: {
                    Image(systemName: "link")
                }
            }
        }
    }
}
