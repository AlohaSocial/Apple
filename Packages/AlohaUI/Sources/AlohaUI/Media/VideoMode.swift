// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

/// Long-form video the way a video app lays it out: a Continue Watching shelf,
/// then 16:9 thumbnails — one after another on a phone, several side by side
/// on a wider screen — each with the channel avatar, a two-line title and a
/// byline. Tapping opens the watch page.
public struct VideoModeView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass

    private let session: AccountSession
    private let source: TimelineSource
    private let onAction: (StatusRowAction) -> Void

    @State private var model: TimelineModel
    @State private var continueWatching: [ContinueWatchingItem] = []
    @State private var watched: [String: Double] = [:]

    public init(
        session: AccountSession, source: TimelineSource,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.init(session: session, source: source, models: nil, onAction: onAction)
    }

    /// The shell's feed, whose model it keeps across a shell swap (`FeedModels`).
    init(
        session: AccountSession, source: TimelineSource, models: FeedModels?,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.session = session
        self.source = source
        self.onAction = onAction
        _model = State(
            initialValue: TimelineModel.kept(
                for: TimelineKey(mode: .video, source: source), session: session, in: models))
    }

    private var statuses: [Status] {
        model.rows.compactMap(\.status).filter { status in
            status.displayed.mediaAttachments.contains(where: { $0.isVideo })
        }
    }

    /// Cards run edge to edge on a phone, and sit in a padded grid elsewhere.
    private var isCompact: Bool {
        #if os(iOS)
            sizeClass == .compact
        #else
            false
        #endif
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AlohaMetrics.space5) {
                FeedLoadNotice(model: model, isEmpty: statuses.isEmpty)
                if !continueWatching.isEmpty { continueShelf }

                cardContainer {
                    ForEach(statuses) { status in
                        VideoCard(
                            status: status,
                            policy: session.settings.sensitiveMediaPolicy,
                            localHost: session.snapshot.instanceHost,
                            progress: watched[status.displayed.id],
                            isEdgeToEdge: isCompact,
                            showsCounts: session.settings.showPopularityCounts,
                            onAction: onAction
                        )
                        .alohaHoverLift()
                        .onAppear {
                            if status.id == statuses.last?.id {
                                Task { await model.loadOlder() }
                            }
                        }
                    }
                }
                .scrollTargetLayout()

                if statuses.isEmpty && model.hasSettledLoading { emptyState }
            }
            .padding(.horizontal, isCompact ? 0 : AlohaMetrics.space4)
            .padding(.vertical, AlohaMetrics.space3)

            // Outside the grid, so it is not a tile, and lazy, so it asks for
            // the next page as it scrolls into view: a page the video filter
            // emptied added no card, and with no card appearing nothing
            // asked for the page after it.
            LazyVStack {
                if model.canLoadOlder || model.isPagingOlder {
                    OlderPostsFooter(isLoading: model.isPagingOlder) {
                        Task { await model.loadOlder() }
                    }
                }
            }
        }
        .keepsFeedPlace(model)
        .background(palette.background)
        .toolbar {
            // Your channels: the PeerTube notion of what a video belongs to.
            if session.capabilities.isNextcloudSocial {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(value: Route.channels) {
                        Label {
                            Text(
                                "Your channels", bundle: .module,
                                comment: "Video mode toolbar action")
                        } icon: {
                            Image(systemName: "tv")
                        }
                    }
                    .accessibilityLabel(
                        Text("Your channels", bundle: .module, comment: "Video mode toolbar action")
                    )
                }
            }
        }
        .alohaRefreshable {
            await model.refresh()
            await loadContinueWatching()
        }
        .task {
            await model.appear()
            await loadContinueWatching()
        }
    }

    /// A column on a phone; a grid of tiles wherever the screen is wider —
    /// an iPad or the Mac — where one video across the window was a single
    /// cropped frame the height of the screen. A shelf of things to choose
    /// from belongs there instead, and the grid fills however many columns
    /// the width holds.
    @ViewBuilder
    private func cardContainer(@ViewBuilder content: () -> some View) -> some View {
        #if os(macOS)
            videoGrid(minimum: 280, content: content)
        #else
            if isCompact {
                LazyVStack(spacing: AlohaMetrics.space5, content: content)
            } else {
                videoGrid(minimum: 240, content: content)
            }
        #endif
    }

    private func videoGrid(
        minimum: CGFloat, @ViewBuilder content: () -> some View
    ) -> some View {
        LazyVGrid(
            columns: [
                GridItem(
                    .adaptive(minimum: minimum, maximum: 460), spacing: AlohaMetrics.space4,
                    alignment: .top)
            ],
            alignment: .leading, spacing: AlohaMetrics.space5, content: content)
    }

    private var continueShelf: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Text("Continue watching", bundle: .module, comment: "Video mode shelf")
                .font(AlohaType.section)
                .padding(.horizontal, isCompact ? AlohaMetrics.space3 : 0)

            ScrollView(.horizontal) {
                HStack(spacing: AlohaMetrics.space3) {
                    ForEach(continueWatching) { item in
                        if let status = item.status {
                            Button {
                                onAction(.watch(status))
                            } label: {
                                continueCard(status, fraction: item.fraction)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    Task { await forget(item) }
                                } label: {
                                    Text(
                                        "Remove from Continue Watching", bundle: .module,
                                        comment: "Video action")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, isCompact ? AlohaMetrics.space3 : 0)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func continueCard(_ status: Status, fraction: Double) -> some View {
        let attachment = status.displayed.mediaAttachments.first(where: { $0.isVideo })

        return VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            ZStack(alignment: .bottom) {
                RemoteImage(url: attachment?.previewURL, blurhash: attachment?.blurhash)
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(width: 220, height: 124)
                    .clipShape(
                        RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                    )

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.black.opacity(0.4))
                        Rectangle()
                            .fill(palette.accent)
                            .frame(width: proxy.size.width * fraction)
                    }
                }
                .frame(height: 3)
            }
            .frame(width: 220)

            Text(VideoTitle.of(status))
                .font(.caption.weight(.medium))
                .lineLimit(2)
                .frame(width: 220, alignment: .leading)
            Text(status.displayed.account.bestDisplayName)
                .font(.caption2)
                .foregroundStyle(palette.secondaryLabel)
                .lineLimit(1)
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: FeedMode.video.symbolName,
            title: Text("No videos yet", bundle: .module, comment: "Empty Video mode"),
            message: session.capabilities.onlyVideoFilter
                ? Text(
                    "Follow someone who posts video.", bundle: .module,
                    comment: "Empty Video detail")
                : Text(
                    "This server can't filter by media type, so results may be sparse.",
                    bundle: .module, comment: "Empty mode explanation")
        )
        .padding(.top, AlohaMetrics.space6)
    }

    /// Excludes anything barely started and anything finished — the server
    /// drops those itself, and the client mirrors it.
    private func loadContinueWatching() async {
        if session.capabilities.watchPositions {
            continueWatching =
                (try? await session.client.decode(
                    LossyArray<ContinueWatchingItem>.self,
                    from: Endpoint.video.continueWatching()))?.elements ?? []
        }
        // Locally remembered, so a card still shows the bar it had before the
        // shelf got a chance to load — or while the server refuses to.
        watched =
            ((try? await session.supportStore.watchFractions(accountID: session.id)) ?? [:])
    }

    private func forget(_ item: ContinueWatchingItem) async {
        continueWatching.removeAll { $0.id == item.id }
        _ = try? await session.client.send(Endpoint.video.forgetWatched(item.statusID))
    }
}

