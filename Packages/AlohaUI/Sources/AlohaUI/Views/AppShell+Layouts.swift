// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// The shells themselves: the phone's tab bar, the iPad's tabs and sidebar,
/// and the split view on iPad, Mac and Vision, with the feeds at their roots
/// and the toolbars they wear.
extension ThemedAppShell {
    // MARK: - iPhone

    #if os(iOS)
        func tabShell(_ session: AccountSession) -> some View {
            TabView(selection: $selectedTab) {
                ForEach(session.visibleModes) { mode in
                    Tab(value: TabSelection.mode(mode)) {
                        NavigationStack(path: tabPath(.mode(mode))) {
                            modeRoot(mode, session: session)
                                .navigationDestination(for: Route.self) {
                                    destination($0, session: session)
                                }
                        }
                    } label: {
                        // The filled spelling while selected, the outline
                        // otherwise — Apple's own apps switch weight rather
                        // than colour to say "this is the tab you are on".
                        // Titled: Photos, Videos and Shorts are all ways of
                        // looking at pictures, and their symbols alone left
                        // people guessing which tab was which.
                        Label {
                            Text(modeTitle(mode))
                        } icon: {
                            Image(
                                systemName: selectedTab == .mode(mode)
                                    ? mode.selectedSymbolName : mode.symbolName)
                        }
                    }
                }

                // Search, one tap from anywhere, where the system puts it.
                // It used to be a button on the feeds' toolbar, pushed over
                // whatever feed you were reading. Discover shares the tab —
                // finding people and finding posts are the same errand, and
                // Discover used to be buried in the account menu.
                //
                // The system counts the search tab among the five a phone's
                // bar holds before it turns the rest into "More", so the bar
                // is the feeds and Search. What comes *to* you — Activities
                // and Direct messages — sits at the top right of the feeds
                // (`timelineChrome`), each with its unread count.
                Tab(value: TabSelection.search, role: .search) {
                    NavigationStack(path: tabPath(.search)) {
                        searchTabRoot(session)
                            .navigationDestination(for: Route.self) {
                                destination($0, session: session)
                            }
                    }
                } label: {
                    Label {
                        Text("Search", bundle: .module, comment: "Tab title")
                    } icon: {
                        Image(systemName: AlohaSymbol.search)
                    }
                }
            }
            .onChange(of: selectedTab) { _, tab in
                if case .mode(let mode) = tab { selectedMode = mode }
            }
            // Reading down a feed gives the screen to the posts; scrolling
            // back up, or reaching the top, brings the bar back.
            .tabBarMinimizeBehavior(.onScrollDown)
            // Composing lives in the toolbar, where the platform puts it. The
            // accessory is for what plays across tabs: audio started in the
            // Audio feed keeps its controls on every other tab, and the slot
            // is only there while something is playing.
            .tabViewBottomAccessory(isEnabled: AudioPlayerCoordinator.shared.nowPlaying != nil) {
                AudioMiniPlayer()
            }
        }
    #endif

