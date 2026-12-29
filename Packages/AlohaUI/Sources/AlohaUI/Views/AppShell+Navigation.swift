// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Where a route goes: which tab, sidebar row or stack the shell opens it on,
/// which of its two shells it shows, and the menu bar's way back.
extension ThemedAppShell {
    func open(_ route: Route) {
        // Mid-switch, the route is for the account arriving, not the one
        // still on screen; it is opened once the shell has reset for it.
        guard
            accountSwitch.shouldOpenNow(route, activeAccountID: wantedAccountID)
        else { return }
        if case .timeline(let key) = route {
            selectedMode = key.mode
            selectedTab = .mode(key.mode)
            sidebarItem = .mode(key.mode)
            selectedSource = key.source
            tabPaths[.mode(key.mode)] = []
            sidebarPaths[.mode(key.mode)] = []
            detailPaths[.mode(key.mode)] = nil
        } else if !usesSidebar, route == .notifications {
            // Activities is a toolbar button on a phone's feeds: it opens on
            // the feed's own tab, once, however often it is asked for.
            if tabPaths[selectedTab]?.last != .notifications { push(.notifications) }
        } else if !usesSidebar, route == .search(query: nil) || route == .explore {
            // On a phone Search and Discover share the search tab.
            searchTabScope = route == .explore ? .discover : .search
            selectedTab = .search
            tabPaths[.search] = []
        } else if usesSidebar, rootRoutes.contains(route) {
            // On a split view these are sidebar rows, not pushes.
            sidebarItem = .route(route)
            sidebarPaths[.route(route)] = []
            detailPaths[.route(route)] = nil
        } else {
            push(route)
        }
    }

    private var rootRoutes: [Route] {
        #if os(iOS)
            return [
                .conversations, .explore, .lists,
                .collections(accountID: nil), .notifications, .settings,
                .search(query: nil),
            ]
        #elseif os(visionOS)
            // Only the places that are tabs; the rest of what a sidebar holds
            // is in the account menu and pushed onto the tab in front. A
            // selection with no tab of its own shows an empty window.
            return VisionShell.tabRoutes
        #else
            return SidebarItem.sidebarRoutes
        #endif
    }

    /// The sidebar shell, or the phone's tab bar. By the screen rather than
    /// the device: an unfolded iPhone Duo is a phone with an iPad's room,
    /// and gets the iPad's shell (`ShellLayout`).
    var usesSidebar: Bool {
        #if os(iOS)
            ShellLayout.usesSidebar(
                idiom: UIDevice.current.userInterfaceIdiom,
                horizontal: horizontalSizeClass, vertical: verticalSizeClass)
        #else
            true
        #endif
    }

    /// Whether the iPad shell shows a detail column beside the primary one:
    /// a wide window, and not a window opened for one destination, which is
    /// already that destination's column of its own (`RouteWindow`).
    var showsDetailColumn: Bool {
        #if os(macOS)
            usesSidebar && initialRoute == nil && !isMiniWindow
                && ShellLayout.macDetailFits(
                    contentWidth: macContentWidth, deck: showsDeck && sidebarItem == .mode(.home))
        #elseif os(iOS)
            usesSidebar && isDetailColumnAvailable && initialRoute == nil
        #else
            false
        #endif
    }

    /// Folding or unfolding swaps the shell; the place a person was in
    /// moves across with it, so the screen they were reading stays.
    func handOver(toSidebar: Bool) {
        guard let session = windowSession else { return }
        if !toSidebar {
            // Carrying the open direct-message conversation to the phone's
            // stack, above the list, so a narrow window shows the thread it
            // was showing beside the list. This goes on before the detail
            // routes, which are things opened from the thread: they belong
            // on top of it, not below it.
            if sidebarItem == .route(.conversations), let selectedConversation {
                var path = sidebarPaths[.route(.conversations), default: []]
                if path.last != .conversation(selectedConversation) {
                    path.append(.conversation(selectedConversation))
                }
                sidebarPaths[.route(.conversations)] = path
            }
            // A phone has no detail column: what it had open is pushed on
            // its row's stack first, as a narrow window shows it.
            for (item, detail) in detailPaths {
                sidebarPaths[item, default: []] += detail
            }
            detailPaths = [:]
        }
        if toSidebar {
            let state = ShellLayout.sidebarState(tab: selectedTab, tabPaths: tabPaths)
            sidebarItem = state.item
            sidebarPaths = state.paths
            // A place with no tab of its own is pushed onto the feed tab on
            // a phone. Unfolding returns to that place's row, not to the feed
            // that happened to carry it.
            let phonePath = tabPaths[selectedTab, default: []]
            if case .mode(let feed) = sidebarItem,
                let carried = ShellLayout.carriedSidebarPlace(in: phonePath)
            {
                sidebarItem = .route(carried.root)
                sidebarPaths[.route(carried.root)] = carried.path
                // The place came over on the feed's stack. Take the suffix
                // back, leaving the feed's own routes where they were.
                sidebarPaths[.mode(feed)] = carried.feedPrefix
                tabPaths[selectedTab] = carried.feedPrefix
                if case .conversation(let conversation) = carried.path.first {
                    selectedConversation = conversation
                    sidebarPaths[.route(carried.root)] = Array(carried.path.dropFirst())
                }
            }
        } else {
            let feed =
                session.visibleModes.contains(selectedMode)
                ? selectedMode : session.visibleModes.first ?? .home
            let state = ShellLayout.tabState(
                item: sidebarItem, sidebarPaths: sidebarPaths, feed: feed)
            selectedTab = state.tab
            tabPaths = state.paths
        }
        repairFeedSelection(session.visibleModes)
    }

