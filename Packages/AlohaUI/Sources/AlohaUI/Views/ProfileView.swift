// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaModels
import AlohaNetwork
import Charts
import SwiftUI

/// A profile the way Nextcloud Social lays one out: banner, avatar with a
/// stories ring, name and handle, the note, the fields, featured hashtags, a
/// twelve-week rhythm strip, pinned posts, then the tabs — Posts, Photos,
/// Videos, Tagged and Collections, and on your own profile Saved, Drafts and
/// Statistics — all on one scrolling page (docs/05 §5).
public struct ProfileView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private let accountID: String
    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var account: Account?
    @State private var relationship: Relationship?
    @State private var highlights: ProfileHighlights?
    @State private var featuredTags: [FeaturedTag] = []
    @State private var pinned: [Status] = []
    @State private var familiar: [Account] = []
    @State private var stories: [Story] = []
    @State private var collections: [Collection] = []
    /// The width the collections grid is drawn in, for its column count.
    /// Zero until the first layout pass, which reads as the narrow case.
    @State private var collectionsWidth: CGFloat = 0
    @State private var tab: Tab
    /// Which half of Saved is showing: Favorites or Bookmarks.
    @State private var savedKind: SavedKind
    @State private var errorMessage: String?
    /// Whether the profile is on its way. Starts true so the skeleton shows
    /// until the first load has had its say.
    @State private var isLoading = true
    @State private var noteDraft = ""
    @State private var isEditingNote = false
    @State private var isConfirmingDomainBlock = false
    @State private var isConfirmingRemoveFollower = false
    @State private var playingStoriesFrom: Int?
    /// A local account's Bluesky handle, which only the server's own account
    /// route attaches (`/api/v1/account/{username}/info`).
    @State private var localBluesky: BlueskyAccountReference?
    /// Whether the Posts tab carries the account's boosts too. On by default,
    /// as Mastodon shows a profile; off asks the server (`exclude_reblogs`)
    /// rather than thinning out a page that has already arrived.
    @State private var showsBoosts = true
    /// A featured hashtag picked to narrow the Posts tab (`tagged`).
    @State private var taggedFilter: String?
    /// The accounts the reader features on their own profile.
    @State private var endorsed: [Account] = []

    enum Tab: String, CaseIterable, Identifiable {
        // Nextcloud Social's own profile tabs, in its order (`useProfileKinds`).
        case posts, photos, videos, tagged, collections
        /// Only on the reader's own profile, after the public tabs.
        case saved, drafts, statistics
        var id: String { rawValue }
    }

    /// The two lists behind Saved, as the web's sub-switch has them.
    enum SavedKind: String, CaseIterable, Identifiable, Sendable {
        case favorites, bookmarks
        var id: String { rawValue }
    }

    public init(
        accountID: String, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.init(accountID: accountID, session: session, start: .posts, onAction: onAction)
    }

    /// A profile opened on one of its tabs — the reader's own Saved, Drafts
    /// or Statistics, for the routes that used to open screens of their own.
    init(
        accountID: String, session: AccountSession, start: ProfileStart,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.accountID = accountID
        self.session = session
        self.onAction = onAction
        let isOwn = accountID == session.snapshot.serverAccountID
        // A tab this profile does not have — somebody else's Drafts, or
        // Statistics on a server that keeps none — opens on Posts.
        let tabs = Self.tabs(isOwn: isOwn, capabilities: session.capabilities)
        _tab = State(initialValue: tabs.contains(start.tab) ? start.tab : .posts)
        _savedKind = State(initialValue: start.saved)
    }

    private var isOwn: Bool { accountID == session.snapshot.serverAccountID }

    private var availableTabs: [Tab] {
        Self.tabs(isOwn: isOwn, capabilities: session.capabilities)
    }

    public var body: some View {
        Group {
            if let account {
                content(account)
            } else if let errorMessage {
                AlohaErrorStrip(
                    message: errorMessage,
                    title: String(
                        localized: "Couldn't load this profile", bundle: .module,
                        comment: "Profile error title"),
                    style: .placeholder
                ) {
                    Task { await load() }
                }
                .frame(maxHeight: .infinity)
            } else if isLoading {
                // The profile arriving is the shape of a profile.
                SkeletonListRow(person: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                // The load was called off before anything came back: not an
                // error, but not a skeleton that never ends either.
                AlohaErrorStrip(
                    message: String(
                        localized: "This profile didn't finish loading.", bundle: .module,
                        comment: "Profile load was interrupted before anything arrived"),
                    style: .placeholder
                ) {
                    Task { await load() }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .navigationTitle(account?.bestDisplayName ?? "")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
        .alohaRefreshable { await load() }
        .alert(
            Text("Note about this account", bundle: .module, comment: "Account note alert title"),
            isPresented: $isEditingNote
        ) {
            TextField(
                String(
                    localized: "Only you can see this", bundle: .module,
                    comment: "Account note placeholder"),
                text: $noteDraft)
            Button {
                Task { await saveNote() }
            } label: {
                Text("Save", bundle: .module, comment: "Account note action")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", bundle: .module, comment: "Account note action")
            }
        }
        .confirmationDialog(
            Text(
                "Block everyone on \(account?.host ?? "")?", bundle: .module,
                comment: "Domain block title"),
            isPresented: $isConfirmingDomainBlock, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { await blockDomain() }
            } label: {
                Text("Block domain", bundle: .module, comment: "Domain block action")
            }
        } message: {
            Text(
                "You will not see posts from that server, and its people cannot follow you.",
                bundle: .module, comment: "Domain block detail")
        }
        .confirmationDialog(
            Text("Remove this follower?", bundle: .module, comment: "Remove follower title"),
            isPresented: $isConfirmingRemoveFollower, titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                Task { await update(with: Endpoint.profile.removeFromFollowers(accountID)) }
            } label: {
                Text("Remove from followers", bundle: .module, comment: "Remove follower action")
            }
        } message: {
            Text(
                "They are not told, and can follow you again.", bundle: .module,
                comment: "Remove follower detail")
        }
        .fullScreenCoverIfAvailable(
            item: Binding(
                get: { playingStoriesFrom.map { StoryStart(index: $0) } },
                set: { playingStoriesFrom = $0?.index })
        ) { start in
            StoryPlayer(stories: stories, startIndex: start.index, session: session)
        }
    }

    // MARK: - Layout

    @State private var profileWidth: CGFloat = 0

    private var wideProfile: Bool {
        #if os(iOS)
            !usesTabs && profileWidth >= 740 && typeSize <= .xLarge
        #else
            false
        #endif
    }

    private var bannerHeight: CGFloat {
        #if os(iOS)
            if !usesTabs { return min(300, max(168, profileWidth * 0.235)) }
        #endif
        return usesBannerActions ? 168 : 130
    }

    private var pinnedWidth: CGFloat {
        guard wideProfile else { return 220 }
        let columns = max(3, floor(profileWidth / 300))
        return floor(
            (profileWidth - 2 * AlohaMetrics.space4
                - (columns - 1) * AlohaMetrics.space3) / columns)
    }

    private func content(_ account: Account) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                header(account)

                if !featuredTags.isEmpty { featuredTagChips }
                if !wideProfile && isOwn && !endorsed.isEmpty { endorsedStrip }
                if let highlights, highlights.available { highlightsStrip(highlights) }
                if !pinned.isEmpty && tab == .posts { pinnedStrip }

                Section {
                    tabContent(account)
                } header: {
                    tabBar
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            profileWidth = $0
        }
        #if os(macOS)
            .background(alignment: .top) { backdrop(account) }
        #endif
        .background(palette.background)
    }

    #if os(macOS)
        /// The person's banner again, out of focus, behind the top of the
        /// window: across the margins and up under the toolbar, so the
        /// profile's own colour is what the glass above it picks up. Wider
        /// than the reading column on purpose, and faded out before the posts.
        private func backdrop(_ account: Account) -> some View {
            RemoteImage(url: account.preferredHeaderURL) {
                LinearGradient(
                    colors: [
                        Monogram.colour(for: account.acct, lightness: 0.46),
                        Monogram.colour(for: account.acct, lightness: 0.30),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .frame(width: 2600, height: 340)
            .clipped()
            .blur(radius: 70)
            .opacity(0.55)
            .mask {
                LinearGradient(
                    colors: [.black, .black.opacity(0.6), .clear],
                    startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    #endif

    /// Your own profile has more tabs than an iPhone is wide, so the strip
    /// scrolls, and keeps the selected tab in view: a deep link to Drafts
    /// or Saved lands on a tab that would otherwise start off screen.
    @ViewBuilder
    private var tabBar: some View {
        if wideProfile {
            ViewThatFits(in: .horizontal) {
                Picker(selection: $tab) {
                    ForEach(availableTabs) { option in
                        title(for: option).tag(option)
                    }
                } label: {
                    Text("Profile", bundle: .module, comment: "Profile tab picker")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
                .padding(.horizontal, AlohaMetrics.space4)
                .padding(.vertical, AlohaMetrics.space2)
                .accessibilityIdentifier("profile-tabs")
                scrollingTabs
            }
            .background(.bar)
        } else {
            scrollingTabs
        }
    }

    private var scrollingTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: AlohaMetrics.space2) {
                    ForEach(availableTabs) { option in
                        Button {
                            withAnimation(AlohaMotion.fadeOut) { tab = option }
                        } label: {
                            title(for: option)
                                .font(.subheadline.weight(tab == option ? .semibold : .regular))
                                .foregroundStyle(tab == option ? palette.onAccent : palette.label)
                                .padding(.horizontal, AlohaMetrics.space3)
                                .frame(minHeight: 44)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .alohaGlassEffect(
                            .regular.tint(tab == option ? palette.accent : nil).interactive(),
                            in: Capsule()
                        )
                        .accessibilityAddTraits(
                            tab == option ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, AlohaMetrics.space4)
                .padding(.vertical, AlohaMetrics.space2)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("profile-tabs")
            .onAppear { proxy.scrollTo(tab.id, anchor: .center) }
            .onChange(of: tab) { _, selected in
                withAnimation(AlohaMotion.fadeOut) {
                    proxy.scrollTo(selected.id, anchor: .center)
                }
            }
        }
        .background(palette.background)
    }

    private func title(for tab: Tab) -> Text {
        switch tab {
        case .posts: Text("Posts", bundle: .module, comment: "Profile tab")
        case .photos: Text("Photos", bundle: .module, comment: "Profile tab")
        case .videos: Text("Videos", bundle: .module, comment: "Profile tab")
        case .collections: Text("Collections", bundle: .module, comment: "Profile tab")
        case .tagged: Text("Tagged", bundle: .module, comment: "Profile tab")
        case .saved: Text("Saved", bundle: .module, comment: "Profile tab, own profile only")
        case .drafts: Text("Drafts", bundle: .module, comment: "Profile tab, own profile only")
        case .statistics:
            Text("Statistics", bundle: .module, comment: "Profile tab, own profile only")
        }
    }

    @ViewBuilder
    private func tabContent(_ account: Account) -> some View {
        switch tab {
        case .posts:
            postsFilterBar.profileReadingWidth
            statusList(
                .home,
                ProfilePostFilter(includeBoosts: showsBoosts, tagged: taggedFilter))
        case .photos:
            // `media_type` keeps the pictures to this tab and the videos to the
            // next; a server without it reads `only_media` and shows both.
            statusList(.photos, ProfilePostFilter(mediaKind: .image))
        case .videos:
            statusList(.video, ProfilePostFilter(mediaKind: .video))
        case .collections:
            collectionsGrid
        case .tagged:
            TaggedGrid(accountID: accountID, session: session, onAction: onAction)
                .padding(.top, AlohaMetrics.space2)
        case .saved:
            savedSwitch.profileReadingWidth
            savedList
        case .drafts:
            ProfileDraftsTab(session: session, onAction: onAction)
        case .statistics:
            StatisticsView(session: session)
        }
    }

    /// Favorites or Bookmarks, the switch the web's Saved tab has.
    private var savedSwitch: some View {
        Picker(selection: $savedKind) {
            Text("Favorites", bundle: .module, comment: "Profile Saved tab switch").tag(
                SavedKind.favorites)
            Text("Bookmarks", bundle: .module, comment: "Profile Saved tab switch").tag(
                SavedKind.bookmarks)
        } label: {
            Text(
                "Which saved posts to show", bundle: .module,
                comment: "Profile Saved tab switch label")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .padding(.horizontal, AlohaMetrics.space4)
        .padding(.vertical, AlohaMetrics.space2)
    }

    /// The posts you liked or bookmarked, as their own timelines had them.
    private var savedList: some View {
        let source: TimelineSource = savedKind == .favorites ? .favourites : .bookmarks
        let key = TimelineKey(mode: .home, source: source)
        return ProfileStatusList(key: key, session: session, onAction: onAction)
            .id(key.storageKey)
            .profileReadingWidth
    }

    /// One tab's posts. Keyed on the narrowing, so changing it starts a fresh
    /// list rather than mixing pages asked for under two different filters.
    private func statusList(_ mode: FeedMode, _ filter: ProfilePostFilter) -> some View {
        let key = TimelineKey(mode: mode, source: .profile(id: accountID, filter: filter))
        return ProfileStatusList(key: key, session: session, onAction: onAction)
            .id(key.storageKey)
            .profileReadingWidth
    }

    /// What narrows the Posts tab: a picked featured hashtag, and whether
    /// boosts are shown.
    private var postsFilterBar: some View {
        HStack(spacing: AlohaMetrics.space2) {
            if let taggedFilter {
                Button {
                    withAnimation(AlohaMotion.fadeOut) { self.taggedFilter = nil }
                } label: {
                    HStack(spacing: AlohaMetrics.space1) {
                        Text(verbatim: "#\(taggedFilter)")
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(palette.secondaryLabel)
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.hashtag)
                    .padding(.horizontal, AlohaMetrics.space3)
                    .frame(minHeight: 32)
                    .background(palette.hashtag.opacity(0.12), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    Text(
                        "Showing posts tagged \(taggedFilter). Show all posts",
                        bundle: .module, comment: "Profile hashtag filter chip"))
            }
            Spacer(minLength: 0)
            Toggle(isOn: $showsBoosts) {
                Text("Boosts", bundle: .module, comment: "Profile posts filter switch")
                    .font(.footnote)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .disabled(taggedFilter != nil)
            .accessibilityHint(
                Text(
                    "Shows or hides the posts this account boosted.",
                    bundle: .module, comment: "Profile boosts switch hint"))
        }
        .padding(.horizontal, AlohaMetrics.space4)
        .padding(.vertical, AlohaMetrics.space1)
    }

    /// The people the reader features on their profile, Mastodon's
    /// endorsements: the ones they would point a stranger to.
    private var endorsedStrip: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Text("People you feature", bundle: .module, comment: "Profile section")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.secondaryLabel)
                .padding(.horizontal, AlohaMetrics.space4)
            ScrollView(.horizontal) {
                HStack(spacing: AlohaMetrics.space3) {
                    ForEach(endorsed) { person in
                        Button {
                            onAction(.openProfile(person))
                        } label: {
                            VStack(spacing: AlohaMetrics.space1) {
                                AvatarView(account: person, size: 48)
                                Text(person.bestDisplayName)
                                    .font(AlohaType.micro)
                                    .lineLimit(1)
                                    .frame(maxWidth: 72)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(person.bestDisplayName))
                    }
                }
                .padding(.horizontal, AlohaMetrics.space4)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, AlohaMetrics.space2)
    }

    // MARK: - Header

    @Environment(\.shellUsesTabBar) private var usesTabs
    @Environment(\.dynamicTypeSize) private var typeSize

    private var usesBannerActions: Bool {
        #if os(iOS) || os(macOS)
            !usesTabs && !typeSize.isAccessibilitySize
        #else
            false
        #endif
    }

    @ViewBuilder
    private func profileActions(_ account: Account) -> some View {
        if isOwn {
            NavigationLink(value: Route.editProfile) {
                Text("Edit profile", bundle: .module, comment: "Profile action")
            }
            .alohaGlassButtonStyle()
        } else {
            relationshipControls(account)
        }
    }

    private func header(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(url: account.preferredHeaderURL) {
                    // No banner: a gradient in the person's own colour rather
                    // than an empty grey band.
                    LinearGradient(
                        colors: [
                            Monogram.colour(for: account.acct, lightness: 0.46),
                            Monogram.colour(for: account.acct, lightness: 0.30),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .frame(maxWidth: .infinity)
                .frame(height: bannerHeight)
                .clipped()
                .overlay(alignment: .bottomTrailing) {
                    if usesBannerActions {
                        AlohaGlassContainer(spacing: 8) {
                            profileActions(account)
                                .controlSize(.large)
                        }
                        .padding(.leading, 108)
                        .padding([.bottom, .trailing], AlohaMetrics.space4)
                    }
                }

                avatar(account)
                    .padding(.leading, AlohaMetrics.space4)
                    .offset(y: wideProfile ? 40 : 28)
            }
            .padding(.bottom, wideProfile ? 40 : 28)

            HStack(alignment: .top, spacing: AlohaMetrics.space5) {
                identity(account)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if wideProfile {
                    VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                        stats(account)
                            .padding(.horizontal, AlohaMetrics.space4)
                        if isOwn && !endorsed.isEmpty { endorsedStrip }
                    }
                    .frame(width: min(390, profileWidth * 0.42), alignment: .leading)
                }
            }
            .padding(.horizontal, AlohaMetrics.space4)
        }
        .padding(.bottom, AlohaMetrics.space2)
    }

    private func identity(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: AlohaMetrics.space1) {
                        EmojiLabel(
                            account.bestDisplayName, emojis: account.emojis,
                            relativeTo: .title2, lineLimit: 2
                        )
                        .font(AlohaType.display)
                        if account.locked {
                            Image(systemName: AlohaSymbol.lock)
                                .font(.caption)
                                .foregroundStyle(palette.tertiaryLabel)
                                .accessibilityLabel(
                                    Text(
                                        "Approves followers", bundle: .module,
                                        comment: "Locked account badge"))
                        }
                        if account.bot {
                            Image(systemName: "gearshape.2")
                                .font(.caption)
                                .foregroundStyle(palette.tertiaryLabel)
                                .accessibilityLabel(
                                    Text(
                                        "Automated account", bundle: .module,
                                        comment: "Bot badge"))
                        }
                        if let verification = account.verification {
                            verificationBadge(verification)
                        }
                    }
                    handleLine(account)
                    if let bluesky = account.bluesky ?? localBluesky, bluesky.isShowable {
                        blueskyLine(bluesky)
                    }
                }
                Spacer()
                if !usesBannerActions && !typeSize.isAccessibilitySize {
                    profileActions(account).controlSize(.small)
                }
            }
            if typeSize.isAccessibilitySize {
                profileActions(account)
            }

            relationshipLine

            if !account.note.isEmpty {
                RichTextView(
                    status: Status(
                        id: "note-\(account.id)", content: account.note, account: account)
                ) { link in onAction(.followLink(link)) }
            }

            if let supportLink = account.supportLink {
                Link(destination: supportLink) {
                    Label {
                        Text(
                            "Support \(account.bestDisplayName)", bundle: .module,
                            comment: "Profile action")
                    } icon: {
                        Image(systemName: "heart.circle")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !account.fields.isEmpty { fieldsTable(account) }

            if let note = relationship?.note, !note.isEmpty { privateNote(note) }

            if !wideProfile { stats(account) }

            if !familiar.isEmpty { familiarLine }
        }
    }

    /// The handle, and the pronouns beside it — Aloha Social sends them as
    /// their own field so a client does not have to know which spellings of
    /// "Pronouns" a profile row might use.
    private func handleLine(_ account: Account) -> some View {
        let handle = Text(account.qualifiedHandle(localHost: session.snapshot.instanceHost))
            .textSelection(.enabled)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: AlohaMetrics.space1) {
                handle
                if let pronouns = account.pronouns {
                    Text(verbatim: "·").accessibilityHidden(true)
                    pronounLabel(pronouns)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                handle
                if let pronouns = account.pronouns { pronounLabel(pronouns) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(palette.secondaryLabel)
    }

    private func pronounLabel(_ pronouns: String) -> some View {
        Text(pronouns)
            .accessibilityLabel(
                Text("Pronouns: \(pronouns)", bundle: .module, comment: "Profile pronouns"))
    }

    /// This instance's verification: who it is in the name of, said in the
    /// label rather than only drawn, because a seal alone says nothing.
    private func verificationBadge(_ verification: AccountVerification) -> some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.caption)
            .foregroundStyle(palette.accent)
            .accessibilityLabel(
                verification.by.isEmpty
                    ? Text("Verified", bundle: .module, comment: "Verified account badge")
                    : Text(
                        "Verified by \(verification.by)", bundle: .module,
                        comment: "Verified account badge")
            )
            .help(
                verification.by.isEmpty
                    ? Text("Verified", bundle: .module, comment: "Verified account badge")
                    : Text(
                        "Verified by \(verification.by)", bundle: .module,
                        comment: "Verified account badge"))
    }

    private func blueskyLine(_ bluesky: BlueskyAccountReference) -> some View {
        let label = Label {
            Text(bluesky.displayHandle)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: "antenna.radiowaves.left.and.right")
        }
        .font(.caption)
        .foregroundStyle(palette.secondaryLabel)
        .lineLimit(1)
        .accessibilityLabel(
            Text(
                "On Bluesky as \(bluesky.displayHandle)", bundle: .module,
                comment: "Profile Bluesky handle"))

        return Group {
            if let url = bluesky.url {
                // The profile's server writes this address, so it is checked
                // like a link in a post (`LinkOpening`).
                Button {
                    LinkOpening.open(url, with: openURL)
                } label: {
                    label
                        // A tap target, not a line of caption text: 44pt tall.
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                label
            }
        }
    }

    /// The ring is the same signal it is in Photos: an unseen story is bright,
    /// a seen one is quiet.
    @ViewBuilder
    private func avatar(_ account: Account) -> some View {
        // A button only where there are stories to play. A disabled button
        // draws its label dimmed, so without stories the picture itself
        // was shown faded on every profile.
        if stories.isEmpty {
            AvatarView(account: account, size: wideProfile ? 100 : 72)
                // A ring of the page colour separates the picture from the
                // banner behind it, whose fallback gradient is drawn in the
                // very same colour as the avatar's monogram.
                .overlay {
                    Circle().strokeBorder(palette.background, lineWidth: 3)
                }
                .accessibilityElement()
                .accessibilityLabel(
                    Text("Profile picture", bundle: .module, comment: "Profile avatar"))
        } else {
            let allSeen = stories.allSatisfy(\.seen)
            Button {
                playingStoriesFrom = 0
            } label: {
                AvatarView(account: account, size: wideProfile ? 100 : 72)
                    .padding(3)
                    .overlay {
                        Circle().strokeBorder(
                            allSeen
                                ? AnyShapeStyle(palette.separator)
                                : AnyShapeStyle(
                                    AngularGradient(
                                        colors: [
                                            palette.accent, palette.favourite, palette.accent,
                                        ],
                                        center: .center)),
                            lineWidth: allSeen ? 1.5 : 3)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                Text(
                    "Play \(account.bestDisplayName)'s shorts", bundle: .module,
                    comment: "Profile stories ring"))
        }
    }

    @ViewBuilder
    private var relationshipLine: some View {
        if let relationship, !isOwn {
            HStack(spacing: AlohaMetrics.space2) {
                if relationship.followedBy {
                    badge(Text("Follows you", bundle: .module, comment: "Relationship badge"))
                }
                if relationship.endorsed {
                    badge(
                        Text(
                            "Featured on your profile", bundle: .module,
                            comment: "Relationship badge"))
                }
                if relationship.blocking {
                    badge(Text("Blocked", bundle: .module, comment: "Relationship badge"))
                }
                if relationship.muting {
                    badge(Text("Muted", bundle: .module, comment: "Relationship badge"))
                }
                if relationship.domainBlocking {
                    badge(Text("Domain blocked", bundle: .module, comment: "Relationship badge"))
                }
            }
        }
    }

    private func badge(_ text: Text) -> some View {
        text
            .font(AlohaType.micro)
            .foregroundStyle(palette.secondaryLabel)
            .padding(.horizontal, AlohaMetrics.space2)
            .padding(.vertical, 3)
            .background(palette.surfaceRaised, in: Capsule())
    }

    private func privateNote(_ note: String) -> some View {
        Button {
            startEditingNote()
        } label: {
            HStack(alignment: .top, spacing: AlohaMetrics.space2) {
                Image(systemName: "note.text")
                    .foregroundStyle(palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your note", bundle: .module, comment: "Private account note heading")
                        .font(AlohaType.micro)
                        .foregroundStyle(palette.secondaryLabel)
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(palette.label)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(AlohaMetrics.space3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.accent.opacity(0.08),
                in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text("Your note: \(note). Edit", bundle: .module, comment: "Private account note"))
    }

    private func stats(_ account: Account) -> some View {
        // The reader may prefer not to see the crowd's size; the lists stay
        // navigable either way (docs/05 §4).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AlohaMetrics.space4) {
                profileStatistics(account)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 0) {
                profileStatistics(account)
            }
        }
        .font(.footnote)
    }

    @ViewBuilder
    private func profileStatistics(_ account: Account) -> some View {
        let showsCounts = session.settings.showPopularityCounts
        stat(
            showsCounts ? account.statusesCount : nil,
            Text("Posts", bundle: .module, comment: "Profile stat"))
        NavigationLink(value: Route.following(accountID: accountID)) {
            stat(
                showsCounts ? account.followingCount : nil,
                Text("Following", bundle: .module, comment: "Profile stat"))
        }
        .buttonStyle(.plain)
        NavigationLink(value: Route.followers(accountID: accountID)) {
            stat(
                showsCounts ? account.followersCount : nil,
                Text("Followers", bundle: .module, comment: "Profile stat"))
        }
        .buttonStyle(.plain)
    }

    private func stat(_ value: Int?, _ label: Text) -> some View {
        let layout =
            wideProfile
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            if let value {
                Text(value, format: .number.notation(.compactName))
                    .font(wideProfile ? .title2 : .footnote)
                    .fontWeight(.semibold)
                    .fontDesign(.rounded)
            }
            label.foregroundStyle(palette.secondaryLabel)
        }
        .frame(minHeight: AlohaMetrics.tapTargetMin)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// "Followed by Alice, Bob and 3 others you follow."
    private var familiarLine: some View {
        HStack(spacing: AlohaMetrics.space2) {
            HStack(spacing: -8) {
                ForEach(familiar.prefix(3)) { account in
                    AvatarView(account: account, size: 22)
                        .overlay(Circle().strokeBorder(palette.background, lineWidth: 1.5))
                }
            }
            familiarText
                .font(.caption)
                .foregroundStyle(palette.secondaryLabel)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private var familiarText: Text {
        let names = familiar.prefix(2).map(\.bestDisplayName)
        let rest = familiar.count - names.count
        let listed = Text(names.formatted(.list(type: .and)))
        if rest > 0 {
            let others = Text(
                "^[\(rest) other](inflect: true)", bundle: .module,
                comment: "Familiar followers count")
            return Text(
                "Followed by \(listed) and \(others) you follow", bundle: .module,
                comment: "Familiar followers line"
            )
        }
        return Text(
            "Followed by \(listed), whom you follow", bundle: .module,
            comment: "Familiar followers line")
    }

    private func fieldsTable(_ account: Account) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            ForEach(Array(account.fields.enumerated()), id: \.offset) { _, field in
                HStack(alignment: .top, spacing: AlohaMetrics.space2) {
                    Text(field.name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryLabel)
                        .frame(width: 96, alignment: .leading)
                    Text(
                        field.value
                            .replacingOccurrences(
                                of: "<[^>]+>", with: "", options: .regularExpression)
                    )
                    .font(.caption)
                    if field.isVerified {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(palette.boost)
                            .accessibilityLabel(
                                Text("Verified link", bundle: .module, comment: "Profile field"))
                    }
                }
            }
        }
        .padding(AlohaMetrics.space3)
        .background(
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous))
    }

    // MARK: - Featured tags, highlights, pinned

    private var featuredTagChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: AlohaMetrics.space2) {
                ForEach(featuredTags) { tag in
                    let isPicked = taggedFilter?.lowercased() == tag.name.lowercased()
                    // What a featured hashtag is for: this account's posts
                    // with it, as Mastodon's own profile page shows them. The
                    // hashtag's timeline everywhere is one long press away.
                    Button {
                        withAnimation(AlohaMotion.fadeOut) {
                            taggedFilter = isPicked ? nil : tag.name
                            tab = .posts
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: "#\(tag.name)")
                                .font(.footnote.weight(.semibold))
                            if tag.statusesCount > 0 {
                                Text(tag.statusesCount, format: .number.notation(.compactName))
                                    .font(AlohaType.micro)
                                    .foregroundStyle(
                                        isPicked ? palette.onAccent : palette.secondaryLabel)
                            }
                        }
                        .foregroundStyle(isPicked ? palette.onAccent : palette.hashtag)
                        .padding(.horizontal, AlohaMetrics.space3)
                        .frame(minHeight: 32)
                        .background(
                            isPicked ? palette.hashtag : palette.hashtag.opacity(0.12),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        NavigationLink(value: Route.hashtag(tag.name)) {
                            Label {
                                Text(
                                    "Open #\(tag.name) everywhere", bundle: .module,
                                    comment: "Featured tag menu")
                            } icon: {
                                Image(systemName: "number")
                            }
                        }
                    }
                    .accessibilityLabel(
                        Text(
                            "Featured hashtag \(tag.name)", bundle: .module,
                            comment: "Featured tag chip")
                    )
                    .accessibilityHint(
                        Text(
                            "Shows this account's posts with the hashtag.",
                            bundle: .module, comment: "Featured tag chip hint")
                    )
                    .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.horizontal, AlohaMetrics.space4)
            .padding(.vertical, AlohaMetrics.space2)
        }
        .scrollIndicators(.hidden)
    }

    /// The twelve-week rhythm: a sparkline nobody has to read, and the
    /// sentence that reads it for them.
    private func highlightsStrip(_ highlights: ProfileHighlights) -> some View {
        HStack(alignment: .center, spacing: AlohaMetrics.space3) {
            VStack(alignment: .leading, spacing: 2) {
                if let since = highlights.since {
                    Text(
                        "Here since \(since.formatted(.dateTime.month(.wide).year()))",
                        bundle: .module, comment: "Profile highlights join line"
                    )
                    .font(.caption)
                    .foregroundStyle(palette.secondaryLabel)
                }
                Text(
                    "^[\(highlights.total) post](inflect: true) in the last twelve weeks",
                    bundle: .module, comment: "Profile highlights count"
                )
                .font(.footnote.weight(.medium))
                rhythmText(highlights.rhythm)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryLabel)
            }
            Spacer(minLength: AlohaMetrics.space2)
            sparkline(highlights.weeks)
                .frame(width: 120, height: 32)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, AlohaMetrics.space4)
        .padding(.vertical, AlohaMetrics.space2)
        .accessibilityElement(children: .combine)
    }

    private func rhythmText(_ rhythm: ProfileHighlights.Rhythm) -> Text {
        switch rhythm {
        case .quiet: Text("Quiet lately", bundle: .module, comment: "Posting rhythm")
        case .busier: Text("Busier than usual", bundle: .module, comment: "Posting rhythm")
        case .slowing: Text("Slowing down", bundle: .module, comment: "Posting rhythm")
        case .steady: Text("Posting steadily", bundle: .module, comment: "Posting rhythm")
        }
    }

    private func sparkline(_ weeks: [Int]) -> some View {
        let points = Array(weeks.enumerated())
        return Chart {
            ForEach(points, id: \.offset) { point in
                AreaMark(
                    x: .value(
                        String(localized: "Week", bundle: .module, comment: "Chart axis"),
                        point.offset),
                    y: .value(
                        String(localized: "Posts", bundle: .module, comment: "Chart axis"),
                        point.element)
                )
                .foregroundStyle(palette.accent.opacity(0.12))
                .interpolationMethod(.catmullRom)
                LineMark(
                    x: .value(
                        String(localized: "Week", bundle: .module, comment: "Chart axis"),
                        point.offset),
                    y: .value(
                        String(localized: "Posts", bundle: .module, comment: "Chart axis"),
                        point.element)
                )
                .foregroundStyle(palette.accent)
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            if let last = points.last {
                PointMark(
                    x: .value(
                        String(localized: "Week", bundle: .module, comment: "Chart axis"),
                        last.offset),
                    y: .value(
                        String(localized: "Posts", bundle: .module, comment: "Chart axis"),
                        last.element)
                )
                .foregroundStyle(palette.accent)
                .symbolSize(20)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
    }

    /// Pinned posts as a shelf: room for five without pushing the timeline
    /// below the fold.
    private var pinnedStrip: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Label {
                Text("Pinned", bundle: .module, comment: "Pinned posts section")
            } icon: {
                Image(systemName: AlohaSymbol.pin)
            }
            .font(AlohaType.section)
            .foregroundStyle(palette.secondaryLabel)
            .padding(.horizontal, AlohaMetrics.space4)

            ScrollView(.horizontal) {
                HStack(spacing: AlohaMetrics.space3) {
                    ForEach(pinned) { status in
                        pinnedCard(status)
                    }
                }
                .padding(.horizontal, AlohaMetrics.space4)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, AlohaMetrics.space2)
    }

    /// A pinned post on the shelf. A post with a picture shows the picture,
    /// with its words laid over a soft foot in white; a text post is a quiet
    /// card that hugs its words. The shelf used to be grey boxes with an icon
    /// and an age and nothing in them worth tapping.
    private func pinnedCard(_ status: Status) -> some View {
        let target = status.displayed
        let plain = StatusHTMLParser().plainText(target.content)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let caption =
            target.hasContentWarning
            ? target.spoilerText
            : plain.isEmpty
                ? String(
                    localized: "Media post", bundle: .module,
                    comment: "Pinned card without text")
                : plain
        let policy = session.settings.sensitiveMediaPolicy
        // A pinned card is seen before it is opened, so it must reveal no
        // more than a row would: a content warning hides its media until the
        // reader discloses it, and a sensitive post is hidden unless the
        // person asked for automatic reveal. Checking `sensitive` alone let
        // both cases through — a warned post whose flag was false, and any
        // sensitive post for a reader who reveals media automatically.
        let hidden =
            target.hasContentWarning
            || (target.sensitive && !policy.allowsAutomaticReveal)
        let picture =
            hidden
            ? nil
            : target.mediaAttachments.first { $0.type == .image || $0.isVideo }
        let shape = RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)

        return Button {
            onAction(.open(status))
        } label: {
            Group {
                if let picture {
                    ZStack(alignment: .bottomLeading) {
                        RemoteImage(
                            url: picture.displayImageURL, blurhash: picture.blurhash,
                            contentMode: .fill
                        )
                        .frame(width: pinnedWidth, height: wideProfile ? 156 : 132)
                        .clipped()
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.72)],
                            startPoint: .center, endPoint: .bottom
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(caption)
                                .font(.footnote.weight(.medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(PostAge.short(target.createdAt))
                                .font(AlohaType.meta)
                                .opacity(0.85)
                        }
                        .foregroundStyle(.white)
                        .padding(AlohaMetrics.space3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: pinnedWidth, height: wideProfile ? 156 : 132)
                } else {
                    VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                        Text(caption)
                            .font(.footnote)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        Spacer(minLength: 0)
                        HStack(spacing: AlohaMetrics.space2) {
                            if !target.mediaAttachments.isEmpty {
                                Image(systemName: AlohaSymbol.media).font(.caption2)
                            }
                            Text(PostAge.short(target.createdAt))
                                .font(AlohaType.meta)
                        }
                        .foregroundStyle(palette.tertiaryLabel)
                    }
                    .padding(AlohaMetrics.space3)
                    .frame(
                        width: pinnedWidth, height: wideProfile ? 156 : 120, alignment: .topLeading
                    )
                    .background(palette.surfaceRaised)
                }
            }
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.alohaPress)
        .contextMenu { StatusMenu(status: status, onAction: onAction) }
        .accessibilityLabel(
            Text(
                "Pinned post: \(target.account.bestDisplayName). \(caption). \(PostAge.short(target.createdAt))",
                bundle: .module,
                comment: "Accessibility label for a pinned post card: author, caption, age"))
    }

    // MARK: - Collections tab

    private var collectionsGrid: some View {
        // The grid takes its width from the pane it is drawn in, so a wide
        // iPad window shows more collections rather than four stretched ones.
        // `onGeometryChange` rather than a `GeometryReader` in front of the
        // grid: a reader would leave the grid with no width of its own and
        // stretch it to fill the height as well.
        LazyVGrid(
            columns: AlohaMetrics.gridColumns(forWidth: collectionsWidth),
            spacing: AlohaMetrics.space3
        ) {
            ForEach(collections) { collection in
                NavigationLink {
                    CollectionDetailView(
                        session: session, collection: collection, onAction: onAction)
                } label: {
                    VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                        RemoteImage(url: collection.thumbnail)
                            .aspectRatio(1, contentMode: .fill)
                            .clipShape(
                                RoundedRectangle(
                                    cornerRadius: AlohaMetrics.cornerMedium, style: .continuous))
                        Text(collection.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(
                            "^[\(collection.postCount) post](inflect: true)",
                            bundle: .module, comment: "Collection post count"
                        )
                        .font(.caption)
                        .foregroundStyle(palette.secondaryLabel)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(AlohaMetrics.space3)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            collectionsWidth = width
        }
        .overlay {
            if collections.isEmpty {
                ContentUnavailableView {
                    Text("No collections", bundle: .module, comment: "Empty collections")
                } description: {
                    Text(
                        "Collections group photos together.", bundle: .module,
                        comment: "Collections explanation")
                }
                .padding(.top, AlohaMetrics.space6)
            }
        }
        .frame(minHeight: collections.isEmpty ? 240 : 0)
    }

    // MARK: - Relationship controls

    // The follow button and the menu are separate properties: as one
    // expression the HStack took the type-checker past its time limit.
    private func relationshipControls(_ account: Account) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            followButton
            moreMenu(account)
        }
    }

    private var followTitle: Text {
        switch followState {
        case .following: Text("Following", bundle: .module, comment: "Profile action")
        case .requested: Text("Requested", bundle: .module, comment: "Profile action")
        case .notFollowing: Text("Follow", bundle: .module, comment: "Profile action")
        }
    }

    private var followButton: some View {
        Button {
            Task { await toggleFollow() }
        } label: {
            Label {
                followTitle
            } icon: {
                // The glyph says the state as well as the word, and moves
                // from one to the next as the symbol's own transition.
                Image(systemName: followSymbol)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .alohaGlassProminentButtonStyle()
        .animation(reduceMotion ? nil : .snappy, value: followSymbol)
        // From "not following" to "following" only: loading the profile
        // of somebody you already follow goes from nil to following, and is
        // not a follow.
        .alohaSensoryFeedback(.success, trigger: relationship.map { _ in followState }) {
            (old: FollowState?, new: FollowState?) in
            old == .notFollowing && new == .following
        }
    }

    private func moreMenu(_ account: Account) -> some View {
        Menu {
            OpenInNewWindowButton(.profile(accountID: account.id))
            if relationship?.following == true {
                // Nextcloud Social enforces this as a predicate of the
                // timeline query rather than by filtering a page.
                Button {
                    Task { await toggleShowBoosts() }
                } label: {
                    Text(
                        relationship?.showingReblogs == true
                            ? String(
                                localized: "Hide boosts", bundle: .module, comment: "Profile action"
                            )
                            : String(
                                localized: "Show boosts", bundle: .module, comment: "Profile action"
                            ))
                }
                Button {
                    Task { await toggleNotify() }
                } label: {
                    Text(
                        relationship?.notifying == true
                            ? String(
                                localized: "Stop notifying me", bundle: .module,
                                comment: "Profile action")
                            : String(
                                localized: "Notify me about posts", bundle: .module,
                                comment: "Profile action"))
                }
                Button {
                    Task { await toggleEndorse() }
                } label: {
                    Text(
                        relationship?.endorsed == true
                            ? String(
                                localized: "Don't feature on my profile",
                                bundle: .module, comment: "Profile action")
                            : String(
                                localized: "Feature on my profile", bundle: .module,
                                comment: "Profile action"))
                }
                Divider()
            }

            NavigationLink(
                value: Route.conversation(
                    Conversation(id: "new-\(account.id)", accounts: [account]))
            ) {
                Label {
                    Text("Message", bundle: .module, comment: "Profile action")
                } icon: {
                    Image(systemName: AlohaSymbol.directMessage)
                }
            }
            Button {
                onAction(.addToList(account))
            } label: {
                Label {
                    Text("Add to list", bundle: .module, comment: "Profile action")
                } icon: {
                    Image(systemName: AlohaSymbol.list)
                }
            }
            Button {
                startEditingNote()
            } label: {
                Label {
                    (relationship?.note ?? "").isEmpty
                        ? Text("Add a note", bundle: .module, comment: "Profile action")
                        : Text("Edit note", bundle: .module, comment: "Profile action")
                } icon: {
                    Image(systemName: "note.text")
                }
            }
            if relationship?.followedBy == true {
                Button {
                    isConfirmingRemoveFollower = true
                } label: {
                    Label {
                        Text("Remove from followers", bundle: .module, comment: "Profile action")
                    } icon: {
                        Image(systemName: "person.badge.minus")
                    }
                }
            }
            Divider()

            Button(role: .destructive) {
                onAction(.mute(account))
            } label: {
                Text("Mute", bundle: .module, comment: "Profile action")
            }
            Button(role: .destructive) {
                onAction(.block(account))
            } label: {
                Text("Block", bundle: .module, comment: "Profile action")
            }
            if let host = account.host, host != session.snapshot.instanceHost,
                relationship?.domainBlocking != true
            {
                Button(role: .destructive) {
                    isConfirmingDomainBlock = true
                } label: {
                    Text("Block \(host)", bundle: .module, comment: "Profile action")
                }
            }
            Button(role: .destructive) {
                onAction(.report(Status(id: "", account: account)))
            } label: {
                Text("Report", bundle: .module, comment: "Profile action")
            }
        } label: {
            Image(systemName: AlohaSymbol.more)
                .frame(width: 44, height: 32)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .alohaGlassEffect(.regular.interactive(), in: Capsule())
        .accessibilityLabel(Text("More actions", bundle: .module, comment: "Profile action"))
    }

    // MARK: - Loading

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            async let accountTask = session.client.decode(
                Account.self, from: Endpoint.accounts.account(accountID))
            async let relationshipsTask = session.client.decode(
                LossyArray<Relationship>.self,
                from: Endpoint.accounts.relationships([accountID]))

            account = try await accountTask
            relationship = try await relationshipsTask.elements.first
            errorMessage = nil
        } catch {
            // Cancelled: whatever was on screen stays, and with nothing on
            // screen the body offers to load it again.
            guard let message = LoadFailure.message(for: error) else { return }
            await session.handle(error)
            errorMessage = message
        }
        await loadExtras()
    }

    /// Every extra is optional and independent, so each fails on its own.
    private func loadExtras() async {
        async let pinnedTask = session.client.decode(
            LossyArray<Status>.self, from: Endpoint.profile.pinnedStatuses(accountID))
        async let featuredTask = session.client.decode(
            LossyArray<FeaturedTag>.self, from: Endpoint.profile.featuredTags(accountID))
        pinned = (try? await pinnedTask)?.elements ?? []
        featuredTags = (try? await featuredTask)?.elements ?? []

        if session.capabilities.isNextcloudSocial {
            highlights = try? await session.client.decode(
                ProfileHighlights.self, from: Endpoint.profile.highlights(accountID))
            // A local account's Bluesky handle is on the server's own account
            // route only. A remote acct carries a host and has none to give.
            if let account, account.bluesky == nil, !account.acct.contains("@") {
                localBluesky =
                    (try? await session.client.decode(
                        Account.self,
                        from: .socialExtras.accountInfo(username: account.username)))?.bluesky
            }
        }
        if isOwn {
            endorsed =
                (try? await session.client.decode(
                    LossyArray<Account>.self, from: Endpoint.profile.endorsements()))?.elements
                ?? []
        } else {
            familiar =
                (try? await session.client.decode(
                    LossyArray<FamiliarFollowers>.self,
                    from: Endpoint.profile.familiarFollowers([accountID])))?
                .elements.first?.accounts ?? []
        }
        if session.capabilities.stories {
            let live =
                (try? await session.client.decode(
                    LossyArray<Story>.self, from: Endpoint.stories.forAccount(accountID)))?
                .elements ?? []
            stories = live.filter { $0.isLive() }
        }
        if session.capabilities.collections {
            collections =
                (try? await session.client.decode(
                    LossyArray<Collection>.self, from: Endpoint.collections.forAccount(accountID)))?
                .elements ?? []
        }
    }

    private var followState: FollowState {
        relationship?.followState(locked: account?.locked ?? false) ?? .notFollowing
    }

    private var followSymbol: String {
        switch followState {
        case .following: "checkmark"
        case .requested: "clock"
        case .notFollowing: "person.badge.plus"
        }
    }

    private func toggleFollow() async {
        let isFollowing = relationship?.isFollowingOrRequested == true
        let endpoint =
            isFollowing
            ? Endpoint.accounts.simpleAction(accountID, "unfollow")
            : Endpoint.accounts.follow(accountID)
        await update(with: endpoint)
        guard !isFollowing, let relationship else { return }
        await session.settleFollow(relationship, locked: account?.locked ?? false) {
            self.relationship = $0
        }
    }

    private func toggleShowBoosts() async {
        let current = relationship?.showingReblogs ?? true
        await update(with: Endpoint.accounts.follow(accountID, reblogs: !current))
    }

    private func toggleNotify() async {
        let current = relationship?.notifying ?? false
        await update(
            with: Endpoint.accounts.follow(
                accountID, reblogs: relationship?.showingReblogs ?? true, notify: !current))
    }

    private func toggleEndorse() async {
        let current = relationship?.endorsed ?? false
        await update(
            with: current
                ? Endpoint.profile.unendorse(accountID) : Endpoint.profile.endorse(accountID))
    }

    private func startEditingNote() {
        noteDraft = relationship?.note ?? ""
        isEditingNote = true
    }

    private func saveNote() async {
        await update(
            with: Endpoint.profile.setNote(
                accountID, comment: noteDraft.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    private func blockDomain() async {
        guard let host = account?.host else { return }
        do {
            _ = try await session.client.send(Endpoint.accounts.blockDomain(host))
            relationship = try await session.client.decode(
                LossyArray<Relationship>.self,
                from: Endpoint.accounts.relationships([accountID])
            ).elements.first
        } catch {
            await session.handle(error)
        }
    }

    private func update(with endpoint: Endpoint) async {
        do {
            relationship = try await session.client.decode(Relationship.self, from: endpoint)
        } catch {
            await session.handle(error)
        }
    }
}

// MARK: - The tab's posts

/// A timeline drawn inside the profile's own scroll view, so the header
/// scrolls away with the posts instead of pinning them below it.
struct ProfileStatusList: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void
    @State private var model: TimelineModel
    /// The selected post (`statusListNavigation`).
    @State private var selectedID: String?

    init(key: TimelineKey, session: AccountSession, onAction: @escaping (StatusRowAction) -> Void) {
        self.session = session
        self.onAction = onAction
        _model = State(initialValue: TimelineModel(key: key, session: session))
    }

    private var statuses: [Status] { model.rows.compactMap(\.status) }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let errorMessage = model.errorMessage {
                AlohaErrorStrip(message: errorMessage) {
                    Task { await model.refresh() }
                }
                .padding(AlohaMetrics.space4)
            }

            ForEach(statuses) { status in
                StatusRow(
                    status: status,
                    policy: session.settings.sensitiveMediaPolicy,
                    localHost: session.snapshot.instanceHost,
                    filterWarning: model.filterWarning(for: status),
                    canReact: session.capabilities.emojiReactions,
                    isOwn: status.displayed.account.id == session.snapshot.serverAccountID,
                    showsCounts: session.settings.showPopularityCounts,
                    onAction: onAction
                )
                .statusListRow(status.id, ground: nil)
                .padding(.horizontal, AlohaMetrics.space4)
                // A stack, not a list, so there is nothing to swipe; the long
                // press and the drag still work as they do on a timeline.
                .statusRowInteractions(status, session: session, onAction: onAction)
                .onAppear {
                    if status.id == statuses.last?.id {
                        Task { await model.loadOlder() }
                    }
                    model.prefetchMedia(around: status.id)
                }
            }

            // Skeletons until the first fetch is back, and "Nothing here
            // yet" only once one has come back empty — not in the moment
            // before it starts.
            if statuses.isEmpty && (!model.hasCompletedFirstLoad || model.isRefreshing) {
                ForEach(0..<3, id: \.self) { index in
                    SkeletonRow(hasMedia: index == 1)
                        .padding(.horizontal, AlohaMetrics.space4)
                }
            } else if statuses.isEmpty && model.hasSettledLoading {
                ContentUnavailableView {
                    Text("Nothing here yet", bundle: .module, comment: "Empty profile tab")
                }
                .padding(.top, AlohaMetrics.space6)
            }

            if model.canLoadOlder || model.isPagingOlder {
                OlderPostsFooter(isLoading: model.isPagingOlder) {
                    Task { await model.loadOlder() }
                }
            }
        }
        .environment(\.filterVerdicts, model.verdicts)
        // A stack in the profile's scroll view rather than a `List`, so it
        // draws its own selection and takes its own clicks.
        .statusListNavigation(
            selection: $selectedID, ids: statuses.map(\.id),
            status: { [index = model.index] id in index.status(id: id) }, onAction: onAction,
            refresh: { await model.refresh() }, isNativeList: false
        )
        .task { await model.appear() }
        .onChange(of: session.lastPosted?.id) { _, _ in
            guard let posted = session.lastPosted else { return }
            Task { await model.insertOwn(posted) }
        }
    }
}

extension View {
    fileprivate var profileReadingWidth: some View {
        frame(maxWidth: ReadingMeasure.width + 2 * AlohaMetrics.space4)
            .frame(maxWidth: .infinity)
    }
}
