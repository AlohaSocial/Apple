// SPDX-License-Identifier: MIT

import AVKit
import AlohaDesign
import AlohaHTML
import AlohaModels
import AlohaNetwork
import SwiftUI
import TipKit

/// The photo app people already know: a stories rail, then one post after
/// another — header, picture, action row, likes, caption. A square grid is a
/// tap away for browsing; the toggle is remembered.
public struct PhotosModeView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.mediaTransition) private var mediaTransition

    private let session: AccountSession
    private let source: TimelineSource
    private let onAction: (StatusRowAction) -> Void

    @State private var model: TimelineModel
    // Start with the photo feed; preserve a layout the person explicitly chose.
    @AppStorage("aloha.photosLayout") private var layout: Layout = Layout.initial
    @State private var stories: [Story] = []
    #if os(macOS)
        @State private var gridWidth: CGFloat = 0
    #endif
    @State private var playingStoriesFrom: Int?

    enum Layout: String, CaseIterable {
        case feed, grid

        /// What a person sees before they have chosen. A phone reads one
        /// picture at a time; a Mac window has room to show a wall of them,
        /// and one picture per screen wastes it.
        static var initial: Layout {
            #if os(macOS)
                .grid
            #else
                .feed
            #endif
        }
    }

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
                for: TimelineKey(mode: .photos, source: source), session: session, in: models))
    }

    public var body: some View {
        Group {
            switch layout {
            case .feed: feed
            case .grid: grid
            }
        }
        .background(palette.background)
        .safeAreaBar(edge: .top, spacing: 0) {
            if model.errorMessage != nil || model.isOffline {
                FeedLoadNotice(model: model, isEmpty: statuses.isEmpty)
            }
        }
        .toolbar {
            ToolbarItem(placement: layoutPlacement) { layoutMenu }
        }
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await model.appear()
            await loadStories()
        }
        .alohaRefreshable {
            await model.refresh()
            await loadStories()
        }
        .fullScreenCoverIfAvailable(
            item: Binding(
                get: { playingStoriesFrom.map { StoryStart(index: $0) } },
                set: { playingStoriesFrom = $0?.index })
        ) { start in
            StoryPlayer(stories: stories, startIndex: start.index, session: session)
        }
    }

    /// Beside the account menu on a phone or iPad: the trailing side already
    /// holds Search, Direct messages and New post, and a fourth there was
    /// folded into an overflow menu where nobody would look for it.
    private var layoutPlacement: ToolbarItemPlacement {
        #if os(iOS)
            .topBarLeading
        #else
            .primaryAction
        #endif
    }

    /// Everything this page lets a reader change, in one menu beside the
    /// account: the layout, a refresh, and whether numbers are drawn at all.
    /// A second menu on the trailing edge was folded into the system's
    /// overflow, where a menu cannot render — it appeared as a "…" that opened
    /// nothing. One real menu is better than two, one of them dead.
    private var layoutMenu: some View {
        Menu {
            Picker(selection: $layout) {
                ForEach(Layout.allCases, id: \.rawValue) { option in
                    Label(title(for: option), systemImage: symbolName(for: option))
                        .tag(option)
                }
            } label: {
                Text("Layout", bundle: .module, comment: "Photos layout picker")
            }
            .pickerStyle(.inline)

            Divider()

            Button {
                Task {
                    await model.refresh()
                    await loadStories()
                }
            } label: {
                Label {
                    Text("Refresh", bundle: .module, comment: "Photos menu action")
                } icon: {
                    Image(systemName: AlohaSymbol.refresh)
                }
            }

            Toggle(isOn: showsNumbers) {
                Label {
                    Text("Show the numbers", bundle: .module, comment: "Photos menu setting")
                } icon: {
                    Image(systemName: "number")
                }
            }
        } label: {
            Image(systemName: symbolName(for: layout))
        }
        .accessibilityLabel(Text("Photo layout", bundle: .module, comment: "Photos layout menu"))
        .help(Text("Photo layout", bundle: .module, comment: "Photos layout menu"))
        .accessibilityValue(Text(title(for: layout)))
    }

    private func title(for layout: PhotosModeView.Layout) -> String {
        switch layout {
        case .feed: String(localized: "Feed", bundle: .module, comment: "Photos layout")
        case .grid: String(localized: "Grid", bundle: .module, comment: "Photos layout")
        }
    }

    private func symbolName(for layout: PhotosModeView.Layout) -> String {
        switch layout {
        case .feed: "rectangle.grid.1x2"
        case .grid: "square.grid.3x3"
        }
    }

    private var showsNumbers: Binding<Bool> {
        Binding(
            get: { session.settings.showPopularityCounts },
            set: { value in
                // The server's switch too, as in Settings, so the next
                // refresh does not put it back.
                Task { await session.setShowsCounts(value) }
            })
    }

    /// Mastodon's home timeline ignores `only_media`, so a text-only status
    /// can arrive here; a blank tile is never the right way to show one.
    private var statuses: [Status] {
        model.rows.compactMap(\.status).filter { !$0.displayed.mediaAttachments.isEmpty }
    }

    // MARK: - Feed

    private var feed: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if session.capabilities.stories {
                    storyCarousel
                    Divider()
                }

                if !statuses.isEmpty {
                    AlohaHint(
                        id: "photos-double-tap",
                        symbol: AlohaSymbol.favourite,
                        title: PhotosHintText.title,
                        message: PhotosHintText.message
                    )
                    .padding(AlohaMetrics.space3)
                }

                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(minimum: 380), spacing: AlohaMetrics.space4, alignment: .top)
                    ], spacing: 0
                ) {
                    ForEach(statuses) { status in
                        PhotoPostCard(
                            status: status,
                            policy: session.settings.sensitiveMediaPolicy,
                            localHost: session.snapshot.instanceHost,
                            showsCounts: session.settings.showPopularityCounts,
                            onAction: onAction
                        )
                        .onAppear {
                            Task { await model.prefetchOlder(near: status.id) }
                            model.prefetchMedia(around: status.id)
                        }
                    }

                }.scrollTargetLayout()
                loadingIndicator
                if statuses.isEmpty && model.hasSettledLoading {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity)
        }
        .keepsFeedPlace(model)
        .accessibilityIdentifier("photos.feed")
    }

    // MARK: - Grid

    static let gutter: Double = 1.5

    /// As many square columns as the width holds. A photo grid is the one
    /// surface that wants more width, not less, and a fixed count was wrong
    /// at both ends: six columns on an iPad in a narrow Stage Manager window,
    /// six on a Mac window as wide as the screen. A tile no smaller than
    /// 110pt gives a phone its three and lets everything wider fill.
    static var columns: [GridItem] {
        #if os(macOS)
            // Larger on the Mac, where the window is wide and the pointer
            // precise: a tile is something to look at before it is opened.
            [GridItem(.adaptive(minimum: 180, maximum: 320), spacing: gutter)]
        #else
            [GridItem(.adaptive(minimum: 110, maximum: 240), spacing: gutter)]
        #endif
    }

    private var grid: some View {
        ScrollView {
            #if os(macOS)
                // A strip on the Mac, not a band: the rings are a way in to
                // the stories, and at a phone's size they took a fifth of the
                // window before the first picture.
                if session.capabilities.stories {
                    storyCarousel
                        .scaleEffect(0.78, anchor: .topLeading)
                        .frame(height: 92, alignment: .top)
                }
                masonry
            #else
                if session.capabilities.stories { storyCarousel }

                LazyVGrid(columns: Self.columns, spacing: Self.gutter) {
                    ForEach(statuses) { status in
                        cell(status, opensPost: true)
                            .aspectRatio(1, contentMode: .fit)
                            // Square tiles, so a square lift (visionOS).
                            .alohaHoverLift(scale: 1.015, cornerRadius: 0)
                            .onAppear {
                                Task { await model.prefetchOlder(near: status.id) }
                                model.prefetchMedia(around: status.id)
                            }
                    }
                }
                .scrollTargetLayout()
            #endif

            // Lazy, so the footer asks for the next page as it scrolls into
            // view rather than the moment the grid is built.
            LazyVStack { loadingIndicator }
            if statuses.isEmpty && model.hasSettledLoading { emptyState }
        }
        #if !os(macOS)
            .keepsFeedPlace(model)
        #endif
    }

    #if os(macOS)
        /// The Mac's wall of pictures: columns of tiles in their own shapes,
        /// a little apart, rather than a sheet of square crops edge to edge.
        ///
        /// Each picture goes to whichever column is shortest so far, so the
        /// columns end near level and the order still reads across.
        private var masonry: some View {
            let columns = Self.masonryColumns(
                statuses, count: max(2, Int(gridWidth / 250)))
            return HStack(alignment: .top, spacing: Self.masonryGap) {
                ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                    LazyVStack(spacing: Self.masonryGap) {
                        ForEach(column) { status in
                            let aspect = Self.aspect(of: status)
                            cell(status, aspect: aspect)
                                .aspectRatio(aspect, contentMode: .fit)
                                .clipShape(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .alohaHoverLift(scale: 1.015)
                                .onAppear {
                                    Task { await model.prefetchOlder(near: status.id) }
                                    model.prefetchMedia(around: status.id)
                                }
                        }
                    }
                }
            }
            .padding(.horizontal, Self.masonryGap)
            .padding(.top, AlohaMetrics.space2)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: { width in
                gridWidth = width
            }
        }

        static let masonryGap: CGFloat = 10

        /// Width over height, from what the server said about the picture,
        /// kept between a tall portrait and a wide landscape so one panorama
        /// is not a sliver and one screenshot is not a column.
        nonisolated static func aspect(of status: Status) -> Double {
            let original = status.displayed.mediaAttachments.first?.meta?.original
            var aspect = original?.aspect ?? 0
            if aspect <= 0, let width = original?.width, let height = original?.height, height > 0 {
                aspect = Double(width) / Double(height)
            }
            return aspect > 0 ? min(max(aspect, 0.62), 1.9) : 1
        }

        nonisolated static func masonryColumns(_ statuses: [Status], count: Int) -> [[Status]] {
            var columns = Array(repeating: [Status](), count: max(count, 1))
            var heights = Array(repeating: 0.0, count: max(count, 1))
            for status in statuses {
                let shortest = heights.indices.min { heights[$0] < heights[$1] } ?? 0
                columns[shortest].append(status)
                heights[shortest] += 1 / aspect(of: status)
            }
            return columns
        }
    #endif

    /// A tap opens the post — on the iPad that is the detail column beside
    /// the grid — and the media viewer stays a context-menu away. The Mac's
    /// masonry keeps the viewer on the tap itself, where a click on a wall
    /// of pictures means "show me this one".
    private func cell(_ status: Status, aspect: Double = 1, opensPost: Bool = false) -> some View {
        let attachments = status.displayed.mediaAttachments
        let first = attachments.first
        let isCovered =
            status.displayed.sensitive
            && !session.settings.sensitiveMediaPolicy.allowsAutomaticReveal

        return Button {
            if opensPost {
                onAction(.open(status.displayed))
            } else {
                onAction(.openMedia(status: status.displayed, index: 0))
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                GalleryImage(attachments: attachments)
                    .aspectRatio(aspect, contentMode: .fill)
                    .overlay {
                        if isCovered { Rectangle().fill(.ultraThinMaterial) }
                    }

                if attachments.count > 1 {
                    Image(systemName: "square.on.square.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(6)
                        .shadow(radius: 2)
                        .accessibilityLabel(
                            Text(
                                "^[\(attachments.count) photo](inflect: true)",
                                bundle: .module, comment: "Multi-image badge"))
                } else if first?.type.isPlayable == true {
                    Image(systemName: AlohaSymbol.play)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(6)
                        .shadow(radius: 2)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
        }
        .buttonStyle(.plain)
        // The pointer's answer on the iPad and visionOS: the system's own
        // highlight in the tile's shape, the same one native grids draw.
        .alohaHoverTarget(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .contextMenu {
            if opensPost {
                Button {
                    onAction(.openMedia(status: status.displayed, index: 0))
                } label: {
                    Label {
                        Text(
                            "Open media", bundle: .module,
                            comment: "Photos grid item action")
                    } icon: {
                        Image(systemName: "photo")
                    }
                }
            } else {
                Button {
                    onAction(.open(status.displayed))
                } label: {
                    Label {
                        Text(
                            "Open post", bundle: .module,
                            comment: "Photos grid item action")
                    } icon: {
                        Image(systemName: "arrow.up.right.square")
                    }
                }
            }
        }
        .mediaTransitionSource(id: first?.id ?? status.id, in: mediaTransition)
    }

    // MARK: - Stories

    /// Yours first, then everybody else's in the order the server ranked them.
    private var ownStories: [Story] {
        stories.filter { $0.account.id == session.snapshot.serverAccountID }
    }

    private var othersStories: [Story] {
        stories.filter { $0.account.id != session.snapshot.serverAccountID }
    }

    private var storyCarousel: some View {
        ScrollView(.horizontal) {
            HStack(spacing: AlohaMetrics.space3) {
                StoryComposerTile(
                    session: session, ownStories: ownStories,
                    onPlay: {
                        if let first = ownStories.first,
                            let index = stories.firstIndex(where: { $0.id == first.id })
                        {
                            playingStoriesFrom = index
                        }
                    },
                    onPosted: { Task { await loadStories() } })

                ForEach(othersStories) { story in
                    Button {
                        if let index = stories.firstIndex(where: { $0.id == story.id }) {
                            playingStoriesFrom = index
                        }
                    } label: {
                        VStack(spacing: AlohaMetrics.space1) {
                            AvatarView(account: story.account, size: 60)
                                .padding(3)
                                .overlay(
                                    Circle().strokeBorder(
                                        story.seen
                                            ? AnyShapeStyle(palette.separator)
                                            : AnyShapeStyle(storyRing),
                                        lineWidth: story.seen ? 1 : 2.5))
                            Text(story.account.username)
                                .font(.caption2)
                                .lineLimit(1)
                                .frame(maxWidth: 66)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        story.seen
                            ? Text(
                                "Short from \(story.account.bestDisplayName)",
                                bundle: .module, comment: "Story rail tile")
                            : Text(
                                "New short from \(story.account.bestDisplayName)",
                                bundle: .module, comment: "Story rail tile"))
                }
            }
            .padding(.horizontal, AlohaMetrics.space3)
            .padding(.vertical, AlohaMetrics.space2)
        }
        .scrollIndicators(.hidden)
    }

    /// The unseen ring is a sweep through the accent rather than a flat line.
    private var storyRing: AngularGradient {
        AngularGradient(
            colors: [palette.accent, palette.favourite, palette.accent],
            center: .center)
    }

    /// Expect this to be sparse. Pixelfed only fans stories out to instances it
    /// has identified as Pixelfed, so stories from Pixelfed accounts do not
    /// arrive here at all — an empty carousel is not an error (docs/06 §6).
    ///
    /// The rail is shown once there is a server that serves stories at all,
    /// so the composer tile is there before anybody has posted one.
    private func loadStories() async {
        guard session.capabilities.stories else { return }
        let carousel =
            (try? await session.client.decode(StoryCarousel.self, from: Endpoint.stories.carousel))
            ?? StoryCarousel()
        let mine = session.snapshot.serverAccountID
        var live = (carousel.own + carousel.others).filter { $0.isLive() }
        // Only one run of each story, whichever list the server put it in.
        var seen = Set<String>()
        live = live.filter { seen.insert($0.id).inserted }
        stories = live.filter { $0.account.id == mine } + live.filter { $0.account.id != mine }
    }

    /// The first load's spinner, and after it the footer that keeps the
    /// feed going: a page the photo filter emptied added no tile, and with
    /// no tile appearing nothing asked for the page after it.
    @ViewBuilder
    private var loadingIndicator: some View {
        if statuses.isEmpty && (!model.hasCompletedFirstLoad || model.isRefreshing) {
            ProgressView {
                Text("Loading photos", bundle: .module, comment: "Photos loading state")
            }
            .frame(maxWidth: .infinity)
            .padding(AlohaMetrics.space4)
        } else if model.canLoadOlder || model.isPagingOlder {
            OlderPostsFooter(isLoading: model.isPagingOlder) {
                Task { await model.loadOlder() }
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: FeedMode.photos.symbolName,
            title: Text("No photos yet", bundle: .module, comment: "Empty Photos mode"),
            message: session.capabilities.onlyMediaFilter
                ? Text(
                    "Follow some people who post photos.", bundle: .module,
                    comment: "Empty Photos detail")
                : Text(
                    "This server can't filter by media type, so results may be sparse.",
                    bundle: .module, comment: "Empty mode explanation")
        )
        .padding(.top, AlohaMetrics.space6)
    }
}

// MARK: - Post card

/// One post in the photo feed: who, the picture, the actions, the caption.
///
/// The picture is the point, so it runs edge to edge and is cropped to the
/// band a photo app allows — never taller than 4:5, never wider than 1.91:1 —
/// so every post lands at a predictable height and the feed scrolls evenly.
public struct PhotoPostCard: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.mediaTransition) private var mediaTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let status: Status
    private let policy: SensitiveMediaPolicy
    private let localHost: String?
    private let showsCounts: Bool
    private let onAction: (StatusRowAction) -> Void

    @State private var page = 0
    @State private var isRevealed = false
    @State private var isCaptionExpanded = false
    @State private var isHearting = false
    /// A pointer over the card — a trackpad or mouse on iPad — which has no
    /// swipe to page with and needs the arrows the Mac always shows.
    @State private var isPointerOver = false

    public init(
        status: Status, policy: SensitiveMediaPolicy, localHost: String?,
        showsCounts: Bool = true,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.status = status
        self.policy = policy
        self.localHost = localHost
        self.showsCounts = showsCounts
        self.onAction = onAction
    }

    private var displayed: Status { status.displayed }
    private var attachments: [MediaAttachment] { displayed.mediaAttachments }
    private var isCovered: Bool {
        displayed.sensitive && !policy.allowsAutomaticReveal && !isRevealed
    }

    /// Portrait posts stop at 4:5, landscape at 1.91:1.
    private var aspect: Double {
        min(max(attachments.first?.displayAspectRatio ?? 1, 0.8), 1.91)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            media
            actionRow
            details
        }
        .padding(.bottom, AlohaMetrics.space4)
        .overlay {
            if attachments.count > 1 && showsCarouselArrows { carouselArrows }
        }
        #if os(iOS)
            .onHover { isPointerOver = $0 }
        #endif
        .overlay(alignment: .bottom) { Divider().foregroundStyle(palette.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("photo.\(displayed.id)")
    }

    /// Touch pages with a swipe; a pointer has no swipe, so the arrows are
    /// there whenever one is — always on the Mac and Vision, and on iPad
    /// while the pointer is over the card.
    private var showsCarouselArrows: Bool {
        #if os(iOS)
            isPointerOver
        #else
            true
        #endif
    }

    private var carouselArrows: some View {
        HStack {
            Button {
                page = max(0, page - 1)
            } label: {
                Image(systemName: "chevron.backward")
                    .frame(width: 44, height: 44)
            }
            .disabled(page == 0)
            .accessibilityLabel(
                Text("Previous photo", bundle: .module, comment: "Photo carousel action")
            )
            .help(Text("Previous photo", bundle: .module, comment: "Photo carousel action"))
            Spacer()
            Button {
                page = min(attachments.count - 1, page + 1)
            } label: {
                Image(systemName: "chevron.forward")
                    .frame(width: 44, height: 44)
            }
            .disabled(page >= attachments.count - 1)
            .accessibilityLabel(
                Text("Next photo", bundle: .module, comment: "Photo carousel action")
            )
            .help(Text("Next photo", bundle: .module, comment: "Photo carousel action"))
        }
        .alohaGlassButtonStyle()
        .padding(AlohaMetrics.space2)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: AlohaMetrics.space2) {
            Button {
                onAction(.openProfile(displayed.account))
            } label: {
                HStack(spacing: AlohaMetrics.space2) {
                    AvatarView(account: displayed.account, size: 32)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(displayed.account.bestDisplayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.label)
                            .lineLimit(1)
                        Text(displayed.account.qualifiedHandle(localHost: localHost))
                            .font(.caption2)
                            .foregroundStyle(palette.tertiaryLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    "Profile of \(displayed.account.bestDisplayName)",
                    bundle: .module, comment: "Accessibility label for an avatar button"))

            Spacer(minLength: AlohaMetrics.space2)

            if let booster = status.booster {
                Label {
                    Text(booster.bestDisplayName)
                } icon: {
                    Image(systemName: AlohaSymbol.boost)
                }
                .font(.caption2)
                .foregroundStyle(palette.tertiaryLabel)
                .lineLimit(1)
            }

            Menu {
                StatusMenu(status: status, onAction: onAction)
            } label: {
                Image(systemName: AlohaSymbol.more)
                    .foregroundStyle(palette.label)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel(Text("More actions", bundle: .module, comment: "Status action"))
            .help(Text("More actions", bundle: .module, comment: "Status action"))
        }
        .padding(.leading, AlohaMetrics.space3)
        .padding(.trailing, AlohaMetrics.space1)
        .padding(.vertical, AlohaMetrics.space1)
    }

    // MARK: Media

    private var media: some View {
        ZStack {
            if attachments.count > 1 {
                #if os(iOS)
                    TabView(selection: $page) {
                        ForEach(Array(attachments.enumerated()), id: \.element.id) {
                            offset, attachment in
                            picture(attachment).tag(offset)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                #else
                    picture(attachments[min(page, attachments.count - 1)])
                #endif
            } else if let first = attachments.first {
                picture(first)
            }

            if isCovered { cover }

            if isHearting {
                Image(systemName: AlohaSymbol.favouriteFilled)
                    .font(.system(size: 88))
                    .foregroundStyle(.white)
                    .shadow(radius: 10)
                    // The action row's own burst, at the big heart's scale:
                    // one signature for a like, wherever it is given.
                    .background {
                        if !reduceMotion {
                            CelebrationBurst(kind: .hearts, tint: .white) {}
                                .frame(width: 18, height: 18)
                                .scaleEffect(5)
                        }
                    }
                    .transition(
                        reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity)
                    )
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipped()
        .overlay(alignment: .topTrailing) {
            if attachments.count > 1 {
                Text(verbatim: "\(page + 1)/\(attachments.count)")
                    .font(AlohaType.micro.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(AlohaMetrics.space3)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if attachments.count > 1 { pageDots }
        }
        .contentShape(Rectangle())
        // Double must be declared before single, so the single tap waits for
        // the double to fail rather than firing on the first of two.
        .onTapGesture(count: 2) { heart() }
        .onTapGesture {
            if isCovered {
                withAnimation { isRevealed = true }
                RevealedContent.shared.revealMedia(attachments.map(\.id))
            } else {
                onAction(.openMedia(status: displayed, index: page))
            }
        }
        // Liking taps through `Senses`, with the like's own tick, wherever
        // it comes from.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(
            isCovered
                ? Text("Tap to show", bundle: .module, comment: "Covered media hint")
                : Text("Opens the media viewer", bundle: .module, comment: "Accessibility hint")
        )
        .accessibilityAction(
            named: Text(
                displayed.favourited
                    ? String(
                        localized: "Remove from favorites", bundle: .module,
                        comment: "Accessibility action")
                    : String(
                        localized: "Favorite", bundle: .module, comment: "Accessibility action"))
        ) { heart() }
        .mediaTransitionSource(
            id: attachments.indices.contains(page) ? attachments[page].id : displayed.id,
            in: mediaTransition
        )
        .onChange(of: attachments.map(\.id)) { _, _ in page = 0 }
    }

    private func picture(_ attachment: MediaAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            RemoteImage(
                url: attachment.displayImageURL,
                blurhash: attachment.blurhash,
                contentMode: .fill,
                accessibilityText: attachment.description
            )
            .blur(radius: isCovered ? 24 : 0)
            .accessibilityHidden(isCovered)

            if attachment.type.isPlayable {
                Image(systemName: AlohaSymbol.play)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(.black.opacity(0.5), in: Circle())
                    .padding(AlohaMetrics.space3)
                    .accessibilityHidden(true)
            }
        }
    }

    private var cover: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: AlohaMetrics.space2) {
                Image(systemName: AlohaSymbol.sensitive).font(.title2)
                Text("Sensitive content", bundle: .module, comment: "Covered media title")
                    .font(.subheadline.weight(.semibold))
                Text("Tap to show", bundle: .module, comment: "Covered media hint")
                    .font(.caption)
            }
            .foregroundStyle(palette.label)
        }
    }

    private var pageDots: some View {
        HStack(spacing: 4) {
            ForEach(attachments.indices, id: \.self) { index in
                Circle()
                    .fill(index == page ? palette.accent : .white.opacity(0.7))
                    .frame(width: 6, height: 6)
            }
        }
        .padding(6)
        .background(.black.opacity(0.25), in: Capsule())
        .padding(.bottom, AlohaMetrics.space2)
        .accessibilityHidden(true)
    }

    private func heart() {
        PhotosDoubleTapTip().invalidate(reason: .actionPerformed)
        guard !isCovered else { return }
        let wasFavourited = displayed.favourited
        onAction(.favourite(status))
        guard !wasFavourited else { return }
        withAnimation(reduceMotion ? nil : AlohaMotion.heart) {
            isHearting = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            withAnimation(reduceMotion ? nil : AlohaMotion.fadeOut) { isHearting = false }
        }
    }

    // MARK: Actions

    /// Like, repost, comment, save and share — the same evenly spread strip a
    /// timeline row and an opened post draw, with each count beside its
    /// glyph instead of a "12 favourites" line underneath.
    private var actionRow: some View {
        StatusActionStrip(
            status: status, showsCounts: showsCounts, prominence: .detail,
            showsShare: true
        ) { onAction($0) }
        .padding(.horizontal, AlohaMetrics.space1)
        .padding(.top, AlohaMetrics.space1)
        .animation(
            reduceMotion ? nil : AlohaMotion.heart,
            value: displayed.favourited)
    }

    // MARK: Details

    private var details: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            if displayed.hasContentWarning {
                Text(displayed.spoilerText)
                    .font(.subheadline.weight(.medium))
            } else if !caption.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayed.account.bestDisplayName)
                        .font(.subheadline.weight(.semibold))
                    RichTextView(status: status, lineLimit: isCaptionExpanded ? nil : 2) { link in
                        onAction(.followLink(link))
                    }
                    if !isCaptionExpanded && caption.count > 90 {
                        Button {
                            withAnimation(reduceMotion ? nil : AlohaMotion.fadeOut) {
                                isCaptionExpanded = true
                            }
                        } label: {
                            Text("more", bundle: .module, comment: "Expand a truncated caption")
                                .font(.subheadline)
                                .foregroundStyle(palette.tertiaryLabel)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text(displayed.createdAt, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(palette.tertiaryLabel)
        }
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.top, AlohaMetrics.space1)
    }

    private var caption: String {
        RichTextCache.shared.immediatePlainText(for: displayed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct StoryStart: Identifiable, Hashable {
    let index: Int
    var id: Int { index }
}

/// Tap-forward, tap-back, hold-to-pause, swipe-down to dismiss.
///
/// Under somebody else's story: eight emoji to react with and a reply field
/// (a reply reaches the poster as a direct message). Under your own: who
/// watched, who reacted, and a way to take it down.
public struct StoryPlayer: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    private let onDeleted: (Story) -> Void

    @State private var stories: [Story]
    @State private var index: Int
    @State private var clock = StoryClock()
    /// The story whose view has been recorded, and so whose time runs.
    @State private var runningStoryID: String?
    @State private var isHolding = false
    @State private var reply = ""
    @State private var isSending = false
    @State private var floatingReaction: String?
    @State private var notice: String?
    @State private var listSheet: ListSheet?
    @State private var isConfirmingDelete = false
    /// Starts as the Start muted setting says, and holds across the stories
    /// of this viewer once the person changes it.
    @State private var isMuted: Bool
    @FocusState private var isReplying: Bool

    enum ListSheet: Identifiable {
        case viewers(Story), reactions(Story)
        var id: String {
            switch self {
            case .viewers(let story): "viewers.\(story.id)"
            case .reactions(let story): "reactions.\(story.id)"
            }
        }
    }

    public init(
        stories: [Story], startIndex: Int, session: AccountSession,
        onDeleted: @escaping (Story) -> Void = { _ in }
    ) {
        _stories = State(initialValue: stories)
        self.session = session
        self.onDeleted = onDeleted
        _index = State(initialValue: startIndex)
        _isMuted = State(initialValue: session.settings.startMuted)
    }

    private var current: Story? { stories.indices.contains(index) ? stories[index] : nil }
    private var isPaused: Bool { isHolding || isReplying || listSheet != nil || isConfirmingDelete }

    private func isOwn(_ story: Story) -> Bool {
        story.account.id == session.snapshot.serverAccountID
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let current {
                media(current)

                VStack(spacing: 0) {
                    progressBars
                    header(current)
                    Spacer()
                    if let caption = current.caption, !caption.isEmpty {
                        Text(caption)
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, AlohaMetrics.space4)
                            .padding(.bottom, AlohaMetrics.space3)
                            .shadow(color: .black.opacity(0.6), radius: 3)
                    }
                    if isOwn(current) { ownControls(current) } else { audienceControls(current) }
                }

                if let floatingReaction {
                    Text(floatingReaction)
                        .font(.system(size: 110))
                        .shadow(radius: 12)
                        .transition(
                            reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity)
                        )
                        .allowsHitTesting(false)
                }

                if let notice {
                    Text(notice)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, AlohaMetrics.space4)
                        .padding(.vertical, AlohaMetrics.space2)
                        .background(.black.opacity(0.6), in: Capsule())
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            if isReplying { isReplying = false } else { advance(forward: location.x > 120) }
        }
        .onLongPressGesture(minimumDuration: 0.2, pressing: { isHolding = $0 }, perform: {})
        .gesture(
            DragGesture().onEnded { value in
                if value.translation.height > 100 { dismiss() }
            }
        )
        // By story, not by place: with one deleted, the next has its index.
        .task(id: current?.id) { await begin() }
        .task(id: Countdown(storyID: runningStoryID, isPaused: isPaused)) { await countDown() }
        .sheet(item: $listSheet) { sheet in
            switch sheet {
            case .viewers(let story): StoryViewersSheet(story: story, session: session)
            case .reactions(let story): StoryReactionsSheet(story: story, session: session)
            }
        }
        .alert(
            Text("Delete this short?", bundle: .module, comment: "Story delete confirmation"),
            isPresented: $isConfirmingDelete
        ) {
            Button(role: .destructive) {
                Task { await deleteCurrent() }
            } label: {
                Text("Delete", bundle: .module, comment: "Story delete action")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", bundle: .module, comment: "Story delete action")
            }
        } message: {
            Text(
                "It goes away for everybody, now rather than tomorrow.",
                bundle: .module, comment: "Story delete detail")
        }
    }

    @ViewBuilder
    private func media(_ story: Story) -> some View {
        if story.type.isPlayable, let url = story.url {
            StoryVideoSurface(
                url: url, preview: story.previewURL, isPaused: isPaused, isMuted: isMuted,
                session: session
            )
            .ignoresSafeArea()
        } else {
            RemoteImage(url: story.url, contentMode: .fit)
                .ignoresSafeArea()
        }
    }

    private var progressBars: some View {
        HStack(spacing: 3) {
            ForEach(stories.indices, id: \.self) { position in
                StoryProgressBar(
                    clock: position == index ? clock : nil, duration: current?.duration ?? 0,
                    isWatched: position < index)
            }
        }
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.top, AlohaMetrics.space2)
        .accessibilityHidden(true)
    }

    private func header(_ story: Story) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            AvatarView(account: story.account, size: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(
                    isOwn(story)
                        ? String(
                            localized: "Your short", bundle: .module,
                            comment: "Story player own title")
                        : story.account.bestDisplayName
                )
                .font(.footnote.weight(.semibold))
                Text(PostAge.short(story.publishedAt))
                    .font(.caption2)
                    .opacity(0.8)
            }
            Spacer()
            if story.type.isPlayable {
                // Small and beside Close: without it, a story video under
                // Start muted could never be heard.
                Button {
                    isMuted.toggle()
                } label: {
                    Image(systemName: isMuted ? AlohaSymbol.mute : AlohaSymbol.unmute)
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isMuted
                        ? Text("Unmute", bundle: .module, comment: "Story action")
                        : Text("Mute", bundle: .module, comment: "Story action"))
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close", bundle: .module, comment: "Story action"))
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 2)
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.top, AlohaMetrics.space1)
    }

    // MARK: - Audience

    private func audienceControls(_ story: Story) -> some View {
        VStack(spacing: AlohaMetrics.space2) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(StoryComposerSheet.emojiStickers, id: \.self) { emoji in
                        Button {
                            Task { await react(emoji, to: story) }
                        } label: {
                            Text(emoji)
                                .font(.system(size: 30))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSending)
                        .accessibilityLabel(
                            Text("React with \(emoji)", bundle: .module, comment: "Story reaction"))
                    }
                }
                .padding(.horizontal, AlohaMetrics.space2)
            }
            .scrollIndicators(.hidden)

            HStack(spacing: AlohaMetrics.space2) {
                TextField(
                    String(localized: "Reply…", bundle: .module, comment: "Story reply prompt"),
                    text: $reply
                )
                .textFieldStyle(.plain)
                .focused($isReplying)
                .foregroundStyle(.white)
                .padding(.horizontal, AlohaMetrics.space3)
                .padding(.vertical, AlohaMetrics.space2)
                .frame(minHeight: 44)
                .background(.white.opacity(0.18), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                .onSubmit { Task { await sendReply(to: story) } }
                .accessibilityLabel(
                    Text("Reply to short", bundle: .module, comment: "Story reply label"))

                Button {
                    Task { await sendReply(to: story) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title)
                        .foregroundStyle(canSendReply ? .white : .white.opacity(0.4))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(!canSendReply)
                .accessibilityLabel(
                    Text("Send reply", bundle: .module, comment: "Story reply action"))
            }
            .padding(.horizontal, AlohaMetrics.space3)
        }
        .padding(.bottom, AlohaMetrics.space3)
    }

    private var canSendReply: Bool {
        !isSending && !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func react(_ emoji: String, to story: Story) async {
        withAnimation(AlohaMotion.heart) { floatingReaction = emoji }
        do {
            _ = try await session.client.send(Endpoint.storyExtras.react(story.id, reaction: emoji))
        } catch {
            await session.handle(error)
            await show(
                String(
                    localized: "That reaction didn't send.", bundle: .module,
                    comment: "Story reaction failure"))
        }
        try? await Task.sleep(for: .milliseconds(700))
        withAnimation(AlohaMotion.fadeOut) { floatingReaction = nil }
    }

    private func sendReply(to story: Story) async {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        isSending = true
        defer { isSending = false }
        do {
            _ = try await session.client.send(Endpoint.storyExtras.comment(story.id, caption: text))
            reply = ""
            isReplying = false
            await show(
                String(localized: "Sent as a message", bundle: .module, comment: "Story reply sent")
            )
        } catch {
            await session.handle(error)
            await show(
                String(
                    localized: "That reply didn't send.", bundle: .module,
                    comment: "Story reply failure"))
        }
    }

    // MARK: - Own

    private func ownControls(_ story: Story) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            Button {
                listSheet = .viewers(story)
            } label: {
                Label {
                    if let views = story.viewCount, session.settings.showPopularityCounts {
                        Text("Seen by \(views)", bundle: .module, comment: "Story viewers button")
                    } else {
                        Text("Seen by", bundle: .module, comment: "Story viewers button")
                    }
                } icon: {
                    Image(systemName: AlohaSymbol.reveal)
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, AlohaMetrics.space3)
            .frame(minHeight: 44)
            .background(.white.opacity(0.18), in: Capsule())

            Button {
                listSheet = .reactions(story)
            } label: {
                Label {
                    Text("Reactions", bundle: .module, comment: "Story reactions button")
                } icon: {
                    Image(systemName: "face.smiling")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, AlohaMetrics.space3)
            .frame(minHeight: 44)
            .background(.white.opacity(0.18), in: Capsule())

            Spacer()

            Button {
                isConfirmingDelete = true
            } label: {
                Image(systemName: AlohaSymbol.delete)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Delete short", bundle: .module, comment: "Story action"))
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.bottom, AlohaMetrics.space3)
    }

    private func deleteCurrent() async {
        guard let story = current else { return }
        do {
            do {
                _ = try await session.client.send(Endpoint.stories.delete(story.id))
            } catch APIError.notFound {
                // Pixelfed's own name for the same thing. A server that serves
                // its story routes and not Mastodon's answers here instead, and
                // a 404 on the first must not read as "could not be deleted".
                _ = try await session.client.send(Endpoint.storyExtras.selfExpire(story.id))
            }
            onDeleted(story)
            stories.remove(at: index)
            if stories.isEmpty {
                dismiss()
            } else {
                index = min(index, stories.count - 1)
            }
        } catch {
            await session.handle(error)
            await show(
                String(
                    localized: "That short couldn't be deleted.", bundle: .module,
                    comment: "Story delete failure"))
        }
    }

    // MARK: - Playback

    private func show(_ text: String) async {
        withAnimation(.easeOut(duration: 0.2)) { notice = text }
        try? await Task.sleep(for: .seconds(1.6))
        withAnimation(AlohaMotion.fadeStandard) { notice = nil }
    }

    /// What the countdown runs for; a hold ends it, letting go starts it
    /// again from where it stood.
    private struct Countdown: Equatable {
        let storyID: String?
        let isPaused: Bool
    }

    private func begin() async {
        runningStoryID = nil
        clock.reset()
        guard let current else { return }

        // Idempotent, so a repeat is a no-op rather than a second view — and
        // never for your own, which would count you as your own audience.
        if !current.seen, !isOwn(current) {
            _ = try? await session.client.send(Endpoint.stories.markSeen(current.id))
        }

        guard !Task.isCancelled else { return }
        runningStoryID = current.id
    }

    private func countDown() async {
        guard let current, current.id == runningStoryID, !isPaused else { return }
        guard await clock.run(for: current.duration), self.current?.id == current.id else {
            return
        }
        advance(forward: true)
    }

    private func advance(forward: Bool) {
        if forward {
            if index + 1 < stories.count { index += 1 } else { dismiss() }
        } else {
            if index > 0 { index -= 1 }
        }
    }
}

/// One story's bar: full once watched, empty until reached, and between the
/// two following the clock, which only this view reads.
private struct StoryProgressBar: View {
    let clock: StoryClock?
    let duration: Double
    let isWatched: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule()
                    .fill(.white)
                    .frame(
                        width: proxy.size.width
                            * (clock?.fraction(of: duration) ?? (isWatched ? 1 : 0)))
            }
        }
        .frame(height: 2.5)
    }
}

