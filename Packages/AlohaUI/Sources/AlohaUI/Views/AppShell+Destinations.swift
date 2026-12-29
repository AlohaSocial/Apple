// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// The screen each route shows, and the titles of the feeds.
extension ThemedAppShell {
    /// A conversation pushed as its own screen, using the same account-scoped
    /// draft and retry key as the split view beside it.
    func pushedConversation(_ conversation: Conversation, session: AccountSession) -> some View {
        let key = ConversationDraftKey(
            accountID: session.id, conversationID: conversation.id)
        return ConversationThreadView(
            conversation: conversation, session: session,
            onAction: { handle($0, session: session) },
            draft: Binding(
                get: { conversationDrafts[key] ?? "" },
                set: { conversationDrafts[key] = $0 }),
            sendKey: Binding(
                get: { conversationSendKeys[key] ?? RetryKey() },
                set: { conversationSendKeys[key] = $0 }))
    }

    /// A screen, root or pushed. `isRoot` is for the sidebar shells, whose
    /// root already wears "New post" and (on iPad) the account menu: a pushed
    /// screen keeps "New post" — writing should never be a Back away — but
    /// not the account menu, which sat beside the Back button there. Nor
    /// does a screen in the iPad's detail column: the primary column beside
    /// it is showing "New post" already, and two would also share ⌘N.
    func destination(
        _ route: Route, session: AccountSession, isRoot: Bool = false
    ) -> some View {
        AnyView(destinationContent(route, session: session))
            .modifier(ContinuityAdvertiser(route: route, session: session))
            // Post actions fail on threads, profiles, Activities and search
            // as well as the timeline; every screen can say so.
            .actionFeedbackToast()
            .toolbar {
                if usesSidebar && !isRoot && column == .primary { composeToolbar }
            }
    }