    /// The shell for this screen. The swap on an iPhone Duo stays a branch
    /// SwiftUI can see, and what must outlive it — the feeds' models, each
    /// stack's routes, the media on show — is held above it, in this view's
    /// state (`feedModels`, `tabPaths`, `sidebarPaths`), rather than in either
    /// shell.
    ///
    /// Each branch is erased, though. In a Release build the optimiser sees
    /// through every `some View` in this module, so without the `AnyView` the
    /// concrete type of `content` holds the whole tab or sidebar shell, and
    /// every frame above it sets aside stack for that type again. On iOS the
    /// main thread has 1 MB: the first TestFlight build (2026121302) ran out
    /// of it while building the iPad shell on an iPhone Duo.
    @ViewBuilder
    func shell(_ session: AccountSession) -> some View {
        #if os(iOS)
            if usesSidebar {
                AnyView(iPadShell(session))
            } else {
                AnyView(tabShell(session))
            }
        #elseif os(visionOS)
            visionShell(session)
        #else
            // A thread or a profile in a window of its own is that screen
            // alone, the way Mail's message window is the message: no sidebar,
            // no feed, no account switcher (`RouteWindow`).
            if initialRoute != nil {
                routeWindowShell(session)
            } else {
                splitShell(session)
            }
        #endif
    }

    /// Onto the stack of whatever is showing: the current tab on a phone,
    /// the current sidebar row everywhere else.
    ///
    /// In a wide iPad window this is also where the detail column is
    /// decided, and the only place: every list hands its rows' actions to
    /// the shell, so a post or a profile opened from any of them lands in
    /// the column without the list knowing there is one. A screen inside
    /// the detail column was built by the shell's `.detail` copy, and what
    /// it opens stays in that column.
    func push(_ route: Route) {
        if usesSidebar {
            if column == .detail, showsDetailColumn {
                detailPaths[sidebarItem, default: []].append(route)
                return
            }
            let next = ShellLayout.push(
                route, primary: sidebarPaths[sidebarItem, default: []],
                detail: detailPaths[sidebarItem, default: []],
                showsDetailColumn: showsDetailColumn)
            sidebarPaths[sidebarItem] = next.primary
            detailPaths[sidebarItem] = next.detail.isEmpty ? nil : next.detail
        } else {
            tabPaths[selectedTab, default: []].append(route)
        }
    }

    /// Closes the detail column of the row on show.
    func closeDetailColumn(_ item: SidebarItem) {
        detailPaths[item] = nil
    }

    /// The menu bar's Back: one step off whichever stack is showing — the
    /// same one `push` adds to. With a detail column open, that is the
    /// column, and stepping back from its root closes it.
    func goBack() {
        if showsDetailColumn, detailPaths[sidebarItem]?.isEmpty == false {
            detailPaths[sidebarItem]?.removeLast()
            if detailPaths[sidebarItem]?.isEmpty == true { detailPaths[sidebarItem] = nil }
        } else if usesSidebar {
            // The stack as shown, which in a narrow window includes what the
            // detail column had open (`sidebarPath`).
            let path = sidebarPath(sidebarItem)
            if !path.wrappedValue.isEmpty { path.wrappedValue.removeLast() }
        } else if tabPaths[selectedTab]?.isEmpty == false {
            tabPaths[selectedTab]?.removeLast()
        }
    }