/// A video story: plays on appear, pauses while held, no controls.
struct StoryVideoSurface: View {
    let url: URL
    let preview: URL?
    let isPaused: Bool
    let isMuted: Bool
    let session: AccountSession

    @State private var player: AVPlayer?
    @State private var isReady = false
    @State private var watcher: Task<Void, Never>?

    var body: some View {
        ZStack {
            if let player, isReady {
                PlayerSurface(player: player, showsControls: false)
            } else {
                // The story's own still, held until there is a frame behind
                // it. A black rectangle in this window is the thing people
                // read as "the video is broken".
                // Never hand the video bytes to the image loader when the
                // server omitted a poster frame.
                RemoteImage(url: preview, contentMode: .fit)
            }
        }
        .task(id: url) {
            release()
            let headers = await session.client.mediaRequestHeaders(for: url)
            switch await PlaybackReadiness.openWhileWanted(url: url, headers: headers) {
            case nil:
                return
            case .playable(let newPlayer, let item, let ready):
                newPlayer.isMuted = isMuted
                player = newPlayer
                isReady = ready
                if !isPaused { newPlayer.play() }
                watcher = Task { @MainActor in
                    for await status in PlaybackReadiness.statuses(item) {
                        guard !Task.isCancelled else { return }
                        if status == .readyToPlay { isReady = true }
                    }
                }
            case .rejected(let reason):
                PlaybackLog.logger.error("story rung rejected: \(reason, privacy: .public)")
            }
        }
        .onChange(of: isPaused) { _, paused in
            if paused { player?.pause() } else { player?.play() }
        }
        .onChange(of: isMuted) { _, muted in player?.isMuted = muted }
        .onDisappear { release() }
    }