    #if os(iOS)
        /// The phone's search tab: Search, or Discover beside it, chosen at
        /// the top. Both screens are hosted as they are; the tab only
        /// decides which one is showing (`searchTabScope`).
        private func searchTabRoot(_ session: AccountSession) -> some View {
            Group {
                switch searchTabScope {
                case .search: destination(.search(query: nil), session: session, isRoot: true)
                case .discover: destination(.explore, session: session, isRoot: true)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker(selection: $searchTabScope) {
                        Text("Search", bundle: .module, comment: "Search tab scope").tag(
                            SearchTabScope.search)
                        Text("Discover", bundle: .module, comment: "Search tab scope").tag(
                            SearchTabScope.discover)
                    } label: {
                        Text("Show", bundle: .module, comment: "Search tab scope picker")
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
        }
    #endif

    #if os(iOS)
        /// The iPad's tab bar and sidebar, as one set.
        ///
        /// Activities is a tab of its own with its unread count — it used to
        /// be a collapsed row in "Account", which vanished entirely whenever
        /// the iPad showed the tab bar instead of the sidebar. The library and
        /// account places are no longer sidebar-only: they sit in the
        /// sidebar's "More" section, closed until opened, and stay out of the
        /// tab bar.
        ///
        /// In a wide window a thread or a profile opens in a detail column
        /// beside the list it came from, rather than pushed over it, with a
        /// stack of its own so what is opened inside it stays there. Not an
        /// inspector with a selection in every list: every list in the app
        /// already hands its rows' actions to the shell, so the column is
        /// decided once, where routes are pushed (`push`), and no list knows
        /// it is there. A narrower window shows the same stack pushed, as
        /// before (`sidebarPath`).
        func iPadShell(_ session: AccountSession) -> some View {
            // The iPad is a split shell, as the Mac is: the sidebar the app
            // draws itself, with a wordmark, a search field, grouped rows and
            // the account card at its foot, beside the screen a row opens.
            //
            // It used to be `TabView(.sidebarAdaptable)`. The system's sidebar
            // is built for a tab bar that grows a column, not for a reading
            // app's navigation: the places past the first group were folded
            // into a "More" section that started closed, the account was a
            // face at the very bottom with no room for a name, and what the
            // Mac's sidebar says at a glance — what is unread, who wrote last
            // — it left out. One `SidebarView` now draws both, so the iPad and
            // the Mac are the same column with the same rows.
            //
            // The detail column is unchanged: a thread or a profile opened in
            // a wide window takes a column beside the list it came from,
            // decided in `push`, closed from the column's own bar.
            splitShell(session)
        }

        /// The detail column: the post or profile opened from the primary
        /// column, on a stack of its own. Its screens are built by a copy of
        /// the shell marked `.detail`, so what they open is pushed here too.
        ///
        /// The list and the post each keep their own navigation bar; the
        /// columns sit beside one another instead of inside a system split
        /// view, so the bars never merge. A Close button at the leading edge
        /// puts the column away.
        private func detailColumn(
            _ item: SidebarItem, root: Route, session: AccountSession
        ) -> some View {
            var detail = self
            detail.column = .detail
            return NavigationStack(path: detailPath(item)) {
                detail.destination(root, session: session)
                    // A different post is a different screen: every screen
                    // keeps its model in `@State`, which a new route in the
                    // same place would otherwise inherit.
                    .id(root)
                    .navigationDestination(for: Route.self) {
                        detail.destination($0, session: session)
                            .toolbar { detailCloseToolbar(item) }
                    }
                    .toolbar { detailCloseToolbar(item) }
            }
            .alohaWindowGround(shellPalette)
        }

        /// The leading control that puts the detail column away. It travels
        /// with every screen on the detail stack so a profile opened from a
        /// thread still offers a way back to the list.
        @ToolbarContentBuilder
        private func detailCloseToolbar(_ item: SidebarItem) -> some ToolbarContent {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    closeDetailColumn(item)
                } label: {
                    Label {
                        Text("Close", bundle: .module, comment: "Detail column action")
                    } icon: {
                        Image(systemName: "xmark")
                    }
                }
            }
        }

        /// A column's title, with Close where the column can be closed.
        private func ipadPaneHeader(
            _ title: String, close: (() -> Void)? = nil
        ) -> some View {
            ZStack {
                Text(verbatim: title)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if let close {
                    HStack {
                        Button(action: close) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 30, height: 30)
                                .alohaGlassEffect(
                                    .regular.interactive(), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            Text("Close", bundle: .module, comment: "Detail column action"))
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(.bar, ignoresSafeAreaEdges: .top)
            .overlay(alignment: .bottom) { Divider() }
        }

        /// The feed's side rail: what is going on around the timeline.
        private func ipadContextColumn(_ session: AccountSession) -> some View {
            VStack(spacing: 0) {
                ipadPaneHeader(
                    String(
                        localized: "Highlights", bundle: .module,
                        comment: "iPad context column title"))
                ContextColumn(session: session) { open($0) }
            }
            .alohaWindowGround(shellPalette)
        }

    #endif

    #if os(iOS) || os(visionOS)
        /// A tab's screen, built the first time the tab is selected.
        ///
        /// `TabView` evaluates the content of every tab while it is being
        /// created. Each of these contents builds a `NavigationStack` around
        /// the whole destination switch, and on a real iPad constructing all
        /// of them at once overran the main thread's stack before the first
        /// frame was drawn. The screen is kept once built, so leaving a tab
        /// and coming back still finds it where it was. The visionOS shell's
        /// tabs are built the same way, for the same reason.
        struct LazyShellContent<Content: View>: View {
            let isSelected: Bool
            @ViewBuilder let content: () -> Content
            @State private var hasLoaded = false

            var body: some View {
                Group {
                    if hasLoaded {
                        content()
                    } else {
                        Color.clear
                    }
                }
                .onChange(of: isSelected, initial: true) { _, selected in
                    if selected { hasLoaded = true }
                }
            }
        }
    #endif

    // MARK: - iPad, Mac, Vision

    func splitShell(_ session: AccountSession) -> some View {
        #if os(iOS)
            ipadSplitShell(session)
        #else
            desktopSplitShell(session)
        #endif
    }

    /// The sidebar column, shared by the iPad and the desktop shells.
    @ViewBuilder
    private func splitSidebar(_ session: AccountSession) -> some View {
        SidebarView(
            session: session,
            selection: $sidebarItem,
            selectedSource: $selectedSource,
            onAddAccount: { presentSignIn() },
            onSwitchAccount: { switchAccount(to: $0) }
        )
        #if os(iOS)
            .navigationSplitViewColumnWidth(
                min: 240, ideal: 281, max: ShellLayout.ipadSidebarMaximumWidth)
        #else
            .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 320)
        #endif
    }

    /// The column a sidebar row opens: its own stack, so every row keeps what
    /// was pushed on it.
    @ViewBuilder
    private func primaryStack(_ session: AccountSession) -> some View {
        NavigationStack(path: sidebarPath(sidebarItem)) {
            Group {
                switch sidebarItem {
                case .mode(let mode):
                    modeRoot(mode, session: session)
                case .route(let route):
                    destination(route, session: session, isRoot: true)
                }
            }
            // On the root; a pushed screen carries its own (`destination`).
            // Declared once each, rather than on the stack *and* on every
            // screen, which drew two "New post" buttons side by side.
            .toolbar { composeToolbar }
            .navigationDestination(for: Route.self) { destination($0, session: session) }
        }
        #if os(macOS)
            // On the stack rather than its root, so the field stays in
            // the toolbar while a post or a profile is pushed.
            .modifier(
                GlobalSearchField(
                    isShown: !hasOwnSearchField(sidebarItem), text: $searchText,
                    isFocused: $isSearchFocused
                ) { query in
                    sidebarItem = .route(.search(query: query.isEmpty ? nil : query))
                }
            )
        #endif
        // A stack per sidebar row, as on iPad: each row keeps what was
        // pushed on it. A fresh stack for each row rather than one stack
        // whose path is swapped, which would animate as a pop and a push.
        .id(sidebarItem)
        #if os(macOS)
            // A place arrives rather than replacing the last one in a
            // single frame.
            .transition(.opacity.combined(with: .offset(y: 8)))
        #endif
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        // The window's own ground, not the system's. A reading column is
        // centred in this space, and without this the space around it was
        // window background — a cool white the app never uses — so the
        // column read as a sheet of paper dropped on the wrong desk.
        .alohaWindowGround(shellPalette)
    }

    #if os(iOS)
        /// The iPad: the sidebar and the list take the window between them,
        /// and the third column joins only when a post, a profile or the
        /// optional highlights rail is there to show.
        ///
        /// The native sidebar provides iPad's glass material and adaptive
        /// search. The primary stack and optional reading rail remain in its
        /// detail column so the existing routing stays independent.
        @ViewBuilder
        private func ipadSplitShell(_ session: AccountSession) -> some View {
            let detailRoot = showsDetailColumn ? detailPaths[sidebarItem]?.first : nil
            if let detailRoot {
                synchronizedSplit(
                    NavigationSplitView(columnVisibility: $columnVisibility) {
                        splitSidebar(session)
                    } content: {
                        primaryStack(session)
                    } detail: {
                        detailColumn(sidebarItem, root: detailRoot, session: session)
                            .navigationSplitViewColumnWidth(min: 320, ideal: 420, max: 560)
                    },
                    hasThirdColumn: true)
            } else if ipadShowsRail {
                synchronizedSplit(
                    NavigationSplitView(columnVisibility: $columnVisibility) {
                        splitSidebar(session)
                    } content: {
                        primaryStack(session)
                    } detail: {
                        ipadContextColumn(session)
                            .navigationSplitViewColumnWidth(
                                min: ShellLayout.minimumContextColumnWidth, ideal: 300, max: 360)
                    },
                    hasThirdColumn: true)
            } else {
                synchronizedSplit(
                    splitView {
                        splitSidebar(session)
                    } detail: {
                        primaryStack(session)
                    },
                    hasThirdColumn: false)
            }
        }

        private func synchronizedSplit<Split: View>(
            _ split: Split, hasThirdColumn: Bool
        ) -> some View {
            split
                .navigationSplitViewStyle(.balanced)
                .onAppear {
                    columnVisibility = sidebarVisibility(
                        hidden: isSidebarHidden, hasThirdColumn: hasThirdColumn)
                }
                .onChange(of: isSidebarHidden) { _, hidden in
                    let visibility = sidebarVisibility(
                        hidden: hidden, hasThirdColumn: hasThirdColumn)
                    if columnVisibility != visibility { columnVisibility = visibility }
                    updateDetailColumnAvailability(forWindowWidth: windowWidth)
                }
                .onChange(of: columnVisibility) { _, visibility in
                    let hidden =
                        hasThirdColumn
                        ? visibility == .doubleColumn || visibility == .detailOnly
                        : visibility == .detailOnly
                    if isSidebarHidden != hidden { isSidebarHidden = hidden }
                    updateDetailColumnAvailability(forWindowWidth: windowWidth)
                }
                .onChange(of: sidebarItem) { _, item in
                    if case .mode(let mode) = item { selectedMode = mode }
                }
                // Measure the split as a whole; the native sidebar's width is
                // already included when deciding whether a third column fits.
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: { width in
                    windowWidth = width
                    updateDetailColumnAvailability(forWindowWidth: width)
                }
        }

        private func sidebarVisibility(
            hidden: Bool, hasThirdColumn: Bool
        ) -> NavigationSplitViewVisibility {
            if hasThirdColumn { return hidden ? .doubleColumn : .all }
            return hidden ? .detailOnly : .all
        }

        /// The list and post share the window with the resizable sidebar when
        /// it is showing. Reserve its maximum width, not just its ideal.
        private func updateDetailColumnAvailability(forWindowWidth width: CGFloat) {
            isDetailColumnAvailable = ShellLayout.showsDetailColumn(
                forWindowWidth: width, sidebarWidth: ipadSidebarWidth)
        }

        private var ipadSidebarWidth: CGFloat {
            isSidebarHidden ? 0 : ShellLayout.ipadSidebarMaximumWidth
        }

        /// The highlights rail stays out of the way until asked for, and
        /// never takes the place of a post the reader has open.
        private var ipadShowsRail: Bool {
            showsContextColumn && sidebarItem == .mode(.home)
                && ShellLayout.showsContextColumn(
                    forWindowWidth: windowWidth, sidebarWidth: ipadSidebarWidth)
                && (detailPaths[sidebarItem]?.isEmpty ?? true)
        }
    #else
        private func desktopSplitShell(_ session: AccountSession) -> some View {
            splitView {
                splitSidebar(session)
            } detail: {
                HStack(spacing: 0) {
                    primaryStack(session)
                    #if os(macOS)
                        if showsContextColumn, sidebarItem == .mode(.home), !showsDeck,
                            windowWidth >= ShellLayout.contextColumnMinimumWidth,
                            detailPaths[sidebarItem]?.isEmpty ?? true
                        {
                            Divider().ignoresSafeArea()
                            ContextColumn(session: session) { open($0) }
                                .frame(width: 270)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                        if showsDetailColumn, let opened = detailPaths[sidebarItem],
                            let top = opened.last
                        {
                            Divider().ignoresSafeArea()
                            macDetailColumn(top, depth: opened.count, session: session)
                                .frame(
                                    width: ShellLayout.detailColumnWidth(
                                        forWindowWidth: windowWidth)
                                )
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    #endif
                }
                #if os(macOS)
                    .animation(
                        AlohaMotion.pageTurn, value: detailPaths[sidebarItem]?.isEmpty ?? true
                    )
                    .animation(AlohaMotion.fadeOut, value: sidebarItem)
                    .animation(AlohaMotion.pageTurn, value: showsContextColumn)
                #endif
            }
            #if os(macOS)
                // The whole window's width, sidebar included: whether there is
                // room for a post beside the list it was opened from.
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: { width in
                    windowWidth = width
                    isDetailColumnAvailable = width >= ShellLayout.macDetailColumnMinimumWidth
                }
            #endif
            .navigationSplitViewStyle(.balanced)
            .onChange(of: sidebarItem) { _, item in
                if case .mode(let mode) = item { selectedMode = mode }
            }
        }
    #endif

    #if os(macOS)
        /// The post or profile opened from the list, beside it, in a window
        /// wide enough for both — the iPad's detail column on the Mac.
        ///
        /// Not a navigation stack of its own: a Mac window has one toolbar,
        /// and a second stack would put its title and buttons into it beside
        /// the list's. The column carries its own small bar instead — back
        /// through what was opened inside it, and close.
        private func macDetailColumn(
            _ route: Route, depth: Int, session: AccountSession
        ) -> some View {
            var detail = self
            detail.column = .detail
            return VStack(spacing: 0) {
                HStack(spacing: AlohaMetrics.space2) {
                    if depth > 1 {
                        Button {
                            goBack()
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help(Text("Back", bundle: .module, comment: "Menu item"))
                    }
                    Spacer()
                    Button {
                        closeDetailColumn(sidebarItem)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .help(Text("Close", bundle: .module, comment: "Detail column action"))
                    .keyboardShortcut(.cancelAction)
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, AlohaMetrics.space3)
                .padding(.vertical, AlohaMetrics.space2)

                Divider()

                detail.destination(route, session: session)
                    // A different post is a different screen, as on iPad.
                    .id(route)
                    // Opening a post beside the list leaves the keyboard on
                    // the list, as Mail's reading pane does.
                    .environment(\.statusListTakesFocus, false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(shellPalette.background)
        }
    #endif

    #if os(macOS)
        /// A window opened for one destination: that screen as the root of
        /// a stack of its own, and what is opened from it pushed on top.
        func routeWindowShell(_ session: AccountSession) -> some View {
            NavigationStack(path: sidebarPath(sidebarItem)) {
                Group {
                    if let initialRoute {
                        destination(initialRoute, session: session, isRoot: true)
                    }
                }
                .navigationDestination(for: Route.self) { destination($0, session: session) }
            }
            .alohaWindowGround(shellPalette)
            // Titled by whose post it is, like a message window is titled by
            // its subject, rather than every window reading "Post".
            .environment(\.titlesWindowByAuthor, true)
            .frame(minWidth: 420, minHeight: 360)
        }
    #endif

    /// The split view, with its columns under the shell's control on the
    /// Mac so the mini timeline can open without its sidebar.
    private func splitView(
        visibility: Binding<NavigationSplitViewVisibility>? = nil,
        @ViewBuilder sidebar: () -> some View, @ViewBuilder detail: () -> some View
    ) -> some View {
        let visibility = visibility ?? $columnVisibility
        return Group {
            #if os(macOS)
                NavigationSplitView(
                    columnVisibility: visibility, sidebar: sidebar, detail: detail
                )
                .onAppear {
                    if isMiniWindow { columnVisibility = .detailOnly }
                }
            #else
                NavigationSplitView(
                    columnVisibility: visibility, sidebar: sidebar, detail: detail)
            #endif
        }
    }

    /// The screens that search themselves — conversations, people, search —
    /// and so show their own field where the app-wide one would be.
    func hasOwnSearchField(_ item: SidebarItem) -> Bool {
        switch item {
        case .route(.conversations), .route(.explore), .route(.search): true
        default: false
        }
    }

    @ToolbarContentBuilder
    var composeToolbar: some ToolbarContent {
        #if os(iOS)
            ToolbarItem(id: "compose-post", placement: composeToolbarPlacement) {
                composeButton
            }
            .matchedTransitionSource(id: ComposeTransition.sourceID, in: composeTransition)
            if usesSidebar, sidebarItem == .mode(.home), column == .primary,
                windowWidth >= 900, detailPaths[sidebarItem]?.isEmpty ?? true
            {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsContextColumn.toggle()
                    } label: {
                        Label {
                            if showsContextColumn {
                                Text("Hide Highlights", bundle: .module, comment: "Toolbar action")
                            } else {
                                Text("Show Highlights", bundle: .module, comment: "Toolbar action")
                            }
                        } icon: {
                            Image(systemName: "sidebar.trailing")
                        }
                        .labelStyle(.titleAndIcon)
                    }
                    .accessibilityLabel(
                        Text(
                            showsContextColumn ? "Hide Highlights" : "Show Highlights",
                            bundle: .module, comment: "Toolbar action")
                    )
                    .help(
                        Text(
                            "Show or hide trends, suggestions and your lists",
                            bundle: .module, comment: "Toolbar action help"))
                }
            }
        #else
            // No identifier off iOS. The root screen and a pushed one each
            // declare this button, and for the length of a push both are in
            // the window's toolbar at once: an `NSToolbar` refuses two items
            // with one identifier, by exception, so opening a profile or a
            // thread from a timeline took the Mac app down.
            ToolbarItem(placement: composeToolbarPlacement) {
                composeButton
            }
            #if os(macOS)
                if sidebarItem == .mode(.home), !showsDeck, column == .primary {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            showsContextColumn.toggle()
                        } label: {
                            Label {
                                if showsContextColumn {
                                    Text("Hide Trends", bundle: .module, comment: "Toolbar action")
                                } else {
                                    Text("Show Trends", bundle: .module, comment: "Toolbar action")
                                }
                            } icon: {
                                Image(systemName: "sidebar.trailing")
                            }
                        }
                        .help(
                            Text(
                                "Show or hide trends, suggestions and your lists",
                                bundle: .module, comment: "Toolbar action help"))
                    }
                }
            #endif
        #endif
    }

    private var composeButton: some View {
        Button {
            composing = ComposerPresentation(fromComposeButton: true)
        } label: {
            Label {
                Text("New post", bundle: .module, comment: "Toolbar action")
            } icon: {
                #if os(macOS)
                    // The pencil, not a plus: a Mac toolbar holds a screen's
                    // own "new" beside this one — a new album, a new message —
                    // and two plus signs side by side said nothing about
                    // which was which.
                    Image(systemName: "square.and.pencil")
                #else
                    Image(systemName: AlohaSymbol.compose)
                #endif
            }
        }
        #if !os(macOS)
            .keyboardShortcut("n", modifiers: .command)
        #endif
        // On the Mac ⌘N is File ▸ New Post's, which composes for the window
        // in front; the button claiming it too made the two fight over it.
        .help(Text("New post", bundle: .module, comment: "Toolbar action"))
    }

    private var composeToolbarPlacement: ToolbarItemPlacement {
        #if os(iOS)
            .topBarTrailing
        #else
            .primaryAction
        #endif
    }

    @ViewBuilder
    func modeRoot(_ mode: FeedMode, session: AccountSession) -> some View {
        switch mode {
        case .shorts:
            // Full screen, and there is no source to choose in it.
            ShortsView(session: session, models: feedModels) { handle($0, session: session) }
                .navigationTitle(modeTitle(mode))
                #if os(iOS)
                    .toolbar(.hidden, for: .navigationBar)
                #endif

        case .photos:
            timelineChrome(
                PhotosModeView(session: session, source: selectedSource, models: feedModels) {
                    handle($0, session: session)
                }
                .navigationTitle(modeTitle(mode)),
                session: session)

        case .video:
            timelineChrome(
                VideoModeView(session: session, source: selectedSource, models: feedModels) {
                    handle($0, session: session)
                }
                .navigationTitle(modeTitle(mode)),
                session: session)

        case .audio:
            timelineChrome(
                AudioModeView(session: session, source: selectedSource, models: feedModels) {
                    handle($0, session: session)
                }
                .navigationTitle(modeTitle(mode))
                // On a regular-width shell a timeline is a reading column:
                // full window width runs a post's text to 1,200pt, which is
                // unreadable. Mail and Reader constrain theirs; so does this.
                .readerColumn,
                session: session)

        case .news:
            timelineChrome(
                NewsModeView(session: session, source: selectedSource, models: feedModels) {
                    handle($0, session: session)
                }
                .navigationTitle(modeTitle(mode))
                .readerColumn,
                session: session)

        case .home where selectedSource == .interests:
            // For you keeps its own list: each post says why it is there, and
            // "Show fewer like this" teaches the ranking.
            timelineChrome(
                InterestsView(session: session) { handle($0, session: session) }
                    .navigationTitle(sourceTitle)
                    #if !os(iOS)
                        .readerColumn
                    #endif
                , session: session)

        #if os(macOS)
            case .home where showsDeck:
                DeckView(session: session) { handle($0, session: session) }
                    .navigationTitle(modeTitle(mode))
                    .alohaWindowGround(shellPalette)
        #endif

        case .home:
            timelineChrome(
                TimelineView(
                    key: TimelineKey(mode: mode, source: selectedSource),
                    session: session, models: feedModels
                ) { handle($0, session: session) }
                // The home mode is whichever of the three you are reading, so
                // the title says which rather than always "My Feed".
                #if os(macOS)
                    // The Mac's toolbar control says which source; the title
                    // says which screen, as on every other one.
                    .navigationTitle(modeTitle(mode))
                #else
                    .navigationTitle(sourceTitle)
                #endif
                #if !os(iOS)
                    .readerColumn
                #endif
                .onAppear { environment.sync.noteTimelineVisible(for: session.id) },
                session: session)
        }
    }

    /// What every timeline screen wears: the account menu on a phone, and the
    /// source menu in its title.
    ///
    /// One modifier rather than a toolbar builder plus an inset at five call
    /// sites — and a `ToolbarContentBuilder` whose only item is iOS-only does
    /// not compile on a Mac.
    @ViewBuilder
    private func timelineChrome<Content: View>(
        _ content: Content, session: AccountSession
    ) -> some View {
        content
            // Identity, not just a new key. Every mode holds its model in
            // `@State`, which SwiftUI initialises once per view *identity* —
            // so switching source rebuilt the view with a new key and kept the
            // old model, and the timeline never changed. This is why the
            // source picker has never worked, in either of its forms.
            .id(selectedSource)
            .modifier(
                TimelineSourceMenu(
                    source: $selectedSource,
                    offersForYou: session.capabilities.isNextcloudSocial)
            )
            #if os(iOS)
                // The source menu is the title's, and only an inline title
                // carries one: as a large title — or inline-large — it drew no
                // chevron and tapping it opened nothing, so on a phone the
                // source could not be changed at all. iPad is inline already.
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    // Only on the phone: the split shell carries the account
                    // drawer at the sidebar's foot. Search is a tab of its own
                    // on both.
                    if !usesSidebar {
                        ToolbarItem(placement: .topBarLeading) {
                            AccountMenuButton(
                                session: session,
                                onOpen: { open($0) },
                                onAddAccount: { presentSignIn() })
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                open(.notifications)
                            } label: {
                                Image(systemName: AlohaSymbol.notifications)
                            }
                            // The count the app icon already wears, where it
                            // can be acted on. Zero draws no badge.
                            .badge(unreadNotifications(session))
                            .accessibilityLabel(activitiesLabel(session))
                            .help(Text("Activities", bundle: .module, comment: "Toolbar button"))
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            NavigationLink(value: Route.conversations) {
                                Image(systemName: AlohaSymbol.directMessage)
                            }
                            .badge(unreadConversations)
                            .accessibilityLabel(directMessagesLabel)
                            .help(
                                Text("Direct messages", bundle: .module, comment: "Toolbar button"))
                        }
                        // Reading what came in and writing are different kinds
                        // of action; the gap keeps them in separate glass
                        // groups rather than one capsule that reads as one
                        // control.
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                composing = ComposerPresentation(fromComposeButton: true)
                            } label: {
                                Image(systemName: AlohaSymbol.compose)
                            }
                            .keyboardShortcut("n", modifiers: .command)
                            .accessibilityLabel(
                                Text("New post", bundle: .module, comment: "Toolbar action")
                            )
                            .help(Text("New post", bundle: .module, comment: "Toolbar action"))
                        }
                        .matchedTransitionSource(
                            id: ComposeTransition.sourceID, in: composeTransition)
                    }
                }
            #endif
    }