    private var canGoBack: Bool {
        usesSidebar
            ? !sidebarPath(sidebarItem).wrappedValue.isEmpty
                || (showsDetailColumn && detailPaths[sidebarItem]?.isEmpty == false)
            : tabPaths[selectedTab]?.isEmpty == false
    }

    var shellCommands: ShellCommands? {
        guard let session = windowSession else { return nil }
        var commands = ShellCommands(
            compose: { composing = ComposerPresentation() },
            open: { open($0) },
            back: { goBack() },
            canGoBack: canGoBack,
            jump: { withAnimation(.easeOut(duration: 0.15)) { isJumping = true } },
            places: ShellPlace.sidebarOrder(modes: session.visibleModes, modeTitle: modeTitle))
        #if os(macOS)
            commands.search = { focusSearch() }
            commands.openLink = { isOpeningLink = true }
            commands.showShortcuts = { isShowingShortcuts = true }
            commands.accounts = environment.sessions.map {
                ShellCommands.AccountChoice(
                    id: $0.id, name: $0.snapshot.bestDisplayName,
                    handle: $0.snapshot.qualifiedHandle)
            }
            commands.accountID = session.id
            // A window opened for one post stays that post's account.
            if initialRoute == nil {
                commands.switchAccount = { switchAccount(to: $0) }
            }
            commands.addAccount = { presentSignIn() }
            commands.signOut = { signingOut = session }
        #else
            commands.search = { open(.search(query: nil)) }
        #endif
        return commands
    }

    #if os(macOS)
        /// ⌘F: the toolbar's search field, where the screen in front has
        /// it; a screen that searches itself is opened on Search instead.
        func focusSearch() {
            if initialRoute == nil, !hasOwnSearchField(sidebarItem) {
                isSearchFocused = true
            } else {
                open(.search(query: nil))
            }
        }
    #endif
}

#if os(macOS)
    extension ThemedAppShell {
        /// Everywhere the "Go to…" field can take a person: the sidebar's
        /// places, then the screens kept in the account menu and the tabs
        /// of your own profile.
        func jumpItems(_ session: AccountSession) -> [CommandPalette.Item] {
            var items = ShellPlace.sidebarOrder(modes: session.visibleModes, modeTitle: modeTitle)
                .enumerated().map { index, place in
                    CommandPalette.Item(
                        id: "place-\(index)", title: place.title,
                        symbolName: "arrow.right.circle", route: place.route)
                }
            func add(_ id: String, _ title: String, _ symbol: String, _ route: Route) {
                items.append(
                    CommandPalette.Item(id: id, title: title, symbolName: symbol, route: route))
            }
            add(
                "profile",
                String(localized: "My profile", bundle: .module, comment: "Account menu item"),
                "person.crop.circle", .profile(accountID: session.snapshot.serverAccountID))
            add(
                "lists",
                String(localized: "Your lists", bundle: .module, comment: "Account menu item"),
                AlohaSymbol.list, .lists)
            // Bookmarks, Favorites, Drafts, Scheduled posts and Statistics
            // open tabs of your own profile, as the web's palette does.
            add(
                "bookmarks",
                String(
                    localized: "Bookmarks", bundle: .module, comment: "Profile Saved tab switch"),
                AlohaSymbol.bookmark, .bookmarks)
            add(
                "liked",
                String(
                    localized: "Favorites", bundle: .module, comment: "Profile Saved tab switch"),
                AlohaSymbol.favourite, .favourites)
            add(
                "requests",
                String(localized: "Follow requests", bundle: .module, comment: "Account menu item"),
                "person.badge.clock", .followRequests)
            add(
                "drafts",
                String(
                    localized: "Drafts", bundle: .module, comment: "Profile tab, own profile only"),
                "doc.text", .drafts)
            add(
                "scheduled",
                String(
                    localized: "Scheduled posts", bundle: .module,
                    comment: "Profile drafts tab section"),
                "clock", .scheduledPosts)
            if session.capabilities.isNextcloudSocial {
                add(
                    "statistics",
                    String(
                        localized: "Statistics", bundle: .module,
                        comment: "Profile tab, own profile only"),
                    "chart.bar.xaxis", .statistics)
            }
            add(
                "filters",
                String(localized: "Filtered words", bundle: .module, comment: "Settings item"),
                "line.3.horizontal.decrease", .filters)
            add(
                "blocking",
                String(
                    localized: "Blocked and muted", bundle: .module, comment: "Account menu item"),
                "hand.raised", .safety)
            return items
        }
    }
#endif