    private func release() {
        watcher?.cancel()
        watcher = nil
        player?.pause()
        // Without its item the player stops downloading at once, rather than
        // whenever the last reference to it goes.
        player?.replaceCurrentItem(with: nil)
        player = nil
        isReady = false
    }
}

/// The Photos hint in the words of the device: a Mac is clicked, not tapped.
private enum PhotosHintText {
    static var title: Text {
        #if os(macOS)
            Text(
                "Double-click to favorite", bundle: .module, comment: "Photos hint title on the Mac"
            )
        #else
            Text("Double-tap to favorite", bundle: .module, comment: "Photos hint title")
        #endif
    }

    static var message: Text {
        #if os(macOS)
            Text(
                "Double-click a photo to add it to your favorites or remove it. Click it once to open it full size.",
                bundle: .module, comment: "Photos hint on the Mac")
        #else
            Text(
                "Double-tap a photo to add it to your favorites or remove it. Tap it once to open it full size.",
                bundle: .module, comment: "Photos hint")
        #endif
    }
}

/// A post's picture in the grid — and on the Mac, all of them: moving the
/// pointer across a tile that holds several flips through them, the way a
/// stack of photographs is fanned, before anything is opened.
private struct GalleryImage: View {
    let attachments: [MediaAttachment]

    #if os(macOS)
        @State private var index = 0
    #endif

