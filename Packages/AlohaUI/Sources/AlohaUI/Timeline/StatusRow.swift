// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaModels
import AlohaNetwork
import SwiftUI

public struct StatusRow: View {
    public enum Presentation: Sendable, Hashable {
        case compact
        case timeline
    }
    @Environment(\.alohaPalette) private var palette
    @Environment(\.alohaMetrics) private var metrics
    @Environment(AppEnvironment.self) private var environment
    /// The window's account, which a fetched quote is asked for under.
    @Environment(\.windowAccountID) private var windowAccountID
    /// The list's filters, for the post this one quotes.
    @Environment(\.filterVerdicts) private var filterVerdicts
    /// The scale `AvatarView` draws at, so the context line stays aligned
    /// with the name column as the avatar grows.
    @ScaledMetric(relativeTo: .body) private var typeScale: Double = 1
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let status: Status
    private let policy: SensitiveMediaPolicy
    private let localHost: String?
    private let filterWarning: String?
    private let showActions: Bool
    private let showsContextLine: Bool
    private let canReact: Bool
    private let isOwn: Bool
    private let showsCounts: Bool
    private let selectableText: Bool
    private let showsTimestamp: Bool
    /// Whether a post of the reader's own carries the accent rule down its
    /// leading edge. A thread leaves it out: the rule sits outside the row's
    /// inset, so an opened post and each of its replies by the same author grew
    /// a blue stripe against the edge of the screen, which looked like a
    /// selection that had gone wrong rather than a way to find yourself.
    private let showsOwnMarker: Bool
    /// Whether the row carries its own overflow menu. A focused thread post
    /// already has one beside its timestamp, underneath the words; a second
    /// one in the header would put the same menu in two places.
    private let showsMoreMenu: Bool
    private let presentation: Presentation
    private let onAction: (StatusRowAction) -> Void

    @State private var isSpoilerRevealed = false
    @State private var isFilterRevealed = false
    /// A quoted post fetched by id, when the server sent only `quote_id`.
    @State private var fetchedQuote: Status?
    /// Whether the row is in a list that selects on a click (the Mac's
    /// `statusListNavigation`): the click is then the list's, and the post
    /// opens on a double click or Return instead.
    @Environment(\.statusListSelects) private var listSelects
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
        /// Whether the pointer is over this row. A Mac row that does not
        /// answer the pointer reads as a picture of a row.
        @State private var isPointerOver = false
    #endif

    public init(
        status: Status,
        policy: SensitiveMediaPolicy,
        localHost: String?,
        filterWarning: String? = nil,
        showActions: Bool = true,
        showsContextLine: Bool = true,
        canReact: Bool = false,
        isOwn: Bool = false,
        /// Whether popularity counts (reply, boost, favourite) are shown.
        /// A reader who turned "Show numbers" off sees the actions, without
        /// the crowd's size next to them.
        showsCounts: Bool = true,
        /// The focused post of a thread, whose words can be selected and
        /// copied; a timeline row's tap opens the post instead.
        selectableText: Bool = false,
        /// Whether the row carries its age beside the name. An opened post
        /// says the exact moment underneath instead, so the relative age in
        /// the header only repeats it.
        showsTimestamp: Bool = true,
        showsOwnMarker: Bool = true,
        showsMoreMenu: Bool = true,
        presentation: Presentation = .compact,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.status = status
        self.policy = policy
        self.localHost = localHost
        self.filterWarning = filterWarning
        self.showActions = showActions
        self.showsContextLine = showsContextLine
        self.canReact = canReact
        self.isOwn = isOwn
        self.showsCounts = showsCounts
        self.selectableText = selectableText
        self.showsTimestamp = showsTimestamp
        self.showsOwnMarker = showsOwnMarker
        self.showsMoreMenu = showsMoreMenu
        self.presentation = presentation
        self.onAction = onAction
    }

    private var displayed: Status { status.displayed }

    #if os(macOS)
        /// The actions of a post with no numbers to show, as a small glass
        /// bar over its corner while the pointer is on it.
        @ViewBuilder
        private var hoverActions: some View {
            if showActions, !actionsHaveSomethingToSay, isPointerOver {
                HStack(spacing: 0) {
                    actions
                    if presentation == .compact, showsMoreMenu { moreMenu }
                }
                .frame(width: 300)
                .padding(.horizontal, AlohaMetrics.space2)
                .padding(.vertical, 2)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.separator.opacity(0.4), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .transition(.opacity.combined(with: .offset(y: 4)))
            }
        }

        /// Whether the action row tells the reader something without being
        /// asked: a number, or a mark they left themselves.
        private var actionsHaveSomethingToSay: Bool {
            if displayed.favourited || displayed.reblogged || displayed.bookmarked { return true }
            guard showsCounts else { return false }
            return displayed.favouritesCount > 0 || displayed.reblogsCount > 0
                || displayed.repliesCount > 0
        }
    #endif

