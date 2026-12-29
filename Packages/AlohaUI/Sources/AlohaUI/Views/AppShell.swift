// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// Applies the theme before the shell reads its palette, including presentations.
public struct AppShell: View {
    @Environment(AppEnvironment.self) private var environment
    private let initialRoute: Route?
    private let pinnedAccountID: UUID?
    /// The account this window shows (`WindowAccount`), kept with the
    /// window so that a relaunch puts each window back on its own account.
    @SceneStorage("aloha.shell.account") private var storedAccountID: String?

    /// `initialRoute` opens the shell already showing a destination — a
    /// window of its own for a thread or a profile (see `RouteWindow`) — and
    /// `accountID` is the account that destination belongs to.
    public init(initialRoute: Route? = nil, accountID: UUID? = nil) {
        self.initialRoute = initialRoute
        self.pinnedAccountID = accountID
    }

    public var body: some View {
        let session = environment.session(for: windowAccountID)
        #if DEBUG
            let displayedRoute = MockMode.isEnabled ? nil : initialRoute
        #else
            let displayedRoute = initialRoute
        #endif
        ThemedAppShell(
            initialRoute: displayedRoute, pinnedAccountID: pinnedAccountID,
            storedAccountID: $storedAccountID
        )
        .environment(\.windowAccountID, session?.id)
        .alohaTheme(
            environment.theme, metrics: environment.metrics,
            accent: environment.serverAccent(for: session)
        )
        #if os(macOS)
            .modifier(MacTextSize())
        #endif
    }

    private var windowAccountID: UUID? {
        WindowAccount.resolve(
            pinned: pinnedAccountID, stored: storedAccountID,
            signedIn: environment.sessions.map(\.id), fallback: environment.activeSession?.id)
    }
}