    /// Every route, in the group it belongs to.
    ///
    /// This used to be one `@ViewBuilder` switch over all of them. On a real
    /// iPad the compiler's frame for that single function was 16.7 KB, and
    /// building the sidebar's tab roots at launch overflowed the main thread's
    /// stack before the first frame was drawn. Each group now has its own
    /// function, so only the branches of the screen being built are alive on
    /// the stack; the tab contents are also built lazily (see
    /// `LazyShellContent`).
    @ViewBuilder
    private func destinationContent(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .bookmarks, .favourites, .drafts, .scheduledPosts, .heldPosts, .archived,
            .statistics:
            ownProfileDestination(route, session: session)
        case .thread, .profile, .hashtag, .notifications,
            .explore, .search, .lists, .filters, .timeline, .threadReader, .gettingStarted:
            timelineDestination(route, session: session)
        case .safety, .conversations, .conversation, .video,
            .notificationRequests, .notificationPolicy, .followRequests, .handle, .settings,
            .settingsGroup:
            conversationDestination(route, session: session)
        case .interests, .memories, .starterPacks, .starterPack, .place,
            .collections, .followers, .following, .tagged, .annualReport:
            nextcloudSocialDestination(route, session: session)
        case .migration, .authorizedApps, .featuredTags,
            .editProfile, .channels, .serverInfo, .deleteAccount:
            nextcloudAccountDestination(route, session: session)
        case .moderation, .moderationReports, .moderationReport, .moderationAccounts,
            .moderationTrends, .quotes:
            moderationDestination(route, session: session)
        case .blueskyFeeds, .blueskyFeed, .blueskySettings, .blueskyStarterPack, .filterPost,
            .linkTimeline:
            blueskyDestination(route, session: session)
        }
    }

    /// Saved, Drafts and Statistics are tabs of your own profile, as on the
    /// web; the routes that named their old screens open it on that tab.
    private func ownProfileDestination(_ route: Route, session: AccountSession) -> some View {
        ProfileView(
            accountID: session.snapshot.serverAccountID, session: session,
            start: ProfileStart.ownTab(for: route) ?? .posts
        ) { handle($0, session: session) }
        .profileColumn
    }

    @ViewBuilder
    private func timelineDestination(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .thread(let statusID):
            ThreadView(statusID: statusID, session: session) { handle($0, session: session) }
                .readerColumn
        case .profile(let accountID):
            ProfileView(accountID: accountID, session: session) { handle($0, session: session) }
                .profileColumn
        case .hashtag(let name):
            HashtagTimelineView(name: name, session: session) { handle($0, session: session) }
        case .notifications:
            NotificationsView(session: session) { handle($0, session: session) }
                .readerColumn
        case .explore:
            ExploreView(session: session) { handle($0, session: session) }
        case .gettingStarted:
            GettingStartedView(session: session) { handle($0, session: session) }
                .readerColumn
        case .search(let query):
            SearchView(session: session, initialQuery: query) { handle($0, session: session) }
                .readerColumn
        case .lists:
            ListsView(session: session)
                .readerColumn
        case .filters:
            FiltersView(session: session)
                .readerColumn
        case .timeline(let key):
            TimelineView(key: key, session: session) { handle($0, session: session) }
                .modifier(ListTimelineTitle(source: key.source, session: session))
                #if os(macOS)
                    .readerColumn
                #endif
        case .threadReader(let statusID):
            ThreadReaderView(statusID: statusID, session: session) {
                handle($0, session: session)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func conversationDestination(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .settings:
            SettingsView(onAddAccount: { presentSignIn() })
                .readerColumn
        case .settingsGroup(let group):
            SettingsView(group: group, onAddAccount: { presentSignIn() })
                .readerColumn
        case .safety:
            SafetyListsView(session: session)
                .readerColumn
        case .conversations:
            // Where the shell has a sidebar there is room for two columns,
            // and a list whose every tap throws it away is a phone's habit.
            // The same condition the shell uses, so the layout cannot change
            // part-way through a window: a pad, or an unfolded Duo, keeps the
            // conversations beside the thread they opened.
            if usesSidebar {
                #if os(macOS) || os(iOS)
                    ConversationsSplitView(
                        session: session,
                        onAction: { handle($0, session: session) },
                        selected: $selectedConversation,
                        drafts: $conversationDrafts,
                        sendKeys: $conversationSendKeys)
                #else
                    ConversationsView(
                        session: session,
                        onAction: { handle($0, session: session) },
                        onOpen: { open($0) })
                #endif
            } else {
                ConversationsView(
                    session: session,
                    onAction: { handle($0, session: session) },
                    onOpen: { open($0) })
            }
        case .conversation(let conversation):
            pushedConversation(conversation, session: session)
        case .video(let statusID):
            VideoWatchView(statusID: statusID, session: session) { handle($0, session: session) }
        case .notificationRequests:
            NotificationRequestsView(session: session)
        case .notificationPolicy:
            NotificationPolicyView(session: session)
        case .followRequests:
            FollowRequestsView(session: session) { handle($0, session: session) }
        case .handle(let acct):
            ResolvingProfileView(handle: acct, session: session) { handle($0, session: session) }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func nextcloudSocialDestination(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .interests:
            InterestsSettingsScreen(session: session)
        case .memories:
            MemoriesView(session: session) { handle($0, session: session) }
        case .starterPacks:
            StarterPacksView(session: session) { handle($0, session: session) }
        case .starterPack(let slug):
            StarterPackView(slug: slug, session: session) { handle($0, session: session) }
        case .place(let id):
            PlaceView(id: id, session: session) { handle($0, session: session) }
        case .collections(let accountID):
            CollectionsView(session: session, accountID: accountID) { handle($0, session: session) }
        case .followers(let accountID):
            FollowersView(accountID: accountID, kind: .followers, session: session) {
                handle($0, session: session)
            }
        case .following(let accountID):
            FollowersView(accountID: accountID, kind: .following, session: session) {
                handle($0, session: session)
            }
        case .tagged(let accountID):
            TaggedPostsView(accountID: accountID, session: session) { handle($0, session: session) }
        case .annualReport:
            AnnualReportView(session: session) { handle($0, session: session) }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func nextcloudAccountDestination(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .migration:
            MigrationView(session: session)
        case .authorizedApps:
            AuthorizedAppsView(session: session)
        case .featuredTags:
            FeaturedTagsView(session: session)
        case .editProfile:
            EditProfileView(session: session)
        case .channels:
            ChannelsView(session: session)
        case .serverInfo:
            ServerInfoView(session: session)
        case .deleteAccount:
            DeleteAccountView(session: session)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func moderationDestination(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .moderation:
            ModerationView(session: session) { handle($0, session: session) }
        case .moderationReports:
            ModerationReportsView(session: session) { handle($0, session: session) }
        case .moderationReport(let id):
            ModerationReportView(reportID: id, session: session) { handle($0, session: session) }
        case .moderationAccounts:
            ModerationAccountsView(session: session) { handle($0, session: session) }
        case .moderationTrends:
            ModerationTrendsView(session: session) { handle($0, session: session) }
        case .quotes(let statusID):
            QuotesView(statusID: statusID, session: session) { handle($0, session: session) }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func blueskyDestination(_ route: Route, session: AccountSession) -> some View {
        switch route {
        case .blueskyFeeds:
            BlueskyFeedsView(session: session)
        case .blueskyFeed(let uri, let name):
            BlueskyFeedTimelineView(uri: uri, name: name, session: session) {
                handle($0, session: session)
            }
        case .blueskySettings:
            BlueskySettingsView(session: session)
        case .blueskyStarterPack(let address):
            BlueskyStarterPackView(address: address, session: session)
        case .filterPost(let statusID):
            FilterPostView(statusID: statusID, session: session)
        case .linkTimeline(let url, let title):
            LinkTimelineView(url: url, title: title, session: session) {
                handle($0, session: session)
            }
        default:
            EmptyView()
        }
    }

    var sourceTitle: String {
        switch selectedSource {
        case .interests: String(localized: "For you", bundle: .module, comment: "Timeline source")
        case .local: String(localized: "Local", bundle: .module, comment: "Timeline source")
        case .federated: String(localized: "Global", bundle: .module, comment: "Timeline source")
        default: String(localized: "My Feed", bundle: .module, comment: "Mode title")
        }
    }

    func modeTitle(_ mode: FeedMode) -> String {
        switch mode {
        // The wording follows Nextcloud Social's own navigation, so the two
        // read as the same product.
        case .home: String(localized: "My Feed", bundle: .module, comment: "Mode title")
        case .photos: String(localized: "Photos", bundle: .module, comment: "Mode title")
        case .video: String(localized: "Videos", bundle: .module, comment: "Mode title")
        case .shorts: String(localized: "Shorts", bundle: .module, comment: "Mode title")
        case .news: String(localized: "News", bundle: .module, comment: "Mode title")
        case .audio: String(localized: "Audio", bundle: .module, comment: "Mode title")
        }
    }
}

private struct ListTimelineTitle: ViewModifier {
    let source: TimelineSource
    let session: AccountSession
    @Environment(\.sidebarSources) private var sources
    @State private var windowTitle: String?

    func body(content: Content) -> some View {
        if case .list(let id) = source {
            let title = sources.lists.first { $0.id == id }?.title ?? windowTitle
            content
                .navigationTitle(
                    title.map { Text(verbatim: $0) }
                        ?? Text("Your lists", bundle: .module, comment: "Sidebar item")
                )
                .task(id: id) {
                    // A standalone window has no sidebar to supply the title.
                    guard title == nil else { return }
                    let lists = try? await session.client.decode(
                        LossyArray<AccountList>.self, from: Endpoint.lists.all)
                    guard !Task.isCancelled else { return }
                    windowTitle = lists?.elements.first { $0.id == id }?.title
                }
        } else {
            content
        }
    }
}

extension View {
    @ViewBuilder
    fileprivate var profileColumn: some View {
        #if os(iOS)
            self.frame(maxWidth: .infinity)
        #else
            readerColumn
        #endif
    }
}