/// The one rule for what a video is called: its content warning if it has
/// one, else the first line of the body, else a placeholder.
enum VideoTitle {
    static func of(_ status: Status) -> String {
        let target = status.displayed
        if !target.spoilerText.isEmpty { return target.spoilerText }
        let plain = StatusHTMLParser().plainText(target.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let first = plain.split(separator: "\n").first.map(String.init) ?? plain
        return first.isEmpty
            ? String(localized: "Untitled video", bundle: .module, comment: "Video with no text")
            : first
    }
}

/// A 16:9 thumbnail with a duration badge and a watched-progress bar, then
/// the channel avatar, the title and a byline.
public struct VideoCard: View {
    @Environment(\.alohaPalette) private var palette

    private let status: Status
    private let policy: SensitiveMediaPolicy
    private let localHost: String?
    private let progress: Double?
    private let isEdgeToEdge: Bool
    private let showsCounts: Bool
    private let onAction: (StatusRowAction) -> Void

    public init(
        status: Status, policy: SensitiveMediaPolicy, localHost: String?,
        progress: Double?, isEdgeToEdge: Bool = false,
        showsCounts: Bool = true,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.status = status
        self.policy = policy
        self.localHost = localHost
        self.progress = progress
        self.isEdgeToEdge = isEdgeToEdge
        self.showsCounts = showsCounts
        self.onAction = onAction
    }