/// The root. A tab bar on iPhone, a split view everywhere else.
struct ThemedAppShell: View {
    @Environment(AppEnvironment.self) var environment
    @Environment(\.alohaPalette) var palette
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.colorSchemeContrast) var colorSchemeContrast

    /// A tab bar selection that can be a mode *or* one of the other tabs.
    typealias TabSelection = ShellTab

    @State var selectedTab: TabSelection = .mode(.home)
    @State var selectedMode: FeedMode = .home
    @State var sidebarItem: SidebarItem = .mode(.home)
    @State var selectedSource: TimelineSource = .home
    /// Search or Discover, on the phone's search tab.
    @State var searchTabScope: SearchTabScope = .search
    /// What each phone tab has pushed, so leaving a tab and coming back
    /// finds the screen you left there. One shared path made a screen pushed
    /// on one tab turn up on the next.
    @State var tabPaths: [TabSelection: [Route]] = [:]
    /// The same, per sidebar row, for the iPad, Mac and Vision shells.
    @State var sidebarPaths: [SidebarItem: [Route]] = [:]
    /// What each sidebar row has open in the iPad's detail column: the
    /// thread or profile at its root, then whatever was pushed inside it.
    /// Empty for a row whose column is closed (`push`).
    @State var detailPaths: [SidebarItem: [Route]] = [:]
    /// The direct-message conversation open beside the list. Owned here, not
    /// by the split view, so changing sidebar rows and returning finds it
    /// still open, and folding the window can carry it onto the phone's stack.
    @State var selectedConversation: Conversation?
    /// Unsent direct-message replies, by account and conversation. The thread
    /// view normally keeps this in its own state, which a sidebar row change
    /// would throw away; the shell outlives the row and keeps the text.
    @State var conversationDrafts: [ConversationDraftKey: String] = [:]
    /// The idempotency key of each unsent reply, kept beside its text so a
    /// retry after switching conversations is recognised by the server.
    @State var conversationSendKeys: [ConversationDraftKey: RetryKey] = [:]
    /// Whether the window is wide enough for a detail column beside the
    /// primary one (`ShellLayout.detailColumnMinimumWidth`).
    @State var isDetailColumnAvailable = false
    /// The feeds' models, kept here rather than in each feed's screen, so a
    /// shell built again — an iPhone Duo folding or unfolding — finds its
    /// feeds loaded and where they were (`FeedModels`).
    @State var feedModels = FeedModels()
    /// Which column this copy of the shell builds screens for. The detail
    /// column's screens are built by a copy marked `.detail`, so the actions
    /// they send push onto the detail column's own stack.
    var column: ShellColumn = .primary
    /// A route opened while the account was being switched, held until the
    /// shell has reset for the account it belongs to.
    @State var accountSwitch = AccountSwitchNavigation()
    /// Where this scene was, rewritten as it changes (`ShellRestoration`).
    @SceneStorage("aloha.shell.restoration") private var storedRestoration: Data?
    /// Nothing is written back until the stored state has been read, or the
    /// first launch's empty shell would overwrite it.
    @State private var hasRestored = false
    /// A sign-in request is an item, not a Bool plus loose fields: every
    /// opening gets a fresh sheet, for exactly the account it was asked for.
    @State var signIn: SignInPresentation?
    @State var composing: ComposerPresentation?
    @State private var isComposingStory = false
    /// Whether the story composer opens on the full-screen camera: the
    /// "Short camera" control rather than "New short".
    @State private var storyStartsWithCamera = false
    @Namespace private var mediaTransition
    /// The compose button's zoom into the composer (`ComposeTransition`).
    @Namespace var composeTransition
    @State private var isCelebrating = false
    @State var mediaPresentation: MediaPresentation?
    /// The post being looked at over the list it is in (`StatusRowAction.peek`).
    @State var peeked: PeekedRoute?
    /// Which of the split view's columns show. The native iPad sidebar keeps
    /// its own state here, including when the window changes size class.
    @State var columnVisibility: NavigationSplitViewVisibility = .all
    /// Whether the reader left the native iPad sidebar folded away.
    @AppStorage("aloha.ipad.sidebarHidden") var isSidebarHidden = false
    /// The column of trends and suggestions beside the feed, and the
    /// multi-column view in its place: the Mac's options (`MacOptions`).
    @AppStorage(MacOptions.contextColumnKey) var showsContextColumn = false
    #if os(macOS)
        @Environment(\.alohaMiniWindow) var isMiniWindow
        @Environment(\.accessibilityReduceMotion) var reduceMotion
        @State var macContentWidth: CGFloat = 0
        @AppStorage(MacOptions.deckKey) var showsDeck = false
    #endif
    /// Whether the Mac's "Go to…" field is up (⌘K).
    @State var isJumping = false
    #if os(macOS)
        /// File ▸ Open Link… (⌘L).
        @State var isOpeningLink = false
        /// Help ▸ Keyboard Shortcuts (⌘/).
        @State var isShowingShortcuts = false
        /// Account ▸ Sign Out, waiting to be confirmed.
        @State var signingOut: AccountSession?
        /// The toolbar's search field (`GlobalSearchField`).
        @State var searchText = ""
        @FocusState var isSearchFocused: Bool
    #endif
    /// The full width of the iPad split view, including its sidebar.
    @State var windowWidth: CGFloat = 0
    @State var reportTarget: ReportTarget?
    /// The window this shell is in, for the share sheet's fallback.
    @State var hostWindow = HostWindow()
    @State var translator = Translator()
    /// Looks fediverse links up on the reader's server before the browser
    /// gets them; its cache lasts as long as the app runs.
    @State var linkResolver = FediverseLinkResolver()
    @State var editing: EditRequest?
    @State var deleting: Status?
    @State var confirming: ModerationRequest?
    @State var sheet: ShellSheet?
    /// The Focus filter last applied, so it is applied once per change.
    @State private var appliedFocus = FocusFilterState.none
    @Environment(\.scenePhase) private var scenePhase
    /// This window's name to the sync engine, which runs while any window
    /// is in the foreground.
    @State private var syncSceneID = UUID()
    @Environment(\.openURL) var openURLAction
    #if os(iOS)
        @Environment(\.horizontalSizeClass) var horizontalSizeClass
        @Environment(\.verticalSizeClass) var verticalSizeClass
    #endif
    /// Unread conversations, as the messages list last counted them. Read
    /// through `@AppStorage` so the Messages badge moves the moment that list
    /// writes a new count, rather than when this view happens to redraw.
    @AppStorage(AppGroup.unreadConversationsKey, store: AppGroup.defaults)
    var unreadConversations = 0

    /// Set on a window opened for one destination. Such a window shows it and
    /// otherwise stays out of the way: the app-wide requests — compose, open a
    /// route, add an account — are for the main window, or every open thread
    /// window would answer them too (`isMainWindow`).
    let initialRoute: Route?
    /// The account a window opened for one destination belongs to.
    let pinnedAccountID: UUID?
    /// The account a main window remembers (`AppShell`).
    @Binding var storedAccountID: String?
    /// This window's account, as `AppShell` resolved it.
    @Environment(\.windowAccountID) var windowAccountID
    /// The last account request this window has answered, so a request is
    /// taken up once (`WindowAccount.adopts`).
    @State private var answeredAccountRequest = 0
    #if os(macOS)
        /// Whether this window is the key window: the one a request from
        /// outside — the Dock, a notification — is for.
        @Environment(\.appearsActive) private var appearsActive
    #endif

    /// The account load and the sync engine are the process's, not a
    /// window's: loading again from a second window would replace the
    /// sessions the first one is showing.
    private static var hasStarted = false

    init(
        initialRoute: Route? = nil, pinnedAccountID: UUID? = nil,
        storedAccountID: Binding<String?> = .constant(nil)
    ) {
        self.initialRoute = initialRoute
        self.pinnedAccountID = pinnedAccountID
        self._storedAccountID = storedAccountID
    }

    /// The session this window shows, which is not the active account's
    /// once two windows show two accounts (`WindowAccount`).
    var windowSession: AccountSession? {
        environment.session(for: windowAccountID)
    }

    /// The account a route opened now is meant for: a request this window is
    /// about to take up counts already, so a notification's post is not
    /// opened under the account it is leaving.
    var wantedAccountID: UUID? {
        if adoptsAccountRequest, let requested = environment.accountRequest.accountID {
            return requested
        }
        // The stored value rather than the environment's, which catches up
        // a view update after a switch this window made itself.
        return WindowAccount.resolve(
            pinned: pinnedAccountID, stored: storedAccountID,
            signedIn: environment.sessions.map(\.id), fallback: environment.activeSession?.id)
    }

    /// Shows `accountID` in this window, and makes it the default for the
    /// windows opened after it.
    func switchAccount(to accountID: UUID) {
        if initialRoute == nil { storedAccountID = accountID.uuidString }
        environment.setActiveAccount(accountID)
    }

    private var adoptsAccountRequest: Bool {
        WindowAccount.adopts(
            environment.accountRequest, answered: answeredAccountRequest,
            isFront: environment.frontWindowID == nil || environment.frontWindowID == syncSceneID,
            isPinned: initialRoute != nil)
    }

    /// Takes up a request to show another account, if it is this window's.
    private func answerAccountRequest() {
        let request = environment.accountRequest
        if adoptsAccountRequest, let id = request.accountID {
            storedAccountID = id.uuidString
        }
        answeredAccountRequest = max(answeredAccountRequest, request.serial)
    }

    /// Settles the account of a main window that has none yet on the one
    /// active now, so a later switch elsewhere leaves it where it is.
    private func pinWindowAccount() {
        guard initialRoute == nil, storedAccountID == nil,
            let id = environment.activeSession?.id
        else { return }
        storedAccountID = id.uuidString
        // Whatever was asked for before this window existed is what it opened on.
        answeredAccountRequest = environment.accountRequest.serial
    }

    /// A main window: the one that takes app-wide requests when it is in
    /// front. Not a window opened for one destination, nor the Mini Timeline,
    /// which is a glance at the feed and would otherwise put a sign-in sheet
    /// or a navigation from ⌘1 in a 380-point floating window.
    var isMainWindow: Bool {
        #if os(macOS)
            initialRoute == nil && !isMiniWindow
        #else
            initialRoute == nil
        #endif
    }

    /// Notes this window as the one in front when it becomes so, and takes
    /// what was asked for while another window was.
    private func noteFront(_ isFront: Bool) {
        guard isMainWindow else { return }
        // Before any window has been in front — the first one appearing at
        // launch — the first to appear is the one in front.
        if isFront {
            environment.shellRequests.noteFront(syncSceneID)
        } else {
            environment.shellRequests.noteAppeared(syncSceneID)
        }
        takeShellRequests()
    }

    /// Answers the app-wide requests waiting for this window, if it is the
    /// main window in front (`ShellRequests`). Not while the accounts load:
    /// the shell has no session to answer with yet, and `start()` asks again.
    private func takeShellRequests() {
        guard isMainWindow, !environment.isLoading else { return }
        for request in environment.shellRequests.take(for: syncSceneID) {
            perform(request)
        }
    }

    /// Does what was asked, in this window.
    private func perform(_ request: ShellRequest) {
        switch request {
        case .compose(let draft):
            guard windowSession != nil else { return }
            composing = ComposerPresentation(draftText: draft)
        case .storyComposer(let camera):
            // Stories are a Nextcloud Social extension; on any other server
            // the control opens the app and nothing more. The camera falls
            // back to the canvas where there is none.
            guard windowSession?.capabilities.stories == true else { return }
            storyStartsWithCamera = camera
            isComposingStory = true
        case .open(let route):
            open(route)
        case .addAccount:
            presentSignIn()
        case .signInAgain(let accountID):
            presentSignIn(renewing: accountID)
        }
    }

    /// A request from inside this window is this window's to answer; from a
    /// window that takes no requests it goes to the main window in front.
    var shellRequestAction: ShellRequestAction {
        let isMainWindow = isMainWindow
        return ShellRequestAction { request in
            if isMainWindow { perform(request) } else { request.post() }
        }
    }

    /// Whether a route left by an intent or a tapped notification is this
    /// window's to take: the main window in front's, or a window opened at
    /// launch before any was in front.
    private var takesPendingRoute: Bool {
        isMainWindow
            && (environment.frontWindowID == nil || environment.frontWindowID == syncSceneID)
    }

    var body: some View {
        windowChrome(content)
            .environment(\.alohaPalette, shellPalette)
            .modifier(StoreProblemLine(problem: environment.storeProblem))
    }

    var shellPalette: AlohaPalette {
        #if os(iOS)
            guard usesSidebar else { return palette }
            return IPadPalette.resolve(
                palette, scheme: colorScheme, increaseContrast: colorSchemeContrast == .increased)
        #else
            palette
        #endif
    }

    /// What this window adds around the shell: the account it keeps, and on
    /// the Mac the menu bar's own sheets. Apart from `content`, whose chain is
    /// already as long as the type checker will take.
    private func windowChrome(_ shell: some View) -> some View {
        shell
            // A request to show another account is the front window's to
            // take up; every other window stays on its own (`WindowAccount`).
            .onChange(of: environment.accountRequest) { _, _ in answerAccountRequest() }
            // An app-wide request: the main window in front answers it.
            .onChange(of: environment.shellRequests.serial) { _, _ in takeShellRequests() }
            .onDisappear {
                if isMainWindow { environment.shellRequests.noteGone(syncSceneID) }
            }
            // The break reminder: counted while this window is in front with
            // an account showing, and put up here when it is the front main
            // window with nothing else open (`BreakReminderHost`).
            .modifier(
                BreakReminderHost(
                    sceneID: syncSceneID, session: windowSession, isMainWindow: initialRoute == nil)
            )
            #if os(macOS)
                .onChange(of: appearsActive, initial: true) { _, isKey in noteFront(isKey) }
                .modifier(
                    MacShellPresentations(
                        isOpeningLink: $isOpeningLink, isShowingShortcuts: $isShowingShortcuts,
                        signingOut: $signingOut, session: windowSession
                    ) { open($0) }
                )
            #else
                .onChange(of: scenePhase, initial: true) { _, phase in
                    noteFront(phase == .active)
                }
            #endif
    }

    private var content: some View {
        root
            .background { HostWindowReader(host: hostWindow).accessibilityHidden(true) }
            .overlay {
                if isCelebrating { ConfettiView(isFalling: isCelebrating) }
            }
            .overlay(alignment: .top) {
                LinkResolvingIndicator(resolver: linkResolver) { openURL($0) }
            }
            #if os(iOS)
                // The watch follows the active account, its token, its colour
                // and its default audience; each can change without the
                // others, so all four are the trigger. A fresh sign-in keeps the account's id,
                // and without the token in here the watch kept the old one.
                .onChange(
                    of: WatchTrigger(
                        account: environment.activeSession?.id,
                        token: environment.activeSession?.tokenFingerprint,
                        accent: environment.serverAccent,
                        audience: environment.activeSession?.settings.defaultVisibility,
                        isKnown: environment.accountsAreKnown),
                    initial: true
                ) {
                    WatchBridge.shared.activate()
                    // "No account" makes the watch forget its own, so it is
                    // said only once the store has been read, never of one
                    // that could not be.
                    guard environment.accountsAreKnown || environment.activeSession != nil
                    else { return }
                    WatchBridge.shared.send(environment.watchPairing())
                }
            #endif
            .onChange(of: windowSession?.lastPosted?.id) { _, id in
                guard id != nil, FirstPost.isStillToCome else { return }
                FirstPost.recordPosted()
                isCelebrating = true
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    isCelebrating = false
                }
            }
            .environment(\.mediaTransition, mediaTransition)
            .environment(\.composeTransition, composeTransition)
            .environment(\.shellUsesTabBar, !usesSidebar)
            #if os(iOS)
                .environment(\.shellSidebarHidden, $isSidebarHidden)
            #endif
            .onChange(of: usesSidebar) { _, toSidebar in handOver(toSidebar: toSidebar) }
            .modifier(
                ShellSheets(
                    signIn: $signIn,
                    composing: $composing,
                    reportTarget: $reportTarget,
                    editing: $editing,
                    mediaPresentation: $mediaPresentation,
                    sheet: $sheet,
                    followLink: { link, session in handle(.followLink(link), session: session) })
            )
            .modifier(ShellAlerts(deleting: $deleting, confirming: $confirming))
            #if os(macOS)
                .overlay {
                    if isJumping, let session = windowSession {
                        CommandPalette(items: jumpItems(session)) {
                            open($0)
                        } onClose: {
                            withAnimation(.easeOut(duration: 0.12)) { isJumping = false }
                        }
                    }
                }
            #endif
            .sheet(item: $peeked) { peeked in
                if let session = windowSession {
                    PeekSheet {
                        destination(peeked.route, session: session)
                    } onClose: {
                        self.peeked = nil
                    }
                }
            }
            // 9: the Translation framework's session is attached to a view, so
            // the host sits where every status can reach it.
            .translationHost(translator)
            .environment(translator)
            .task { await start() }
            .onChange(of: restoration) { _, restoration in
                storedRestoration = restoration?.encoded()
            }
            .onChange(of: windowSession?.id, initial: true) { previous, current in
                // A link, a notification or a Spotlight result for this
                // account, opened as the switch was made, waits for the reset
                // below rather than being cleared by it.
                let destination = accountSwitch.didShow(current)
                // Another account's pushed screens mean nothing on this one:
                // a thread id from one server is a stranger's post, or none,
                // on the next.
                guard previous != nil, previous != current else { return }
                linkResolver.cancel()
                tabPaths = [:]
                sidebarPaths = [:]
                detailPaths = [:]
                // A thread does not belong to another account's server, and
                // its unsent words must not appear in the next account's
                // thread with the same id.
                selectedConversation = nil
                // For you is Nextcloud Social's; another server has no such feed.
                if selectedSource == .interests,
                    windowSession?.capabilities.isNextcloudSocial != true
                {
                    selectedSource = .home
                }
                if let destination { open(destination) }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                // Only the background stops sync, and only once every window
                // is there: a socket closes then, immediately, and
                // BGAppRefreshTask takes over (docs/08 §6). Inactive — Control
                // Center, Face ID, another window focused — is a moment.
                environment.sync.scene(syncSceneID, didEnter: phase)
            }
            .onDisappear { environment.sync.sceneDidDisappear(syncSceneID) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await environment.sendQueue.drainAll() } }
                if phase == .active { refreshWidgetSnapshots() }
                // An intent with `openAppWhenRun` brings a running app to the
                // front rather than launching it, so `start()` never sees
                // what it left behind; this does.
                if phase == .active, isMainWindow, let pending = IntentNavigation.take() {
                    open(pending)
                }
                if phase == .active { applyFocusFilter() }
                if phase == .active { Task { await DraftSync.shared.syncAll(ifOlderThan: 60) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: IntentNavigation.focusChanged)) {
                _ in applyFocusFilter()
            }
            .onReceive(NotificationCenter.default.publisher(for: IntentNavigation.routeRequested)) {
                _ in
                // A tapped notification, or an intent run in this process —
                // for the main window in front, not every window there is.
                guard takesPendingRoute else { return }
                if let pending = IntentNavigation.take() { open(pending) }
            }
            .onOpenURL { url in handle(url) }
            .sheet(isPresented: $isComposingStory) {
                if let session = windowSession {
                    StoryComposerSheet(
                        session: session, startsWithCamera: storyStartsWithCamera,
                        onPosted: {})
                }
            }
            // SharePlay: a session started here or joined from a FaceTime
            // call opens the shared player over the shell.
            .watchTogetherPresentation()
            // Everything inside this window asks this window for the sheet.
            .environment(\.signInAgain, SignInAgainAction { presentSignIn(renewing: $0) })
            .environment(\.shellRequest, shellRequestAction)
            // The menu bar acts on the window in front (see `ShellCommands`).
            .focusedSceneValue(\.shellCommands, shellCommands)
    }

    /// Opens the sign-in sheet for another account. With no account yet the
    /// window already is the sign-in screen, and a second copy of it on top
    /// would only be in the way.
    func presentSignIn() {
        guard windowSession != nil else { return }
        signIn = SignInPresentation()
    }

    /// Opens the sign-in sheet for an account that is already here, on its
    /// own server and straight to the approval step. Before this the only way
    /// back from an expired sign-in was "Add account" and typing the server
    /// again — which did renew the account, but nothing said it would.
    func presentSignIn(renewing accountID: UUID) {
        guard let session = environment.sessions.first(where: { $0.id == accountID }) else {
            return
        }
        let snapshot = session.snapshot
        signIn = SignInPresentation(
            reauthenticating: SignInView.Reauthentication(
                handle: snapshot.qualifiedHandle, host: snapshot.instanceHost,
                apiBase: snapshot.apiBase))
    }

    /// What a person sees: the sign-in screen until there is an account, then
    /// the app.
    ///
    /// Signing in used to be seven steps — intro pages, a server step, a
    /// "found your server" card, a terms sheet, a sign-in sheet, the web
    /// login and a feed choice. Now it is one screen and the server's own web
    /// login: Continue there is also the agreement to the community rules
    /// (docs/11 §1.5), and every feed the server supports starts on, to be
    /// changed in Settings (docs/03 §8).
    @ViewBuilder
    private var root: some View {
        if environment.isLoading {
            // Not a bare spinner: the app is saying what it is while it
            // loads, which is the only thing it can honestly say yet.
            VStack(spacing: AlohaMetrics.space4) {
                AnimatedAlohaLogoMark(size: 96)
                Text("Aloha Social", bundle: .module, comment: "App name")
                    .font(AlohaType.wordmark.weight(.bold))
                    .fontDesign(.rounded)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shellPalette.background)
        } else if let session = windowSession {
            shell(session)
                // Switching accounts has to change view identity: every
                // timeline holds its model in `@State`, and without this the
                // previous account's posts stay on screen and its client keeps
                // serving the actions (docs/03 §6).
                .id(session.id)
                .onAppear { repairFeedSelection(session.visibleModes) }
                .onChange(of: session.visibleModes) { _, modes in
                    repairFeedSelection(modes)
                }
        } else {
            SignInView(isSheet: false)
        }
    }

    /// A removed feed must not remain the selection of a tab that no longer exists.
    func repairFeedSelection(_ modes: [FeedMode]) {
        guard let fallback = modes.first else { return }
        if !modes.contains(selectedMode) { selectedMode = fallback }
        if case .mode(let mode) = selectedTab, !modes.contains(mode) {
            selectedTab = .mode(fallback)
            tabPaths[.mode(mode)] = nil
        }
        if case .mode(let mode) = sidebarItem, !modes.contains(mode) {
            sidebarItem = .mode(fallback)
            sidebarPaths[.mode(mode)] = nil
        }
    }

    private func start() async {
        guard !Self.hasStarted else {
            // Another window of a running app: the environment is loaded,
            // but this scene still has its own place to come back to.
            await environment.loadIfNeeded()
            pinWindowAccount()
            if initialRoute != nil { openInitialRoute() } else { restoreShell() }
            takeShellRequests()
            return
        }
        Self.hasStarted = true
        await environment.loadIfNeeded()
        #if DEBUG
            if MockMode.isEnabled {
                await MockMode.seedIfNeeded(environment)
                resetMockNavigation()
            }
        #endif
        environment.sync.attach(to: environment)
        environment.sync.start()
        environment.sendQueue.attach(to: environment)
        environment.notifier.registerCategories()
        AlohaTips.configure()
        refreshWidgetSnapshots()
        // Permission is asked once an account exists — there is nothing to
        // notify about before that, and a prompt on the welcome screen is the
        // pattern Apple's guidance says not to use.
        var shouldAsk = environment.hasAccounts
        #if DEBUG
            if MockMode.isEnabled { shouldAsk = false }
        #endif
        // Whether they said yes is the notifier's to remember; the shell only
        // has to have asked once.
        if shouldAsk { _ = await environment.notifier.requestAuthorisation() }
        pinWindowAccount()
        restoreShell()
        // An intent that opened the app left its destination behind, and it
        // outranks wherever the scene was.
        if takesPendingRoute, let pending = IntentNavigation.take() { open(pending) }
        openInitialRoute()
        // So did a request made before there was a window to take it: a
        // service, a handed-off draft.
        takeShellRequests()
    }

    /// A window opened for one destination shows it. On the Mac that window
    /// is the destination alone, as its root (`routeWindowShell`), so there
    /// is nothing to push.
    private func openInitialRoute() {
        #if !os(macOS)
            if let initialRoute { open(initialRoute) }
        #endif
    }

    /// Puts back the tab, the sidebar row and what was pushed on each.
    private func restoreShell() {
        defer { hasRestored = true }
        #if DEBUG
            // The screen tours start every test from the top, not from
            // wherever the last one left the simulator.
            if MockMode.isEnabled { return }
        #endif
        guard let session = windowSession,
            let restored = ShellRestoration.decode(storedRestoration, for: session.id)
        else { return }
        tabPaths = restored.tabPaths
        sidebarPaths = restored.restoredSidebarPaths
        detailPaths = restored.restoredDetailPaths
        selectedTab = restored.tab
        sidebarItem = restored.sidebarItem.item
        // Bookmarks, Favorites, Archived posts and Statistics were sidebar
        // places before they became tabs of your own profile; a scene left
        // on one of them comes back on the feed rather than on nothing.
        if case .route(let route) = sidebarItem, ProfileStart.ownTab(for: route) != nil {
            sidebarItem = .mode(selectedMode)
        }
        if usesSidebar {
            if case .mode(let mode) = sidebarItem { selectedMode = mode }
        } else if case .mode(let mode) = selectedTab {
            selectedMode = mode
        }
        repairFeedSelection(session.visibleModes)
    }

    #if DEBUG
        /// A mock-server launch is a reproducible tour start, not a restored
        /// destination from the previous simulator run.
        private func resetMockNavigation() {
            // Open a reproducible playback fixture in a desktop window, even
            // when the previous session restored another sidebar selection.
            let mode: FeedMode =
                CommandLine.arguments.contains("-AlohaMockShorts") ? .shorts : .home
            selectedTab = .mode(mode)
            selectedMode = mode
            sidebarItem = .mode(mode)
            selectedSource = .home
            searchTabScope = .search
            tabPaths = [:]
            sidebarPaths = [:]
            detailPaths = [:]
            selectedConversation = nil
            conversationDrafts = [:]
            conversationSendKeys = [:]
            peeked = nil
            showsContextColumn = false
            isSidebarHidden = false
            columnVisibility = .all
            storedRestoration = nil
        }
    #endif

    /// What the scene would restore to now; nil until the stored state has
    /// been read back, so that read cannot be overwritten before it happens.
    private var restoration: ShellRestoration? {
        guard hasRestored, let id = windowSession?.id else { return nil }
        return ShellRestoration(
            accountID: id, tab: selectedTab, tabPaths: tabPaths,
            sidebarItem: sidebarItem, sidebarPaths: sidebarPaths, detailPaths: detailPaths)
    }

    func unreadNotifications(_ session: AccountSession) -> Int {
        environment.sync.unreadCounts[session.id] ?? 0
    }

    func tabPath(_ tab: TabSelection) -> Binding<[Route]> {
        Binding(get: { tabPaths[tab, default: []] }, set: { tabPaths[tab] = $0 })
    }

    /// A sidebar row's primary stack. Where there is no room for the detail
    /// column — the window narrowed, or the scene came back narrower than it
    /// was left — what the column had open is shown pushed on top of this
    /// stack instead, so narrowing a window never closes what you were
    /// reading. The first change to that stack makes the arrangement real.
    func sidebarPath(_ item: SidebarItem) -> Binding<[Route]> {
        let folds = !showsDetailColumn
        return Binding(
            get: {
                sidebarPaths[item, default: []]
                    + (folds ? detailPaths[item, default: []] : [])
            },
            set: { path in
                sidebarPaths[item] = path
                if folds { detailPaths[item] = nil }
            })
    }

    /// The detail column's stack: everything after its root.
    func detailPath(_ item: SidebarItem) -> Binding<[Route]> {
        Binding(
            get: { Array(detailPaths[item, default: []].dropFirst()) },
            set: { path in
                guard let root = detailPaths[item]?.first else { return }
                detailPaths[item] = [root] + path
            })
    }

    /// Writes the snapshot widgets' data; a no-op within ten minutes of the
    /// last.
    private func refreshWidgetSnapshots() {
        #if DEBUG
            // The tours' mock server has nothing worth a widget.
            if MockMode.isEnabled { return }
        #endif
        guard environment.activeSession != nil else { return }
        Task(priority: .utility) {
            await WidgetSnapshotWriter.refreshAll(environment, budget: .seconds(20))
            // The countdowns read the snapshot just written; ActivityKit
            // only starts one while the app is in front (docs/09 §9).
            await EventLiveActivities.update(environment)
        }
    }

    /// Applies the Focus filter once per change: the account it keeps the app
    /// on, and the feed it opens to. Applied on every activation it would
    /// pull the reader back to that feed each time they came back.
    private func applyFocusFilter() {
        let focus = FocusFilterState.current
        guard focus != appliedFocus else { return }
        appliedFocus = focus
        if let accountID = focus.accountID { environment.setActiveAccount(accountID) }
        // Only a feed this account actually shows: a Focus set up for a mode
        // the server has no surface for would leave a tab that is not there.
        if let mode = focus.mode, windowSession?.visibleModes.contains(mode) == true {
            open(.timeline(TimelineKey(mode: mode, source: .home)))
        }
    }
}