    var body: some View {
        #if os(macOS)
            let shown = attachments.indices.contains(index) ? attachments[index] : attachments.first
            RemoteImage(
                url: shown?.displayImageURL, blurhash: shown?.blurhash,
                accessibilityText: shown?.description
            )
            .overlay(alignment: .bottom) {
                if attachments.count > 1 {
                    HStack(spacing: 3) {
                        ForEach(attachments.indices, id: \.self) { position in
                            Capsule()
                                .fill(.white.opacity(position == index ? 0.95 : 0.4))
                                .frame(height: 2)
                        }
                    }
                    .padding(6)
                    .shadow(radius: 1)
                    .accessibilityHidden(true)
                }
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard attachments.count > 1 else { return }
                switch phase {
                case .active(let point): hoverX = point.x
                case .ended: index = 0
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: { width in
                tileWidth = width
            }
            .onChange(of: hoverX) { _, x in
                guard tileWidth > 0 else { return }
                let position = Int(x / tileWidth * CGFloat(attachments.count))
                index = min(max(position, 0), attachments.count - 1)
            }
        #else
            let first = attachments.first
            RemoteImage(
                url: first?.displayImageURL, blurhash: first?.blurhash,
                accessibilityText: first?.description)
        #endif
    }

    #if os(macOS)
        @State private var hoverX: CGFloat = 0
        @State private var tileWidth: CGFloat = 0
    #endif
}
