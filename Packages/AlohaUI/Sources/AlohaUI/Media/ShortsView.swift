// SPDX-License-Identifier: MIT

import AVKit
import AlohaDesign
import AlohaHTML
import AlohaMedia
import AlohaModels
import AlohaNetwork
import SwiftUI
import TipKit

struct ShortsPosterPrefetchPlan: Equatable {
    let urls: Set<URL>
    let targetSize: CGSize
    let scale: CGFloat
    let accountID: UUID

    func urlsToCancel(comparedTo next: Self?) -> Set<URL> {
        guard let next, accountID == next.accountID, targetSize == next.targetSize,
            scale == next.scale
        else { return urls }
        return urls.subtracting(next.urls)
    }
}

/// A vertical pager with a floating feed menu on phones and separate
/// playback controls beside the video in wider windows.
///
/// Shorts play on arrival unless Autoplay video is off, the one switch that
/// stops autoplay everywhere; then each waits for a tap. What adapts under Low
/// Power or Low Data is the preload depth, never the decision (docs/06 §4).
public struct ShortsView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shellUsesTabBar) private var shellUsesTabBar
    @Environment(\.shellSidebarHidden) private var shellSidebarHidden
    @Environment(\.displayScale) private var displayScale

    private let session: AccountSession
    /// The shell's models, kept across a shell swap with the feed chosen and
    /// the short on screen (`FeedModels`).
    private let models: FeedModels?
    private let onAction: (StatusRowAction) -> Void

    /// Whose shorts: the same scopes as every other feed, in the order the
    /// web app's Shorts page offers them.
    enum Feed: String, CaseIterable, Identifiable {
        case home, interests, local, federated
        var id: String { rawValue }
        var source: TimelineSource {
            switch self {
            case .home: .home
            case .interests: .interests
            case .local: .local
            case .federated: .federated
            }
        }
        var title: Text {
            switch self {
            case .home: Text("My Feed", bundle: .module, comment: "Shorts feed")
            case .interests: Text("For you", bundle: .module, comment: "Shorts feed")
            case .local: Text("Local", bundle: .module, comment: "Shorts feed")
            case .federated: Text("Global", bundle: .module, comment: "Shorts feed")
            }
        }

        /// For you is Nextcloud Social's, and where it is offered it is
        /// where the stack starts, as on the web; elsewhere, My Feed.
        static func options(offersForYou: Bool) -> [Feed] {
            offersForYou ? allCases : allCases.filter { $0 != .interests }
        }

        static func initial(offersForYou: Bool) -> Feed {
            offersForYou ? .interests : .home
        }
    }

    @State private var feed: Feed
    @State private var model: TimelineModel
    @State private var currentID: String?
    /// Starts as the Start muted setting says (`ShortsSound`).
    @State private var isMuted: Bool
    /// The size of one page, which is the size a poster is drawn at — what
    /// the posters ahead are fetched at, so they land in the cache entry the
    /// page will ask for.
    @State private var pageSize: CGSize = .zero
    @State private var posterPrefetchPlan: ShortsPosterPrefetchPlan?
    @State private var posterPrefetchTask: Task<Void, Never>?
    @State private var posterPrefetchGeneration: UInt64 = 0
    /// Whether the current short is held still. Each short starts playing
    /// only when Autoplay video is on (docs/06 §4); otherwise it waits for a
    /// tap, and every short after it does the same.
    @State private var isPaused: Bool
    /// What a press-and-hold found, so letting go puts it back rather than
    /// setting a short the person had paused off again.
    @State private var pausedBeforeHold: Bool?
    /// Read by the bar at the foot and nothing else (`PlaybackProgress`).
    @State private var progress = PlaybackProgress()
    @State private var hearted: String?
    @State private var expandedCaption: String?

    public init(session: AccountSession, onAction: @escaping (StatusRowAction) -> Void) {
        self.init(session: session, models: nil, onAction: onAction)
    }

    init(
        session: AccountSession, models: FeedModels?,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.session = session
        self.models = models
        self.onAction = onAction
        let offersForYou = session.capabilities.isNextcloudSocial
        let kept = models?.shortsSource.flatMap { source in
            Feed.options(offersForYou: offersForYou).first { $0.source == source }
        }
        let initial = kept ?? Feed.initial(offersForYou: offersForYou)
        _feed = State(initialValue: initial)
        _isPaused = State(initialValue: !session.settings.autoplayVideo)
        _isMuted = State(
            initialValue: ShortsSound.startsMuted(
                accountID: session.id, setting: session.settings.startMuted))
        let model = TimelineModel.kept(
            for: TimelineKey(mode: .shorts, source: initial.source), session: session, in: models)
        _model = State(initialValue: model)
        // The short that was on screen when the shell was last built.
        _currentID = State(initialValue: model.rows.isEmpty ? nil : model.readingAnchorID)
    }

    private var shorts: [Status] { model.shorts }

    /// Keep the player background inside the clip. Otherwise the system's
    /// translucent sidebar and title bar pick up the poster's dark tint.
    private var canvas: Color {
        shellUsesTabBar ? .black : palette.background
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !shellUsesTabBar {
                topBar.padding(.horizontal, 12).padding(.top, 8)
            }
            pager
        }
        .background(canvas)
        #if os(iOS)
            .toolbarColorScheme(shellUsesTabBar ? .dark : nil, for: .tabBar)
        #endif
    }

    private var pager: some View {
        GeometryReader { proxy in
            ZStack {
                if shorts.isEmpty && (model.isOffline || model.errorMessage != nil) {
                    FeedLoadNotice(model: model, isEmpty: true)
                        .padding().frame(maxWidth: 480).background(
                            .regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                } else if shorts.isEmpty && (!model.hasCompletedFirstLoad || model.isRefreshing) {
                    shortsSkeleton
                } else if shorts.isEmpty {
                    emptyState
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(shorts) { status in
                                page(
                                    status, isCurrent: status.id == currentID,
                                    insets: proxy.safeAreaInsets
                                )
                                .containerRelativeFrame([.horizontal, .vertical])
                                .id(status.id)
                            }
                            // A last page that asks for more as it is
                            // reached: paging ahead is driven by the current
                            // short, and a page the filter emptied gives it
                            // no new short to move to.
                            if model.canLoadOlder || model.isPagingOlder {
                                OlderPostsFooter(isLoading: model.isPagingOlder) {
                                    Task { await model.loadOlder() }
                                }
                                .foregroundStyle(shellUsesTabBar ? Color.white : palette.label)
                                .containerRelativeFrame([.horizontal, .vertical])
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $currentID)
                    .scrollIndicators(.hidden)
                    .overlay {
                        if let currentID, let status = shorts.first(where: { $0.id == currentID }) {
                            pinnedControls(for: status, insets: proxy.safeAreaInsets)
                        }
                    }
                    // Under a sidebar shell the open sidebar sits inside the
                    // leading safe area: respecting it keeps the paging
                    // column — and the centred short — in the free area.
                    // The phone's tab-bar shell has no such inset to keep,
                    // and its notch is exactly what the short goes under.
                    .ignoresSafeArea(edges: shellUsesTabBar ? .all : [])
                    .onGeometryChange(for: CGSize.self) {
                        $0.size
                    } action: { size in
                        pageSize = ShortsPageGeometry.videoSize(
                            in: size, fullScreen: shellUsesTabBar)
                    }
                }

                VStack(spacing: AlohaMetrics.space2) {
                    if shellUsesTabBar { topBar.environment(\.colorScheme, .dark) }
                    if !shorts.isEmpty {
                        if model.isOffline || model.errorMessage != nil {
                            FeedLoadNotice(model: model, isEmpty: false)
                                .background(
                                    .regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                        } else if proxy.size.height > 620 {
                            TipView(ShortsDoubleTapTip()).feedTipStyle(palette).frame(maxWidth: 370)
                                .padding(.horizontal)
                        }
                    }
                }
                .padding(.top, shellUsesTabBar ? proxy.safeAreaInsets.top + 6 : 6)
                .padding(.horizontal, 12)
                .frame(maxWidth: 680)
                .frame(maxHeight: .infinity, alignment: .top)

            }
            .ignoresSafeArea(edges: shellUsesTabBar ? .all : [])
        }
        #if os(visionOS)
            // Paging by swipe and pausing by holding are a phone's gestures;
            // in a window you look at, the transport sits below it, where
            // visionOS puts a player's controls.
            .ornament(
                visibility: shorts.isEmpty ? .hidden : .visible,
                attachmentAnchor: .scene(.bottom), contentAlignment: .top
            ) {
                transport
            }
        #endif
        .task { await start() }
        .onChange(of: shorts.first?.id) { _, first in
            if currentID == nil { currentID = first }
        }
        .onChange(of: feed) { _, newFeed in
            cancelPosterPrefetch()
            models?.shortsSource = newFeed.source
            model = TimelineModel.kept(
                for: TimelineKey(mode: .shorts, source: newFeed.source), session: session,
                in: models)
            // A feed visited before opens on the short it was left on.
            currentID = model.rows.isEmpty ? nil : model.readingAnchorID
            progress.fraction = 0
            Task { await start() }
        }
        .onChange(of: currentID) { oldValue, newValue in
            if let newValue { model.readingAnchorID = newValue }
            progress.fraction = 0
            isPaused = !session.settings.autoplayVideo
            pausedBeforeHold = nil
            // A short counts as watched for as long as it was the current
            // page — the time For you learns from for Shorts.
            if let signals = ReadingSignals.forSession(session) {
                if let old = shorts.first(where: { $0.id == oldValue }) {
                    signals.disappeared(old, context: .shorts)
                }
                if let new = shorts.first(where: { $0.id == newValue }) {
                    signals.appeared(new, context: .shorts)
                }
            }
            // Page ahead well before the end so the feed never stalls.
            guard let newValue, let position = shorts.firstIndex(where: { $0.id == newValue })
            else {
                cancelPosterPrefetch()
                return
            }
            if position >= shorts.count - 3 {
                Task { await model.loadOlder() }
            }
            prefetchPosters(around: position)
        }
        .onChange(of: pageSize) { _, _ in
            guard let currentID, let position = shorts.firstIndex(where: { $0.id == currentID })
            else {
                cancelPosterPrefetch()
                return
            }
            prefetchPosters(around: position)
        }
        .onChange(of: isMuted) { _, muted in
            ShortsSound.remember(
                muted: muted, accountID: session.id, setting: session.settings.startMuted)
        }
        .onChange(of: session.settings.startMuted) { _, startMuted in
            // A change in Settings is the person deciding again.
            isMuted = startMuted
        }
        .onDisappear { cancelPosterPrefetch() }
    }

    private func start() async {
        await model.appear()
        if currentID == nil { currentID = shorts.first?.id }
        if let currentID, let position = shorts.firstIndex(where: { $0.id == currentID }) {
            prefetchPosters(around: position)
        }
    }

    /// The posters of the shorts around this one, so a swipe lands on a
    /// picture rather than a blurhash while its player opens. As many ahead
    /// as the playback policy allows — three, or one under Low Power or Low
    /// Data — and one behind (docs/06 §4). Posters only: preloading the
    /// players themselves was turned off because an item prepared for a page
    /// that was never reached tied up a player and could fail by the time it
    /// was taken.
    private func prefetchPosters(around position: Int) {
        guard pageSize.width > 0, pageSize.height > 0, shorts.indices.contains(position) else {
            cancelPosterPrefetch()
            return
        }
        let ahead = MediaNetworkPath.shared.policy().shortsPreloadCount()
        let lower = max(0, position - 1)
        let upper = min(shorts.count - 1, position + ahead)
        guard lower <= upper else {
            cancelPosterPrefetch()
            return
        }
        let urls = Set(
            (lower...upper).compactMap { index -> URL? in
                guard index != position else { return nil }
                return shorts[index].displayed.mediaAttachments.first(where: { $0.isVideo })?
                    .previewURL
            })
        let nextPlan =
            urls.isEmpty
            ? nil
            : ShortsPosterPrefetchPlan(
                urls: urls, targetSize: pageSize, scale: displayScale, accountID: session.id)
        updatePosterPrefetch(to: nextPlan)
    }

    private func updatePosterPrefetch(to next: ShortsPosterPrefetchPlan?) {
        guard next != posterPrefetchPlan else { return }
        let previous = posterPrefetchPlan
        posterPrefetchPlan = next
        posterPrefetchGeneration &+= 1
        let generation = posterPrefetchGeneration
        posterPrefetchTask?.cancel()
        posterPrefetchTask = Task { @MainActor in
            if let previous {
                let obsolete = previous.urlsToCancel(comparedTo: next)
                if !obsolete.isEmpty {
                    await ImageLoader.shared.cancelPrefetch(
                        Array(obsolete), targetSize: previous.targetSize,
                        scale: previous.scale, accountID: previous.accountID)
                }
            }
            guard !Task.isCancelled, posterPrefetchGeneration == generation,
                let next
            else { return }

            await ImageLoader.shared.prefetch(
                Array(next.urls), targetSize: next.targetSize,
                scale: next.scale, accountID: next.accountID)

            guard Task.isCancelled || posterPrefetchGeneration != generation else { return }
            let obsolete = next.urlsToCancel(comparedTo: posterPrefetchPlan)
            if !obsolete.isEmpty {
                await ImageLoader.shared.cancelPrefetch(
                    Array(obsolete), targetSize: next.targetSize,
                    scale: next.scale, accountID: next.accountID)
            }
        }
    }

    private func cancelPosterPrefetch() {
        updatePosterPrefetch(to: nil)
    }

    // MARK: - Chrome

    private var feedSource: Binding<TimelineSource> {
        Binding(
            get: { feed.source },
            set: { source in
                guard
                    let next = Feed.options(offersForYou: session.capabilities.isNextcloudSocial)
                        .first(where: { $0.source == source })
                else { return }
                feed = next
            })
    }

    private var feedMenu: some View {
        TimelineScopeControl(
            selection: feedSource,
            offersForYou: session.capabilities.isNextcloudSocial
        )
        .accessibilityIdentifier("shorts.feed")
    }

    private func chromeIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.semibold))
            .frame(width: 44, height: 44).contentShape(Circle())
            .alohaGlassEffect(.regular.interactive(), in: Circle())
    }

    private var topBar: some View {
        AlohaGlassContainer(spacing: 6) {
            HStack(spacing: 8) {
                if !shellUsesTabBar, let shellSidebarHidden, shellSidebarHidden.wrappedValue {
                    Button {
                        shellSidebarHidden.wrappedValue = false
                    } label: {
                        chromeIcon("sidebar.left")
                    }
                    .accessibilityLabel(
                        Text("Show Sidebar", bundle: .module, comment: "Shorts control")
                    )
                    .accessibilityIdentifier("sidebar.left")
                }
                Button {
                    isMuted.toggle()
                } label: {
                    chromeIcon(isMuted ? AlohaSymbol.mute : AlohaSymbol.unmute)
                }.accessibilityLabel(
                    isMuted
                        ? Text("Unmute", bundle: .module, comment: "Shorts control")
                        : Text("Mute", bundle: .module, comment: "Shorts control"))

                Spacer(minLength: 0)
                feedMenu
                Spacer(minLength: 0)

                NavigationLink(value: Route.search(query: nil)) { chromeIcon(AlohaSymbol.search) }
                    .accessibilityLabel(Text("Search", bundle: .module, comment: "Shorts control"))
            }.buttonStyle(.plain).foregroundStyle(.primary)
                .frame(maxWidth: 480)
        }
    }

    private var pagingControls: some View {
        VStack(spacing: 6) {
            Button {
                step(by: -1)
            } label: {
                Image(systemName: "chevron.up").frame(width: 44, height: 44)
            }
            .accessibilityLabel(Text("Previous short", bundle: .module, comment: "Shorts control"))
            .disabled(position(offsetBy: -1) == nil)
            Button {
                togglePlayback()
            } label: {
                Image(systemName: isPaused ? AlohaSymbol.play : AlohaSymbol.pause).frame(
                    width: 44, height: 44)
            }.accessibilityLabel(
                isPaused
                    ? Text("Play", bundle: .module, comment: "Shorts control")
                    : Text("Pause", bundle: .module, comment: "Shorts control"))
            Button {
                step(by: 1)
            } label: {
                Image(systemName: "chevron.down").frame(width: 44, height: 44)
            }
            .accessibilityLabel(Text("Next short", bundle: .module, comment: "Shorts control"))
            .disabled(position(offsetBy: 1) == nil)
        }.buttonStyle(.plain).font(.headline).padding(5).alohaGlassEffect()
    }

    #if os(visionOS)
        private var transport: some View {
            HStack(spacing: AlohaMetrics.space3) {
                Button {
                    step(by: -1)
                } label: {
                    Label {
                        Text("Previous short", bundle: .module, comment: "Shorts action")
                    } icon: {
                        Image(systemName: "chevron.up")
                    }
                }
                .disabled(position(offsetBy: -1) == nil)

                Button {
                    isPaused.toggle()
                } label: {
                    Label {
                        isPaused
                            ? Text("Play", bundle: .module, comment: "Shorts action")
                            : Text("Pause", bundle: .module, comment: "Shorts action")
                    } icon: {
                        Image(systemName: isPaused ? AlohaSymbol.play : "pause.fill")
                    }
                }

                Button {
                    isMuted.toggle()
                } label: {
                    Label {
                        isMuted
                            ? Text("Unmute", bundle: .module, comment: "Shorts action")
                            : Text("Mute", bundle: .module, comment: "Shorts action")
                    } icon: {
                        Image(systemName: isMuted ? AlohaSymbol.mute : AlohaSymbol.unmute)
                    }
                }

                Button {
                    step(by: 1)
                } label: {
                    Label {
                        Text("Next short", bundle: .module, comment: "Shorts action")
                    } icon: {
                        Image(systemName: "chevron.down")
                    }
                }
                .disabled(position(offsetBy: 1) == nil)
            }
            .labelStyle(.iconOnly)
            .padding(AlohaMetrics.space3)
            .glassBackgroundEffect()
        }

    #endif

    private func position(offsetBy step: Int) -> String? {
        guard let currentID, let index = shorts.firstIndex(where: { $0.id == currentID })
        else { return nil }
        let next = index + step
        return shorts.indices.contains(next) ? shorts[next].id : nil
    }

    private func step(by step: Int) {
        guard let target = position(offsetBy: step) else { return }
        if reduceMotion {
            currentID = target
        } else {
            withAnimation(.snappy) { currentID = target }
        }
    }

    // MARK: - Page

    private func page(_ status: Status, isCurrent: Bool, insets: EdgeInsets) -> some View {
        GeometryReader { geometry in
            let videoSize = ShortsPageGeometry.videoSize(
                in: geometry.size, fullScreen: shellUsesTabBar)
            let detached = ShortsPageGeometry.fitsSideControls(in: geometry.size, video: videoSize)
            let contentInsets =
                shellUsesTabBar
                ? insets : EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
            ZStack {
                Color.clear.contentShape(Rectangle())

                ZStack {
                    Color.black
                    if let attachment = status.displayed.mediaAttachments.first(
                        where: { $0.isVideo })
                    {
                        if shellUsesTabBar && isCurrent && !status.displayed.sensitive
                            && status.displayed.spoilerText.isEmpty
                        {
                            RemoteImage(
                                url: attachment.previewURL, blurhash: attachment.blurhash,
                                contentMode: .fill
                            )
                            .blur(radius: 70).opacity(0.3).accessibilityHidden(true)
                        }
                        ShortPlayer(
                            attachment: attachment,
                            statusID: status.displayed.id,
                            apiBase: session.capabilities.apiBase,
                            session: session,
                            isCurrent: isCurrent,
                            isMuted: isMuted,
                            isPaused: isPaused,
                            loops: session.settings.loopShorts,
                            // Sensitive shorts are not autoplayed under blur or hide —
                            // a consent decision, and it stands.
                            isCovered: status.displayed.sensitive
                                && !session.settings.sensitiveMediaPolicy.allowsAutomaticReveal,
                            progress: isCurrent ? progress : nil,
                            onWatched: { position, duration in
                                await report(status: status, position: position, duration: duration)
                            })
                    }

                    // Without scrims, white overlay text vanishes over a bright frame.
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.6), location: 0),
                            .init(color: .black.opacity(0.5), location: 0.55),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 200)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.7)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 260)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)

                    if isCurrent {
                        ShortsProgressBar(progress: progress)
                            .padding(.bottom, contentInsets.bottom)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }

                    if hearted == status.id {
                        Image(systemName: AlohaSymbol.favouriteFilled)
                            .font(.system(size: 110))
                            .foregroundStyle(palette.favourite)
                            .shadow(radius: 12)
                            .background {
                                if !reduceMotion {
                                    CelebrationBurst(kind: .hearts, tint: palette.favourite) {}
                                        .frame(width: 18, height: 18)
                                        .scaleEffect(6)
                                }
                            }
                            .transition(
                                reduceMotion
                                    ? .opacity : .scale(scale: 0.4).combined(with: .opacity)
                            )
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: videoSize.width, height: videoSize.height)
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: shellUsesTabBar ? 0 : 24, style: .continuous)
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { heart(status) }
                .onTapGesture { togglePlayback() }
                .onLongPressGesture(
                    minimumDuration: 0.25,
                    pressing: { pressing in
                        withAnimation(.easeOut(duration: 0.15)) {
                            if pressing {
                                pausedBeforeHold = isPaused
                                isPaused = true
                            } else {
                                isPaused = pausedBeforeHold ?? false
                                pausedBeforeHold = nil
                            }
                        }
                    }, perform: {}
                )
                .overlay {
                    captionOverlay(status, detached: detached)
                        .padding(.top, contentInsets.top)
                        .padding(.bottom, contentInsets.bottom)
                }
                #if os(iOS) || os(visionOS)
                    .accessibilityAction(.magicTap) { togglePlayback() }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func togglePlayback() {
        withAnimation(.easeOut(duration: 0.15)) { isPaused.toggle() }
    }

    private func heart(_ status: Status) {
        ShortsDoubleTapTip().invalidate(reason: .actionPerformed)
        let wasFavourited = status.displayed.favourited
        onAction(.favourite(status))
        guard !wasFavourited else { return }
        // The heart is the whole reward for liking; without it a double tap
        // feels like it did nothing. Undoing a like shows itself in the rail.
        withAnimation(AlohaMotion.heart) { hearted = status.id }
        Task {
            try? await Task.sleep(for: .milliseconds(650))
            withAnimation(AlohaMotion.fadeOut) { hearted = nil }
        }
    }

    /// One set of actions belongs to the viewport. Only the media and caption
    /// participate in paging, so a partially visible neighbour has no controls.
    private func pinnedControls(for status: Status, insets: EdgeInsets) -> some View {
        GeometryReader { proxy in
            let video = ShortsPageGeometry.videoSize(in: proxy.size, fullScreen: shellUsesTabBar)
            let detached = ShortsPageGeometry.fitsSideControls(in: proxy.size, video: video)
            ZStack {
                if detached {
                    HStack {
                        pagingControls
                        Spacer(minLength: 0)
                        fittedRail(status).padding(5).alohaGlassEffect()
                    }
                    .frame(width: video.width + 144)
                    .padding(.vertical, AlohaMetrics.space6)
                } else {
                    fittedRail(status)
                        .environment(\.colorScheme, .dark)
                        .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                        .padding(.trailing, AlohaMetrics.space2)
                        .padding(.top, shellUsesTabBar ? insets.top + 56 : 0)
                        .padding(
                            .bottom, AlohaMetrics.space4 + (shellUsesTabBar ? insets.bottom : 0)
                        )
                        .frame(width: video.width, height: video.height, alignment: .bottomTrailing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func captionOverlay(_ status: Status, detached: Bool) -> some View {
        let displayed = status.displayed
        return caption(status)
            .padding(.leading, AlohaMetrics.space3)
            .padding(
                .trailing,
                AlohaMetrics.space2 + (detached ? 0 : Self.railWidth + AlohaMetrics.space3)
            )
            .padding(.bottom, AlohaMetrics.space4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                Text(
                    "\(displayed.account.bestDisplayName): \(plainText(displayed))",
                    bundle: .module, comment: "Accessibility label for a short"))
    }

    private func caption(_ status: Status) -> some View {
        let displayed = status.displayed
        let text = plainText(displayed)
        let isExpanded = expandedCaption == status.id
        // Text-sized buttons still get a 44pt-tall target; the frames overlap
        // the gaps between lines rather than pushing them apart.
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                onAction(.openProfile(displayed.account))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    EmojiLabel(
                        displayed.account.bestDisplayName, emojis: displayed.account.emojis,
                        relativeTo: .headline
                    ).font(.headline)
                    Text(
                        displayed.account.qualifiedHandle(localHost: session.snapshot.instanceHost)
                    ).font(.caption).opacity(0.85)
                }.lineLimit(1)
                    .frame(minHeight: 44, alignment: .bottomLeading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The tap and the hold on the picture, for someone who cannot
            // make them; every short has a handle, so this is always here.
            .accessibilityAction(
                named: isPaused
                    ? Text("Play", bundle: .module, comment: "Shorts action")
                    : Text("Pause", bundle: .module, comment: "Shorts action")
            ) { togglePlayback() }

            if !text.isEmpty {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                        expandedCaption = isExpanded ? nil : status.id
                    }
                } label: {
                    EmojiLabel(
                        text, emojis: displayed.emojis, relativeTo: .footnote,
                        lineLimit: isExpanded ? 12 : 2
                    )
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                    .padding(.vertical, AlohaMetrics.space1)
                    .frame(minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    Text("Expands the caption", bundle: .module, comment: "Accessibility hint"))
            }

        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let railWidth: CGFloat = 46

    private func fittedRail(_ status: Status) -> some View {
        ViewThatFits(in: .vertical) {
            rail(status).fixedSize(horizontal: false, vertical: true)
            ScrollView { rail(status) }.scrollIndicators(.hidden)
        }.frame(width: Self.railWidth)
    }

    private func rail(_ status: Status) -> some View {
        let displayed = status.displayed
        return VStack(spacing: 6) {
            Button {
                onAction(.openProfile(displayed.account))
            } label: {
                AvatarView(account: displayed.account, size: 38)
                    .overlay(Circle().strokeBorder(.primary, lineWidth: 1.5))
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    "Profile of \(displayed.account.bestDisplayName)",
                    bundle: .module, comment: "Accessibility label for an avatar button"))

            railButton(
                symbol: displayed.favourited ? AlohaSymbol.favouriteFilled : AlohaSymbol.favourite,
                tint: displayed.favourited ? palette.favourite : .primary,
                count: session.settings.showPopularityCounts ? displayed.favouritesCount : nil,
                label: Text(verbatim: StatusActionNames.like(isOn: displayed.favourited))
            ) { onAction(.favourite(status)) }
            .accessibilityIdentifier("shorts.like")

            railButton(
                symbol: AlohaSymbol.repost,
                tint: displayed.reblogged ? palette.boost : .primary,
                count: session.settings.showPopularityCounts ? displayed.reblogsCount : nil,
                label: Text(verbatim: StatusActionNames.boost(isOn: displayed.reblogged))
            ) { onAction(.boost(status)) }

            railButton(
                symbol: AlohaSymbol.comments, tint: .primary,
                count: session.settings.showPopularityCounts ? displayed.repliesCount : nil,
                label: Text("Reply", bundle: .module, comment: "Shorts action")
            ) { onAction(.open(status)) }

            railButton(
                symbol: displayed.bookmarked ? AlohaSymbol.bookmarkFilled : AlohaSymbol.bookmark,
                tint: displayed.bookmarked ? palette.bookmark : .primary,
                count: nil,
                label: Text(verbatim: StatusActionNames.bookmark(isOn: displayed.bookmarked))
            ) { onAction(.bookmark(status)) }

            StatusShareLink(status: status) {
                railLabel(symbol: AlohaSymbol.share, tint: .primary, count: nil)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Share", bundle: .module, comment: "Shorts action"))
            .alohaLargeContentViewer(
                symbol: AlohaSymbol.share,
                label: Text("Share", bundle: .module, comment: "Shorts action"))

            if let activity = watchTogether(from: status) {
                WatchTogetherButton(activity: activity) {
                    railLabel(symbol: "shareplay", tint: .primary, count: nil)
                }
                .buttonStyle(.plain)
                .alohaLargeContentViewer(
                    symbol: "shareplay",
                    label: Text("Watch together", bundle: .module, comment: "SharePlay action"))
            }

            Menu {
                StatusMenu(status: status, onAction: onAction)
            } label: {
                Image(systemName: AlohaSymbol.more)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .tint(.primary)
            #if os(macOS)
                .menuIndicator(.hidden)
            #endif
            .accessibilityLabel(Text("More actions", bundle: .module, comment: "Shorts action"))
            .accessibilityInputLabels([
                Text("More actions", bundle: .module, comment: "Shorts action"),
                Text(
                    "More", bundle: .module,
                    comment: "Voice Control name for the post's More actions menu"),
            ])
            .alohaLargeContentViewer(
                symbol: AlohaSymbol.more,
                label: Text("More actions", bundle: .module, comment: "Shorts action"))
        }
        .animation(reduceMotion ? nil : AlohaMotion.heart, value: displayed.favourited)
    }

    /// The run of shorts from this one on, as the call will watch it: what
    /// this person's feed holds, so everybody sees the same next one.
    private func watchTogether(from status: Status) -> WatchTogetherActivity? {
        guard let start = shorts.firstIndex(where: { $0.id == status.id }) else { return nil }
        let apiBase = session.capabilities.apiBase
        let videos = shorts[start...].prefix(25).compactMap { SharedVideo($0, apiBase: apiBase) }
        // The others accept a run served from one host only
        // (`WatchTogetherActivity.isAcceptableFromPeer`), so it is cut to
        // the videos on the same host as this one.
        guard let host = videos.first?.mediaURL.host()?.lowercased() else { return nil }
        let run = videos.filter { $0.mediaURL.host()?.lowercased() == host }
        return WatchTogetherActivity(kind: .shorts, videos: run, startIndex: 0)
    }

    private func railButton(
        symbol: String, tint: Color, count: Int?, label: Text, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            railLabel(symbol: symbol, tint: tint, count: count)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(Text(verbatim: count?.formatted() ?? ""))
        // The rail's glyphs are drawn at a fixed size over the video, where
        // growing with text would cover the picture; at the accessibility
        // sizes a long press shows each one large instead.
        .alohaLargeContentViewer(symbol: symbol, label: label)
    }

    private func railLabel(symbol: String, tint: Color, count: Int?) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(tint)
            if let count {
                Text(count, format: .number.notation(.compactName))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: count)
                    .padding(.horizontal, 2)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .frame(width: 44, height: count == nil ? 44 : 48)
        .contentShape(Rectangle())
    }

    /// The shape of the feed arriving: one phone-shaped page of stub, which
    /// is what the screen is about to be. It replaces the empty state while
    /// the first page is on the wire — an empty state that says "no shorts
    /// yet" before the server has been asked is a lie.
    private var shortsSkeleton: some View {
        VStack(spacing: AlohaMetrics.space4) {
            RoundedRectangle(cornerRadius: AlohaMetrics.cornerLarge, style: .continuous)
                .fill(palette.surfaceRaised)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, AlohaMetrics.space2)
            HStack {
                Spacer()
                RoundedRectangle(cornerRadius: 4)
                    .fill(palette.surfaceRaised)
                    .frame(width: 56, height: 8)
                Spacer()
            }
        }
        .accessibilityLabel(Text("Loading shorts", bundle: .module, comment: "Shorts loading"))
    }

    private var emptyState: some View {
        VStack(spacing: AlohaMetrics.space3) {
            Image(systemName: FeedMode.shorts.symbolName)
                .font(.largeTitle)
            Text("No shorts yet", bundle: .module, comment: "Empty Shorts mode")
                .font(.headline)
            if feed == .home {
                Text(
                    "Nobody you follow has posted a short. Try Global.",
                    bundle: .module, comment: "Shorts empty state on the following feed"
                )
                .font(.footnote)
                .multilineTextAlignment(.center)
            } else if !session.capabilities.onlyVideoFilter {
                Text(
                    "This server can't filter by media type, so this may take a moment to fill.",
                    bundle: .module, comment: "Shorts empty state on a server without only_video"
                )
                .font(.footnote)
                .multilineTextAlignment(.center)
            }
            // Pages the filter emptied are no proof there are no shorts
            // further down. Not asked for by appearing: this state comes
            // back after every empty run, and would keep asking by itself.
            if model.canLoadOlder || model.isPagingOlder {
                OlderPostsFooter(isLoading: model.isPagingOlder, loadsOnAppear: false) {
                    Task { await model.loadOlder() }
                }
            }
        }
        .foregroundStyle(shellUsesTabBar ? Color.white : palette.label)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func plainText(_ status: Status) -> String {
        RichTextCache.shared.immediatePlainText(for: status)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reported per reader, never federated, never shown to anybody else.
    private func report(status: Status, position: Double, duration: Double) async {
        guard session.capabilities.watchPositions,
            WatchPositionRules.shouldReport(position: position, duration: duration)
        else { return }

        try? await session.supportStore.recordWatchPosition(
            accountID: session.id, statusID: status.displayed.id,
            position: position, duration: duration)
        _ = try? await session.client.send(
            Endpoint.video.reportWatched(
                status.displayed.id, position: position, duration: duration))
    }
}

/// The hairline of playback along the foot of the pager.
nonisolated enum ShortsPageGeometry {
    /// The breathing room a short keeps inside a regular-width page: the
    /// video is a centred 9:16 column, never a letterboxed sprawl, the way
    /// Reels sits inside an iPad window.
    static let pageInset: CGFloat = 24

    static func fitsSideControls(in page: CGSize, video: CGSize) -> Bool {
        page.width - video.width >= 160 && page.height >= 320
    }

    static func videoSize(in available: CGSize, fullScreen: Bool) -> CGSize {
        guard !fullScreen, available.width > 0, available.height > 0 else { return available }
        let width = min(
            available.width - 2 * pageInset,
            (available.height - 2 * pageInset) * 9 / 16)
        let bounded = max(width, 0)
        return CGSize(width: bounded, height: bounded * 16 / 9)
    }
}

private struct ShortsProgressBar: View {
    let progress: PlaybackProgress

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.25))
                Rectangle()
                    .fill(.white)
                    .frame(width: proxy.size.width * min(max(progress.fraction, 0), 1))
            }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One short's player. At most three live instances exist across the pager.
struct ShortPlayer: View {
    let attachment: MediaAttachment
    let statusID: String
    let apiBase: URL
    let session: AccountSession?
    let isCurrent: Bool
    let isMuted: Bool
    let isPaused: Bool
    let loops: Bool
    let isCovered: Bool
    let progress: PlaybackProgress?
    let onWatched: (Double, Double) async -> Void

    @State private var player: AVPlayer?
    @State private var isReady = false
    @State private var looper: Any?
    @State private var ticker: Any?
    @State private var watcher: Task<Void, Never>?
    @State private var sourceIndex = 0
    @State private var retryCount = 0
    @State private var playbackFailed = false
    @State private var playbackErrorDetail: String?
    @State private var progressiveHeadersAvailable = false

    private var sources: [VideoSource] {
        VideoSourceResolver.sources(
            for: attachment, statusID: statusID, apiBase: apiBase,
            isRemote: VideoSourceResolver.isRemote(attachment))
    }

    private func orderedPlaybackSources() async -> [VideoSource] {
        let all = sources
        progressiveHeadersAvailable = false
        guard all.contains(where: { $0.kind != .progressive }),
            let progressiveURL = PlaybackReadiness.progressiveSourceURL(in: all), let session
        else { return all }
        let headers = await session.client.mediaRequestHeaders(for: progressiveURL)
        progressiveHeadersAvailable = !headers.isEmpty
        return PlaybackReadiness.orderedSources(all, authenticated: !headers.isEmpty)
    }

    var body: some View {
        ZStack {
            if isCovered {
                RemoteImage(
                    url: attachment.previewURL, blurhash: attachment.blurhash, contentMode: .fill
                )
                .overlay(.ultraThinMaterial)
                .overlay {
                    VStack(spacing: AlohaMetrics.space2) {
                        Image(systemName: AlohaSymbol.sensitive).font(.title)
                        Text("Sensitive content", bundle: .module, comment: "Shorts cover")
                    }
                    .foregroundStyle(.white)
                }
            } else {
                if let player {
                    // Keep the rendering surface attached while the poster
                    // covers it; the item can wait on that surface to become ready.
                    PlayerSurface(player: player, showsControls: false, preservesFrame: true)
                        .accessibilityHidden(!isReady)
                    if !isReady {
                        RemoteImage(
                            url: attachment.previewURL, blurhash: attachment.blurhash,
                            contentMode: .fill
                        )
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                    }
                } else {
                    RemoteImage(
                        url: attachment.previewURL, blurhash: attachment.blurhash,
                        contentMode: .fill
                    )
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
            }
            if isCurrent && !isCovered && !isReady {
                if playbackFailed {
                    PlaybackFailureView(
                        message: String(
                            localized: "This video could not be played.", bundle: .module),
                        detail: playbackErrorDetail
                    ) {
                        sourceIndex = 0
                        retryCount += 1
                    }
                } else {
                    ProgressView().tint(.white)
                }
            }
            if isCurrent && !isCovered && isReady && isPaused {
                Image(systemName: AlohaSymbol.play)
                    .font(.title).foregroundStyle(.white).frame(width: 72, height: 72)
                    .alohaGlassEffect(in: Circle())
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .task(
            id:
                "\(session?.id.uuidString ?? "none"):\(isCurrent):\(isCovered):\(sourceIndex):\(retryCount)"
        ) {
            await manage()
        }
        .onChange(of: isMuted) { _, muted in player?.isMuted = muted }
        .onChange(of: isPaused) { _, paused in
            // Whatever the autoplay setting: it decides how a short starts,
            // and this is the person starting or stopping it.
            guard isCurrent else { return }
            if paused { player?.pause() } else { player?.play() }
        }
        .onDisappear { teardown() }
    }

    private func manage() async {
        guard isCurrent, !isCovered else {
            teardown()
            sourceIndex = 0
            return
        }
        teardown()
        playbackFailed = false
        playbackErrorDetail = nil
        let playbackSources = await orderedPlaybackSources()
        guard !Task.isCancelled, isCurrent else { return }
        guard playbackSources.indices.contains(sourceIndex) else {
            playbackFailed = true
            return
        }

        // Every rung is judged before anything is shown: a pager full of
        // players bound to items that never became playable is a pager full
        // of black rectangles, and the poster behind each one is the honest
        // answer until a source actually works.
        for index in sourceIndex..<playbackSources.count {
            let source = playbackSources[index]
            guard !Task.isCancelled, isCurrent else { return }
            let headers = await session?.client.mediaRequestHeaders(for: source.url) ?? [:]
            switch await PlaybackReadiness.open(url: source.url, headers: headers, deadline: .zero)
            {
            case .playable(let newPlayer, let item, let ready):
                guard !Task.isCancelled, isCurrent else {
                    newPlayer.replaceCurrentItem(with: nil)
                    return
                }
                isReady = ready
                watch(item, at: index, in: playbackSources)
                await start(newPlayer, item: item)
                return
            case .rejected(let reason):
                PlaybackLog.logger.error("short rung rejected: \(reason, privacy: .public)")
                playbackErrorDetail = reason
            }
        }
        guard !Task.isCancelled else { return }
        playbackFailed = true
    }

    /// Lifts the poster the moment there is a frame behind it — a rung can
    /// open before it has parsed far enough to draw — and drops the player if
    /// the file collapses after having opened. It keeps listening after
    /// `readyToPlay` for that late failure; the status is observed, so
    /// listening costs nothing while nothing changes.
    private func watch(_ item: AVPlayerItem, at rung: Int, in sources: [VideoSource]) {
        watcher = Task { @MainActor in
            let watchdog = Task { @MainActor in
                try? await Task.sleep(for: PlaybackReadiness.stallDeadline)
                guard !Task.isCancelled, !isReady, isCurrent else { return }
                playbackErrorDetail = diagnostic(for: item, url: sources[rung].url)
                PlaybackLog.logger.error(
                    "short rung stalled rung=\(rung) \(sources[rung].url.absoluteString, privacy: .private)"
                )
                teardown()
                if rung + 1 < sources.count {
                    sourceIndex = rung + 1
                } else {
                    playbackFailed = true
                }
            }
            defer { watchdog.cancel() }

            for await status in PlaybackReadiness.statuses(item) {
                guard !Task.isCancelled else { return }
                switch status {
                case .readyToPlay:
                    isReady = true
                    watchdog.cancel()
                case .failed:
                    playbackErrorDetail = diagnostic(for: item, url: sources[rung].url)
                    PlaybackLog.logger.error(
                        "short failed after opening: \(item.error?.localizedDescription ?? "unknown", privacy: .public)"
                    )
                    watchdog.cancel()
                    teardown()
                    if rung + 1 < sources.count {
                        sourceIndex = rung + 1
                    } else {
                        playbackFailed = true
                    }
                    return
                default:
                    break
                }
            }
        }
    }

    private func diagnostic(for item: AVPlayerItem, url: URL) -> String {
        let detail = PlaybackReadiness.describe(url: url, error: item.error)
        #if DEBUG
            if MockMode.isMediaMode {
                let playerState =
                    player.map {
                        "status=\($0.status), time=\($0.timeControlStatus), rate=\($0.rate)"
                    } ?? "missing"
                let resolvedSources = sources
                let progressiveURL = PlaybackReadiness.progressiveSourceURL(in: resolvedSources)
                let mediaLog = FileManager.default.urls(
                    for: .documentDirectory, in: .userDomainMask
                ).first.flatMap {
                    try? String(
                        contentsOf: $0.appending(path: "mock-media.log"), encoding: .utf8)
                }
                let fileRequestCount: Int
                if let progressiveURL, let mediaLog {
                    fileRequestCount =
                        mediaLog.split(whereSeparator: { $0.isNewline })
                        .filter { $0.contains("GET \(progressiveURL.path)") }
                        .count
                } else {
                    fileRequestCount = 0
                }
                let sourceDescription = resolvedSources.map {
                    "\($0.kind)=\($0.url.absoluteString)"
                }.joined(separator: "|")
                let recentMediaRequests =
                    mediaLog?.split(whereSeparator: { $0.isNewline })
                    .filter { $0.contains("/media/") || $0.contains("response ") }
                    .suffix(12)
                    .joined(separator: "; ")
                    .prefix(500) ?? "none"
                let diagnostics = [
                    "item=\(item.status)", playerState, "paused=\(isPaused)",
                    "api=\(apiBase.absoluteString)",
                    "sources=\(sourceDescription)",
                    "fileToken=\(progressiveHeadersAvailable)",
                    "fileRequests=\(fileRequestCount)", "media=\(recentMediaRequests)",
                ]
                return "\(detail) [\(diagnostics.joined(separator: ", "))]"
            }
        #endif
        return detail
    }

    private func start(_ newPlayer: AVPlayer, item: AVPlayerItem) async {
        newPlayer.isMuted = isMuted
        newPlayer.actionAtItemEnd = loops ? .none : .pause
        player = newPlayer

        if loops {
            looper = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { _ in
                newPlayer.seek(to: .zero)
                newPlayer.play()
            }
        }

        // Four ticks a second is enough for a hairline to read as motion.
        ticker = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { time in
            let duration = item.duration.seconds
            guard duration.isFinite, duration > 0 else { return }
            // Delivered on the main queue, which is the main actor.
            MainActor.assumeIsolated { progress?.fraction = time.seconds / duration }
        }

        // Where this short was a moment ago, if its player was just rebuilt.
        if let handed = PlaybackHandover.shared.position(for: attachment.id) {
            _ = await newPlayer.seek(
                to: CMTime(seconds: handed.seconds, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, isCurrent, player === newPlayer else { return }
        }

        // Paused already reflects Autoplay video, and any tap made while
        // this was loading.
        if !isPaused { newPlayer.play() }

        // Report as it goes, coalesced well inside the server's 600-a-minute,
        // and only a position that moved: a short left paused said the same
        // one again every ten seconds.
        var reported: Double?
        while !Task.isCancelled, isCurrent, player != nil {
            try? await Task.sleep(for: .seconds(WatchPositionRules.reportInterval))
            let position = newPlayer.currentTime().seconds
            let duration = item.duration.seconds
            if position.isFinite, duration.isFinite, duration > 0,
                WatchPositionRules.hasMoved(to: position, from: reported)
            {
                reported = position
                await onWatched(position, duration)
            }
        }
    }

    private func teardown() {
        watcher?.cancel()
        watcher = nil
        if let player {
            // For the player built in this one's place when the shell is
            // rebuilt — an iPhone Duo folding (`PlaybackHandover`).
            PlaybackHandover.shared.record(
                player.currentTime().seconds, wasPlaying: player.rate > 0, for: attachment.id)
        }
        if let ticker { player?.removeTimeObserver(ticker) }
        ticker = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isReady = false
        if let looper { NotificationCenter.default.removeObserver(looper) }
        looper = nil
    }
}

/// Whether Shorts start with their sound off.
///
/// The Start muted setting decides. Unmuting while watching is remembered
/// for the rest of this run of the app, per account, so leaving Shorts for a
/// moment does not silence them again — but only for as long as the setting
/// is what it was when the person chose, and never across a relaunch.
enum ShortsSound {
    struct Choice: Equatable, Sendable {
        /// The setting when the person chose.
        let setting: Bool
        let muted: Bool
    }

    private static var remembered: [UUID: Choice] = [:]

    nonisolated static func startsMuted(setting: Bool, remembered: Choice?) -> Bool {
        guard let remembered, remembered.setting == setting else { return setting }
        return remembered.muted
    }

    static func startsMuted(accountID: UUID, setting: Bool) -> Bool {
        startsMuted(setting: setting, remembered: remembered[accountID])
    }

    static func remember(muted: Bool, accountID: UUID, setting: Bool) {
        remembered[accountID] = Choice(setting: setting, muted: muted)
    }
}