struct EditRequest: Identifiable, Hashable {
    let status: Status
    let source: StatusSource
    var id: String { status.id }
}

/// Blocking and muting are destructive and federate, so both are confirmed.
public struct ModerationRequest: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable, Hashable { case block, mute }

    public let account: Account
    public let kind: Kind
    public var id: String { account.id + String(describing: kind) }

    var title: String {
        switch kind {
        case .block:
            String(
                localized: "Block \(account.bestDisplayName)?", bundle: .module,
                comment: "Block confirmation")
        case .mute:
            String(
                localized: "Mute \(account.bestDisplayName)?", bundle: .module,
                comment: "Mute confirmation")
        }
    }

    var detail: String {
        switch kind {
        case .block:
            String(
                localized:
                    "They won't be able to follow you or see your posts, and you won't see theirs.",
                bundle: .module, comment: "Block explanation")
        case .mute:
            String(
                localized: "You won't see their posts. They won't be told.",
                bundle: .module, comment: "Mute explanation")
        }
    }
}

struct ReportTarget: Identifiable, Hashable {
    let account: Account
    let status: Status?
    var id: String { account.id + (status?.id ?? "") }
}

struct MediaPresentation: Identifiable, Hashable {
    let statusID: String
    let attachments: [MediaAttachment]
    let index: Int
    var id: String { "\(statusID)-\(index)" }
}

#if os(iOS)
    private struct WatchTrigger: Equatable {
        var account: UUID?
        /// `AccountSession.tokenFingerprint`, never the token.
        var token: String?
        var accent: AlohaThemeModifier.ServerTheme?
        var audience: AlohaModels.Visibility?
        /// The accounts have been read (`AppEnvironment.accountsAreKnown`).
        var isKnown: Bool
    }
#endif