    public var body: some View {
        Group {
            if let filterWarning, !isFilterRevealed {
                filteredPlaceholder(filterWarning)
            } else {
                content
            }
        }
    }

    /// How much of the page this row is entitled to.
    ///
    /// Every row used to weigh the same: a one-line reply, a boost of somebody
    /// else's post, and a post carrying a 300pt video all had the same padding
    /// and the same colour. Weight now follows what the row actually is.
    private enum Emphasis {
        /// Somebody else's post, passed along. Quieter.
        case quiet
        /// An ordinary post.
        case standard
        /// A post carrying media, which needs room around it.
        case rich
    }

    private var emphasis: Emphasis {
        if status.booster != nil { return .quiet }
        if !displayed.mediaAttachments.isEmpty || displayed.poll != nil { return .rich }
        return .standard
    }

    private var verticalPadding: Double {
        // The timeline breathes evenly: what a post carries changes how much
        // room it needs inside the body, not how far it stands from its
        // neighbours. Otherwise a photo post and a one-line reply left a gap
        // the reader reads as a missing separator.
        if presentation == .timeline {
            return switch emphasis {
            case .quiet: metrics.density.rowPadding * 0.85
            case .standard: metrics.density.rowPadding
            case .rich: metrics.density.rowPadding
            }
        }
        return switch emphasis {
        case .quiet: metrics.density.rowPadding * 0.75
        case .standard: metrics.density.rowPadding
        case .rich: metrics.density.rowPadding * 1.35
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: metrics.density.rowSpacing) {
            // One context line, never two — and none at all in a thread, where
            // the nesting already says what it would say.
            if showsContextLine, let context = contextLine {
                contextRow(context)
            }
            if presentation == .timeline {
                timelineContent
            } else {
                compactContent
            }
        }
        .padding(.vertical, verticalPadding)
        .contentShape(Rectangle())
        // Here rather than in each list, so every list of posts — thread,
        // search, profile, notifications — lights up on visionOS alike.
        .alohaRowHighlight()
        #if os(iOS) || os(visionOS)
            .overlay(alignment: .bottom) {
                if presentation == .timeline {
                    Rectangle()
                    .fill(palette.separator.opacity(0.35))
                    .frame(height: 0.5)
                }
            }
        #endif
        #if os(macOS)
            // The Mac's own answer to the pointer: a soft card behind the
            // row it is over, wider than the words so it does not crowd them.
            .background {
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                .fill(palette.label.opacity(isPointerOver ? 0.05 : 0))
                .padding(.horizontal, -AlohaMetrics.space3)
            }
            .overlay(alignment: .bottomTrailing) { hoverActions }
            // A hairline between posts, so each reads as one thing.
            .overlay(alignment: .bottom) {
                Rectangle()
                .fill(palette.separator.opacity(0.3))
                .frame(height: 0.5)
                .offset(y: AlohaMetrics.space1)
            }
            .onHover { isPointerOver = $0 }
            .animation(
                reduceMotion ? nil : AlohaMotion.fadeOut, value: isPointerOver)
        #endif
        // Not a `Button`: the row holds buttons and links of its own, and a
        // button around them swallows every tap on a mention or hashtag. A
        // tap opens the post; so does the row's default action, which is
        // what VoiceOver, Switch Control and Full Keyboard Access activate.
        // In a list that selects, the tap is the list's and only the row's
        // buttons and links keep theirs (`.subviews`).
        .gesture(
            TapGesture().onEnded { onAction(.open(status)) },
            including: listSelects ? .subviews : .all
        )
        // The whole row reads as one element; the actions are custom actions
        // rather than six separate stops (docs/12 §3).
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onAction(.open(status)) }
        .accessibilityIdentifier("status.\(displayed.id)")
        .accessibilityLabel(accessibilityLabel)
        // Voice Control: "Tap Alice" rather than reading out the whole post.
        .accessibilityInputLabels(inputLabels)
        .accessibilityActions { accessibilityActions }
    }

    private var compactContent: some View {
        HStack(alignment: .top, spacing: AlohaMetrics.space3) {
            authorAvatar
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                header
                postContent
            }
        }
    }

    private var timelineContent: some View {
        VStack(alignment: .leading, spacing: metrics.density.rowSpacing) {
            HStack(alignment: .top, spacing: AlohaMetrics.space3) {
                authorAvatar
                timelineHeader
            }
            postContent
        }
    }

    private var authorAvatar: some View {
        Button {
            onAction(.openProfile(displayed.account))
        } label: {
            AvatarView(
                account: displayed.account,
                size: emphasis == .quiet ? metrics.avatarSize * 0.82 : nil)
        }
        .buttonStyle(.alohaPress)
        // Your own posts wear a ring around the face — the edge of the row is
        // not where a reader looks for identity, and a rule hanging off the
        // margin read as a stray scroll indicator.
        .overlay {
            if isOwn, showsOwnMarker {
                Group {
                    if metrics.avatarShape == .circle {
                        Circle()
                            .stroke(palette.accent.opacity(0.7), lineWidth: 1.5)
                    } else {
                        RoundedRectangle(
                            cornerRadius: AlohaMetrics.cornerSmall, style: .continuous
                        )
                        .stroke(palette.accent.opacity(0.7), lineWidth: 1.5)
                    }
                }
                .padding(-1.5)
                .accessibilityHidden(true)
            }
        }
        .accessibilityHidden(true)
        .profilePeek(displayed.account, showsCounts: showsCounts) {
            onAction(.openProfile(displayed.account))
        }
    }

    private var postContent: some View {
        VStack(
            alignment: .leading,
            spacing: presentation == .timeline ? metrics.density.rowSpacing : AlohaMetrics.space2
        ) {
            if displayed.hasContentWarning { spoilerRow }
            if !displayed.hasContentWarning || isSpoilerRevealed { statusBody }
            if showActions {
                #if os(macOS)
                    // Counts stay in line; quiet actions appear on hover so
                    // rows with no engagement data need no empty action band.
                    if actionsHaveSomethingToSay {
                        actionRow
                            .padding(.horizontal, AlohaMetrics.space2)
                            .background {
                                RoundedRectangle(
                                    cornerRadius: AlohaMetrics.cornerSmall, style: .continuous
                                )
                                .fill(palette.accent.opacity(0.13))
                                .scaleEffect(x: 1, y: isPointerOver ? 1 : 0.2, anchor: .top)
                                .opacity(isPointerOver ? 1 : 0)
                            }
                            .padding(.horizontal, -AlohaMetrics.space2)
                            .opacity(isPointerOver ? 1 : 0.6)
                    }
                #else
                    actionRow
                #endif
            }
        }
    }

    /// The author block of a timeline row: who wrote it, then their handle
    /// and the age of the post on one quiet line under the name. The age sits
    /// beside the handle rather than in a column of its own at the far edge —
    /// a timestamp flung to the opposite margin reads as a table cell, not as
    /// something a person wrote.
    private var timelineHeader: some View {
        HStack(alignment: .center, spacing: AlohaMetrics.space2) {
            Button {
                onAction(.openProfile(displayed.account))
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space1) {
                        displayName(lineLimit: dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        botBadge
                    }
                    HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space1) {
                        handle(lineLimit: dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        if showsTimestamp {
                            Text(verbatim: "·")
                                .font(AlohaType.meta)
                                .foregroundStyle(palette.tertiaryLabel)
                                .accessibilityHidden(true)
                            postAge
                        }
                        postMarks
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsMoreMenu { moreMenu }
        }
    }

    /// The post's words for VoiceOver, from the same parse the body is drawn
    /// from — read synchronously, so the label is complete on the row's first
    /// layout without a task and an actor hop per row. A body too large to
    /// parse in place is read without its words until it scrolls back in.
    private var spokenBody: String? {
        RichTextCache.shared.immediateEntry(for: status)?.richText.plainText
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What Voice Control lets a person say to open this post: the name as
    /// shown, then the handle.
    private var inputLabels: [Text] {
        [
            Text(verbatim: displayed.account.bestDisplayName),
            Text(verbatim: displayed.account.acct),
        ]
    }

    private var avatarColumnWidth: Double {
        AvatarView.dimension(base: metrics.avatarSize, typeScale: typeScale)
    }

    // MARK: - Pieces

    private var contextLine: (symbol: String, text: Text, tint: Color)? {
        if let booster = status.booster {
            return (
                AlohaSymbol.boost,
                Text(
                    "Boosted by \(booster.bestDisplayName)", bundle: .module,
                    comment: "Timeline context line"),
                palette.boost
            )
        }
        if displayed.pinned {
            return (
                AlohaSymbol.pin, Text("Pinned", bundle: .module, comment: "Timeline context line"),
                palette.secondaryLabel
            )
        }
        if let replyTo = displayed.inReplyToAccountID {
            // A self-reply is a thread continuation, and Mastodon omits the
            // self-mention — so looking only in `mentions` made your own
            // threads read as unrelated top-level posts.
            if replyTo == displayed.account.id {
                return (
                    "text.append",
                    Text("Continued thread", bundle: .module, comment: "Timeline context line"),
                    palette.secondaryLabel
                )
            }
            if let mention = displayed.mentions.first(where: { $0.id == replyTo }) {
                return (
                    AlohaSymbol.reply,
                    Text(
                        "Replying to @\(mention.acct)", bundle: .module,
                        comment: "Timeline context line"),
                    palette.secondaryLabel
                )
            }
            // Replying to somebody this status does not name. Still worth
            // saying it is a reply.
            return (
                AlohaSymbol.reply,
                Text("Replying", bundle: .module, comment: "Timeline context line"),
                palette.secondaryLabel
            )
        }
        return nil
    }

    private func contextRow(_ context: (symbol: String, text: Text, tint: Color)) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            Image(systemName: context.symbol)
                .font(.caption)
            context.text
                .font(.caption)
                .lineLimit(1)
        }
        .foregroundStyle(context.tint)
        .padding(
            .leading,
            presentation == .timeline ? 0 : avatarColumnWidth + AlohaMetrics.space3)
    }

    /// Name, handle, age and badges on one line — until the text is an
    /// accessibility size, where one line has room for none of them and the
    /// name was cut to a letter or two. There the header stacks: the name in
    /// full, the handle under it, then the age and badges.
    @ViewBuilder
    private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                Button {
                    onAction(.openProfile(displayed.account))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space2) {
                            displayName(lineLimit: nil)
                            botBadge
                        }
                        handle(lineLimit: 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                HStack(spacing: AlohaMetrics.space2) { metaBadges }
            }
        } else {
            HStack(spacing: AlohaMetrics.space2) {
                Button {
                    onAction(.openProfile(displayed.account))
                } label: {
                    HStack(spacing: AlohaMetrics.space2) {
                        displayName(lineLimit: 1)
                        botBadge
                        handle(lineLimit: 1)
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: AlohaMetrics.space2)

                metaBadges
            }
        }
    }

    private func displayName(lineLimit: Int?) -> some View {
        EmojiLabel(
            displayed.account.bestDisplayName, emojis: displayed.account.emojis,
            relativeTo: .subheadline, lineLimit: lineLimit
        )
        .font(AlohaType.name)
        .foregroundStyle(palette.label)
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private var botBadge: some View {
        if displayed.account.bot {
            Image(systemName: "gearshape.2")
                .font(.caption2)
                .foregroundStyle(palette.tertiaryLabel)
                .accessibilityLabel(
                    Text("Automated account", bundle: .module, comment: "Bot badge"))
        }
    }

    /// The host shows whenever it differs from the reading account's, so two
    /// Alices stay distinguishable.
    private func handle(lineLimit: Int) -> some View {
        Text(displayed.account.qualifiedHandle(localHost: localHost))
            .font(AlohaType.meta)
            .foregroundStyle(
                presentation == .timeline ? palette.secondaryLabel : palette.tertiaryLabel
            )
            .lineLimit(lineLimit)
            .truncationMode(.middle)
    }

    /// The age and the marks a post carries about itself.
    @ViewBuilder
    private var metaBadges: some View {
        if showsTimestamp { postAge }
        postMarks
    }

    private var postAge: some View {
        PostAgeText(displayed.createdAt)
            .font(AlohaType.meta)
            .foregroundStyle(
                presentation == .timeline ? palette.secondaryLabel : palette.tertiaryLabel
            )
            .lineLimit(1)
    }

    private var postMarks: some View {
        HStack(spacing: AlohaMetrics.space2) {
            if displayed.isEdited {
                Image(systemName: AlohaSymbol.edit)
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryLabel)
                    .accessibilityLabel(Text("Edited", bundle: .module, comment: "Edited badge"))
            }

            // A quiet mark, never a warning or a judgement of the post.
            if isAIGenerated {
                Image(systemName: "wand.and.sparkles")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryLabel)
                    .accessibilityLabel(
                        Text("Made with AI", bundle: .module, comment: "AI-generated badge")
                    )
                    .help(Text("Made with AI", bundle: .module, comment: "AI-generated badge"))
            }

            visibilityBadge
        }
    }

    private var isAIGenerated: Bool {
        displayed.aiGenerated || displayed.mediaAttachments.contains(where: \.aiGenerated)
    }

    @ViewBuilder
    private var visibilityBadge: some View {
        switch displayed.visibility {
        case .private:
            Image(systemName: AlohaSymbol.lock).font(.caption2).foregroundStyle(
                palette.tertiaryLabel)
        case .direct:
            Image(systemName: AlohaSymbol.directVisibility).font(.caption2).foregroundStyle(
                palette.tertiaryLabel)
        case .unlisted:
            Image(systemName: "eye.slash").font(.caption2).foregroundStyle(palette.tertiaryLabel)
        case .public, .unknownCase:
            EmptyView()
        }
    }

    /// A content warning collapses the body **and** the media, both.
    private var spoilerRow: some View {
        Button {
            withAnimation(reduceMotion ? nil : AlohaMotion.fadeOut) {
                isSpoilerRevealed.toggle()
            }
            // Remembered for what is shared from outside the row, such as the
            // post drawn as a picture: only what the reader opened goes in it.
            RevealedContent.shared.setSpoiler(displayed.id, revealed: isSpoilerRevealed)
        } label: {
            HStack(spacing: AlohaMetrics.space2) {
                Image(systemName: AlohaSymbol.warning)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.secondaryLabel)
                EmojiLabel(
                    displayed.spoilerText, emojis: displayed.emojis, relativeTo: .subheadline,
                    lineLimit: nil
                )
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: isSpoilerRevealed ? "chevron.up" : "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.secondaryLabel)
            }
            .foregroundStyle(palette.label)
            .padding(.horizontal, AlohaMetrics.space3)
            .padding(.vertical, AlohaMetrics.space2 + 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.surfaceRaised,
                in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var statusBody: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            RichTextView(status: status, isSelectable: selectableText) { link in
                onAction(.followLink(link))
            }

            if !displayed.mediaAttachments.isEmpty {
                MediaGrid(
                    attachments: displayed.mediaAttachments,
                    isSensitive: displayed.sensitive,
                    policy: policy,
                    rowHeightLimit: presentation == .timeline
                        ? MediaGrid.timelineRowHeightLimit : nil
                ) { index in
                    onAction(.openMedia(status: displayed, index: index))
                }
            }

            if let poll = displayed.poll {
                PollView(poll: poll) { choices in
                    onAction(.vote(displayed, choices: choices))
                }
            }

            if displayed.mediaAttachments.isEmpty, let card = displayed.card, card.url != nil {
                StatusLinkCard(card: card, isSensitive: displayed.sensitive, policy: policy) {
                    onAction(.openCard(card))
                }
            }

            if let quoted = displayed.quotedStatus ?? fetchedQuote {
                QuotedStatusCard(
                    status: quoted, policy: policy,
                    verdict: filterVerdicts?.decision(for: quoted) ?? .show,
                    localHost: localHost
                ) {
                    onAction(.open(quoted))
                }
            } else if displayed.quoteID != nil, displayed.quote?.state != "revoked" {
                Color.clear.frame(height: 1)
                    .task(id: displayed.quoteID) { await fetchQuote() }
            }

            if displayed.quote?.state == "revoked" || displayed.quote?.state == "rejected" {
                Text("The quoted post was withdrawn.", bundle: .module, comment: "Quote state")
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.tertiaryLabel)
            }

            if let place = displayed.place { placeChip(place) }

            if displayed.archived == true { archivedBadge }

            if canReact || !(displayed.reactions ?? []).isEmpty {
                ReactionRow(reactions: displayed.reactions ?? [], canAdd: canReact) { name, isOn in
                    onAction(.react(status: status, name: name, add: !isOn))
                }
            }
        }
    }

    /// The four actions on one line, evenly spread; the counts the row only
    /// reports — quotes, dislikes, views — on a quiet line below when present.
    /// Compact rows keep their overflow menu at the end of the action strip.
    private var actionRow: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            HStack(spacing: 0) {
                actions
                if presentation == .compact, showsMoreMenu { moreMenu }
            }
            if hasCountMetrics {
                HStack(spacing: AlohaMetrics.space2) { countMetrics }
            }
        }
        .padding(.top, presentation == .timeline ? 0 : AlohaMetrics.space2)
        .animation(AlohaMotion.heart, value: displayed.favourited)
        .animation(AlohaMotion.settle, value: displayed.reblogged)
    }

    /// Whether the read-only line has anything on it, so an empty row is not
    /// given the space of one.
    private var hasCountMetrics: Bool {
        guard showsCounts else { return false }
        if displayed.mediaAttachments.contains(where: { $0.type.isPlayable }),
            displayed.dislikesCount > 0
        {
            return true
        }
        if let quotes = displayed.quotesCount, quotes > 0 { return true }
        if isOwn, let views = displayed.viewCount, views > 0 { return true }
        return false
    }

    /// Like, repost, comment, save — the app's one order, evenly spread.
    private var actions: some View {
        StatusActionStrip(status: status, showsCounts: showsCounts, prominence: .row) {
            onAction($0)
        }
    }

    /// The numbers a row reports but nobody can change from here.
    @ViewBuilder
    private var countMetrics: some View {
        // PeerTube's thumbs-down, only where a video carries one — and
        // **read-only**, because nothing can cast one from here.
        //
        // The server serialises `dislikes_count` and `disliked` on a video
        // status (`Stream::exportAsLocal`) and federates what PeerTube
        // sends, but no controller writes one: `DislikeService` is not
        // wired to a route. This was a button, and tapping it 404'd on
        // every federated PeerTube video. A count that says what the wider
        // network thinks is worth showing; a button that cannot work is
        // not (docs/06 §3).
        if showsCounts,
            displayed.mediaAttachments.contains(where: { $0.type.isPlayable }),
            displayed.dislikesCount > 0
        {
            HStack(spacing: AlohaMetrics.space1) {
                Image(systemName: "hand.thumbsdown")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(
                    "^[\(displayed.dislikesCount) dislike](inflect: true) elsewhere",
                    bundle: .module, comment: "Read-only dislike count on a federated video"
                )
                .font(.caption)
            }
            .foregroundStyle(palette.secondaryLabel)
            .accessibilityElement(children: .combine)
        }

        // Mastodon 4.5's quote count. A link rather than a number: the
        // posts quoting this one are a list worth opening.
        if showsCounts, let quotes = displayed.quotesCount, quotes > 0 {
            NavigationLink(value: Route.quotes(statusID: displayed.id)) {
                StatusMetric(
                    symbol: "quote.bubble",
                    count: quotes,
                    label: Text(
                        "^[\(quotes) quote](inflect: true)",
                        bundle: .module, comment: "Quote count on a post, opens the quotes"))
            }
            .buttonStyle(.plain)
        }

        // Who read it: only the author's own posts carry a value, and only
        // the author is shown it.
        if showsCounts, isOwn, let views = displayed.viewCount, views > 0 {
            StatusMetric(
                symbol: "eye",
                count: views,
                label: Text(
                    "^[\(views) view](inflect: true)",
                    bundle: .module, comment: "View count on your own post"))
        }
    }

    private var moreMenu: some View {
        Menu {
            // The four actions are the buttons just before this one.
            StatusMenu(status: status, includesActionStrip: false, onAction: onAction)
        } label: {
            Image(systemName: AlohaSymbol.more)
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .frame(width: 44, height: RowTargets.height)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(Text("More actions", bundle: .module, comment: "Status action"))
        .accessibilityInputLabels([
            Text("More actions", bundle: .module, comment: "Status action"),
            Text(
                "More", bundle: .module,
                comment: "Voice Control name for the post's More actions menu"),
        ])
        .alohaLargeContentViewer(
            symbol: AlohaSymbol.more,
            label: Text("More actions", bundle: .module, comment: "Status action"))
    }

    private func placeChip(_ place: Status.StatusPlace) -> some View {
        NavigationLink(value: Route.place(id: place.id)) {
            Label {
                Text(place.label)
            } icon: {
                Image(systemName: "mappin.and.ellipse")
            }
            .font(AlohaType.meta)
            .foregroundStyle(palette.secondaryLabel)
            .padding(.horizontal, AlohaMetrics.space2)
            .padding(.vertical, AlohaMetrics.space1)
            .background(palette.surfaceRaised, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(
                "Place: \(place.label)", bundle: .module,
                comment: "Accessibility label for a place chip"))
    }

    private var archivedBadge: some View {
        Label {
            Text("Archived", bundle: .module, comment: "Status badge")
        } icon: {
            Image(systemName: "archivebox")
        }
        .font(AlohaType.micro)
        .foregroundStyle(palette.tertiaryLabel)
    }

    /// Only when the server sent an id without the post. Cached per row; a
    /// failure leaves the row as it was rather than showing an error.
    private func fetchQuote() async {
        guard fetchedQuote == nil, let id = displayed.quoteID,
            let session = environment.session(for: windowAccountID)
        else { return }
        guard
            let quote = try? await session.client.decode(
                Status.self, from: Endpoint.statuses.status(id))
        else { return }
        // Its words parsed for the keyword filters before it is drawn, so
        // its verdict is decided off the main actor like the list's own.
        await filterVerdicts?.warm([quote])
        fetchedQuote = quote
    }

    private func filteredPlaceholder(_ title: String) -> some View {
        HStack(spacing: AlohaMetrics.space3) {
            Image(systemName: AlohaSymbol.sensitive)
                .foregroundStyle(palette.secondaryLabel)
            Text("Filtered: \(title)", bundle: .module, comment: "Row hidden by a keyword filter")
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
            Spacer()
            Button {
                withAnimation { isFilterRevealed = true }
            } label: {
                Text("Show anyway", bundle: .module, comment: "Reveal a filtered post")
            }
            .font(.footnote)
        }
        .padding(.vertical, AlohaMetrics.space3)
    }

    // MARK: - Accessibility

    /// The combined row replaces its children's labels, so the post itself has
    /// to be in here — a row that read only "Alice, 2 days ago" told VoiceOver
    /// nothing about what Alice said.
    private var accessibilityLabel: Text {
        let name = displayed.account.bestDisplayName
        let when = PostAge.spoken(displayed.createdAt)
        if displayed.hasContentWarning && !isSpoilerRevealed {
            let warned = String(
                localized: "\(name), \(when), content warning: \(displayed.spoilerText)",
                bundle: .module, comment: "Accessibility label for a status with a content warning")
            let parts = [warned, Self.spokenAudience(displayed.visibility)].compactMap(\.self)
            return Text(verbatim: parts.joined(separator: ". "))
        }
        var parts: [String] = []
        if let booster = status.booster {
            parts.append(
                String(
                    localized: "Boosted by \(booster.bestDisplayName)",
                    bundle: .module, comment: "Accessibility boost context"))
        }
        parts.append(
            String(
                localized: "\(name), \(when)", bundle: .module,
                comment: "Accessibility label for a status"))
        if let audience = Self.spokenAudience(displayed.visibility) { parts.append(audience) }
        if let body = spokenBody, !body.isEmpty { parts.append(body) }
        let media = displayed.mediaAttachments.count
        if media > 0 {
            // Agreement is only applied to attributed text; a plain string
            // would have the markup itself read out.
            parts.append(
                String(
                    AttributedString(
                        localized: "^[\(media) attachment](inflect: true)",
                        bundle: .module, comment: "Accessibility media count"
                    ).characters))
        }
        if displayed.poll != nil {
            parts.append(
                String(localized: "Poll", bundle: .module, comment: "Accessibility poll marker"))
        }
        if showsCounts,
            displayed.mediaAttachments.contains(where: { $0.type.isPlayable }),
            displayed.dislikesCount > 0
        {
            parts.append(
                String(
                    AttributedString(
                        localized: "^[\(displayed.dislikesCount) dislike](inflect: true) elsewhere",
                        bundle: .module, comment: "Read-only dislike count on a federated video"
                    ).characters))
        }
        return Text(verbatim: parts.joined(separator: ". "))
    }

    /// Who may see the post, where that is not everybody: the badge beside
    /// the name says it by its shape alone.
    nonisolated static func spokenAudience(
        _ visibility: AlohaModels.Visibility
    ) -> String? {
        switch visibility {
        case .private:
            String(
                localized: "Followers only", bundle: .module,
                comment: "Accessibility label part: who may see the post")
        case .direct:
            String(
                localized: "Direct message", bundle: .module,
                comment: "Accessibility label part: who may see the post")
        case .public, .unlisted, .unknownCase: nil
        }
    }

    /// Whoever wrote it, in any list: `isOwn` is only passed by some.
    private var isReadersOwn: Bool {
        isOwn
            || environment.session(for: windowAccountID)?.snapshot.serverAccountID
                == displayed.account.id
    }

    @ViewBuilder
    private var accessibilityActions: some View {
        Button {
            onAction(.reply(status))
        } label: {
            Text("Reply", bundle: .module, comment: "Accessibility action")
        }
        Button {
            onAction(.boost(status))
        } label: {
            Text(verbatim: StatusActionNames.boost(isOn: displayed.reblogged))
        }
        Button {
            onAction(.favourite(status))
        } label: {
            Text(verbatim: StatusActionNames.like(isOn: displayed.favourited))
        }
        Button {
            onAction(.bookmark(status))
        } label: {
            Text(verbatim: StatusActionNames.bookmark(isOn: displayed.bookmarked))
        }
        Button {
            onAction(.openProfile(displayed.account))
        } label: {
            Text("Open profile", bundle: .module, comment: "Accessibility action")
        }
        if !isReadersOwn {
            Button {
                onAction(.report(status))
            } label: {
                Text("Report", bundle: .module, comment: "Accessibility action")
            }
        }
    }
}

/// A quoted post inside the quoting one: who, when, an excerpt, and the first
/// picture. Tapping opens the quoted post's thread.
///
/// The quote is a post of its own and is read under the same rules as the
/// one quoting it. It used to collapse only its text: the first picture was
/// drawn whatever the post's content warning, its sensitive flag or the
/// reader's media policy said, and no filter ever looked at it — so a post
/// somebody had filtered away came back inside anyone's quote of it.
struct QuotedStatusCard: View {
    @Environment(\.alohaPalette) private var palette

    let status: Status
    let policy: SensitiveMediaPolicy
    /// What the reader's filters say about the quoted post, in the context
    /// of the list it is drawn in.
    var verdict: FilterEvaluator.Decision = .show
    let localHost: String?
    let onOpen: () -> Void

    @State private var isFilterRevealed = false

    var body: some View {
        switch verdict {
        case .hide:
            // Hidden means not shown — not one tap away. Saying that something
            // was here keeps the quoting post from reading as if it pointed
            // at nothing.
            notice(
                Text(
                    "Quoted post hidden by a filter", bundle: .module,
                    comment: "Quote removed by a hide filter"))
        case .warn(let title) where !isFilterRevealed:
            notice(
                Text(
                    "Filtered: \(title)", bundle: .module, comment: "Row hidden by a keyword filter"
                )
            ) {
                Button {
                    withAnimation { isFilterRevealed = true }
                } label: {
                    Text("Show anyway", bundle: .module, comment: "Reveal a filtered post")
                }
                .font(.footnote)
            }
        case .show, .warn:
            card
        }
    }

    private func notice(
        _ text: Text, @ViewBuilder action: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(spacing: AlohaMetrics.space3) {
            Image(systemName: AlohaSymbol.sensitive)
                .foregroundStyle(palette.secondaryLabel)
                .accessibilityHidden(true)
            text
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
            Spacer(minLength: 0)
            action()
        }
        .padding(AlohaMetrics.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                .strokeBorder(palette.separator, lineWidth: 1)
        )
    }

    /// A content warning collapses the media with the words, as it does on
    /// the post itself; a sensitive picture is covered, or not drawn, as the
    /// reader's policy says. The card has no reveal of its own — opening the
    /// post is one tap, and the post has both.
    nonisolated static func showsMedia(of status: Status, policy: SensitiveMediaPolicy) -> Bool {
        guard !status.hasContentWarning else { return false }
        return !(status.sensitive && !policy.drawsAtAll)
    }

    private var card: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                HStack(spacing: AlohaMetrics.space2) {
                    AvatarView(account: status.account, size: 22)
                    Text(status.account.bestDisplayName)
                        .font(AlohaType.name)
                        .lineLimit(1)
                    Text(status.account.qualifiedHandle(localHost: localHost))
                        .font(AlohaType.meta)
                        .foregroundStyle(palette.tertiaryLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(PostAge.short(status.createdAt))
                        .font(AlohaType.meta)
                        .foregroundStyle(palette.tertiaryLabel)
                }

                if status.hasContentWarning {
                    Label {
                        Text(status.spoilerText)
                    } icon: {
                        Image(systemName: AlohaSymbol.warning)
                    }
                    .font(.footnote.weight(.medium))
                } else {
                    RichTextView(status: status, lineLimit: 4)
                        .font(.subheadline)
                }

                if Self.showsMedia(of: status, policy: policy),
                    let first = status.mediaAttachments.first
                {
                    SensitiveThumbnail(
                        attachment: first, isSensitive: status.sensitive, policy: policy
                    )
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(maxHeight: 160)
                    .clipShape(
                        RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                    )
                }
            }
            .padding(AlohaMetrics.space3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                    .strokeBorder(palette.separator, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(
                "Quoted post by \(status.account.bestDisplayName)",
                bundle: .module, comment: "Accessibility label for a quote card")
        )
        .accessibilityIdentifier("quotedStatus.\(status.id)")
    }
}

/// Two rows are the same row when they would draw the same thing.
///
/// `onAction` is left out on purpose. A closure cannot be compared, so a
/// list whose rows each carry one had SwiftUI treat every visible row as
/// changed whenever the list's body ran — a refresh that touched one post
/// re-evaluated all of them. The closure a list hands its rows routes to the
/// shell and does not change while the row is on screen. A list opts in with
/// `.equatable()` (`TimelineView`). The row's own state and environment still
/// redraw it as before.
extension StatusRow: @MainActor Equatable {
    public static func == (lhs: StatusRow, rhs: StatusRow) -> Bool {
        lhs.status == rhs.status
            && lhs.policy == rhs.policy
            && lhs.localHost == rhs.localHost
            && lhs.filterWarning == rhs.filterWarning
            && lhs.showActions == rhs.showActions
            && lhs.showsContextLine == rhs.showsContextLine
            && lhs.canReact == rhs.canReact
            && lhs.isOwn == rhs.isOwn
            && lhs.showsCounts == rhs.showsCounts
            && lhs.selectableText == rhs.selectableText
            && lhs.showsTimestamp == rhs.showsTimestamp
            && lhs.showsOwnMarker == rhs.showsOwnMarker
            && lhs.showsMoreMenu == rhs.showsMoreMenu
            && lhs.presentation == rhs.presentation
    }
}

public enum StatusRowAction: Sendable {
    case open(Status)
    /// A look at the post without leaving the list: Space on the Mac, the
    /// way Quick Look works in the Finder.
    case peek(Status)
    /// The watch page rather than the thread: player first, comments under it.
    case watch(Status)
    /// Opens the composer answering the post. `draft` is what was already
    /// written for it — in a thread's reply bar — mentions included, so the
    /// composer opens on it rather than starting again.
    case reply(Status, draft: String = "")
    case boost(Status)
    case favourite(Status)
    case bookmark(Status)
    case openProfile(Account)
    case openMedia(status: Status, index: Int)
    case openCard(Card)
    case followLink(RichText.Link)
    case vote(Status, choices: [Int])
    case react(status: Status, name: String, add: Bool)
    case report(Status)
    case share(Status)
    case translate(Status)
    case edit(Status)
    case delete(Status)
    /// Opens the post's words in a fresh composer; the original is deleted
    /// only once the new one posts (docs/07 §8).
    case redraft(Status)
    case muteConversation(Status)
    case block(Account)
    case mute(Account)

    // Nextcloud Social extras.
    /// Archive or unarchive: off the profile, not deleted (Pixelfed's notion).
    case archive(Status)
    /// Pin to, or unpin from, the profile.
    case pin(Status)
    /// PeerTube's thumbs-down on a video.
    case dislike(Status)
    /// Open the composer quoting this post.
    case quote(Status)
    /// Where the post got to, server by server (author only).
    case showDelivery(Status)
    case showEditHistory(Status)
    /// Who may quote this post, and detaching quotes already made.
    case quoteControls(Status)
    /// Tag people in the photo.
    case tagPeople(Status)
    case addToCollection(Status)
    case addToList(Account)
    /// Who may reply to a post of the reader's own (Aloha Social).
    case setReplyPolicy(Status, ReplyPolicy)
    /// Hide, or show again, a reply to one of the reader's own posts.
    case hideReply(Status)
    /// Draw the post as a picture and share that (`ShareImageSheet`).
    case shareImage(Status)
    /// Read a long post, or the link it shares, in the calm reader layout.
    case read(Status)
}