    private var target: Status { status.displayed }

    public var body: some View {
        let attachment = target.mediaAttachments.first(where: { $0.isVideo })
        let isCovered = target.sensitive && !policy.allowsAutomaticReveal

        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            Button {
                onAction(.watch(status))
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    RemoteImage(
                        url: attachment?.displayImageURL,
                        blurhash: attachment?.blurhash,
                        accessibilityText: attachment?.description
                    )
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .overlay { if isCovered { Rectangle().fill(.ultraThinMaterial) } }

                    if let duration = attachment?.duration {
                        Text(
                            Duration.fromServer(seconds: duration),
                            format: .time(pattern: .minuteSecond)
                        )
                        .font(AlohaType.micro.monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            .black, in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .foregroundStyle(.white)
                        .padding(AlohaMetrics.space2)
                    }

                    if let progress {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(.black.opacity(0.4))
                                Rectangle()
                                    .fill(palette.accent)
                                    .frame(width: proxy.size.width * progress)
                            }
                        }
                        .frame(height: 3)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: isEdgeToEdge ? 0 : AlohaMetrics.cornerMedium,
                        style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text("Play \(VideoTitle.of(status))", bundle: .module, comment: "Video card action")
            )

            HStack(alignment: .top, spacing: AlohaMetrics.space3) {
                Button {
                    onAction(.openProfile(target.account))
                } label: {
                    AvatarView(account: target.account, size: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text(
                        "Profile of \(target.account.bestDisplayName)",
                        bundle: .module, comment: "Accessibility label for an avatar button"))

                Button {
                    onAction(.watch(status))
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(VideoTitle.of(status))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .multilineTextAlignment(.leading)
                        byline
                            .font(.caption)
                            .foregroundStyle(palette.secondaryLabel)
                            .lineLimit(1)
                    }

                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    StatusMenu(status: status, onAction: onAction)
                } label: {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(90))
                        .foregroundStyle(palette.secondaryLabel)
                        // A bare symbol is an 18×6pt target; 44×44 is the floor.
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel(
                    Text("More actions", bundle: .module, comment: "Video card action"))
            }
            .padding(.horizontal, isEdgeToEdge ? AlohaMetrics.space3 : 0)
        }
        .contentShape(Rectangle())
        .alohaHoverTarget(RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium))
    }

    /// "Alice · 12 favourites · 2d", the way a video app writes its byline.
    /// Built from `Text` pieces because the plural markup is resolved only
    /// when `Text` renders it.
    private var byline: Text {
        let name = Text(target.account.bestDisplayName)
        let age = Text(PostAge.short(target.createdAt))
        if showsCounts, target.favouritesCount > 0 {
            let count = Text(
                "^[\(target.favouritesCount) favorite](inflect: true)",
                bundle: .module, comment: "Video byline count")
            return Text(
                "\(name) · \(count) · \(age)", bundle: .module, comment: "Video byline with a count"
            )
        }
        return Text("\(name) · \(age)", bundle: .module, comment: "Video byline")
    }
}