    private func activitiesLabel(_ session: AccountSession) -> Text {
        let unread = unreadNotifications(session)
        return unread > 0
            ? Text(
                "Activities, \(unread) unread", bundle: .module,
                comment: "Toolbar button with badge")
            : Text("Activities", bundle: .module, comment: "Toolbar button")
    }

    private var directMessagesLabel: Text {
        unreadConversations > 0
            ? Text(
                "Direct messages, \(unreadConversations) unread",
                bundle: .module, comment: "Toolbar button with badge")
            : Text("Direct messages", bundle: .module, comment: "Toolbar button")
    }
}

/// Which of its two screens the phone's search tab is showing.
enum SearchTabScope: Hashable {
    case search
    case discover
}

#if os(macOS)
    /// The Mac's search field in the toolbar, on every screen that does not
    /// search itself (docs/09 §2): type, press Return, and Search opens with
    /// the results. ⌘F puts the cursor in it (`focusSearch`).
    ///
    /// It was a button that jumped to the Search screen, because an earlier
    /// field pushed the notification filter in the toolbar's centre aside;
    /// the screens with a filter of their own search themselves and so show
    /// no field here.
    private struct GlobalSearchField: ViewModifier {
        let isShown: Bool
        @Binding var text: String
        var isFocused: FocusState<Bool>.Binding
        let onSubmit: (String) -> Void

        func body(content: Content) -> some View {
            if isShown {
                content
                    .searchable(
                        text: $text, placement: .toolbar,
                        prompt: Text("Search", bundle: .module, comment: "Toolbar search field")
                    )
                    .searchFocused(isFocused)
                    .onSubmit(of: .search) {
                        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        // The query moves to the Search screen's own field;
                        // this one is left empty for the next search.
                        text = ""
                        onSubmit(query)
                    }
            } else {
                content
            }
        }
    }
#endif
