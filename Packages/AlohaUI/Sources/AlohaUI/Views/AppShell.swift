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
        ThemedAppShell(
            initialRoute: initialRoute, pinnedAccountID: pinnedAccountID,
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
    /// A sign-in request is an item, not a Bool plus loose fields: the sheet
    /// opens with exactly the address and server it was given, once.
    @State var signIn: SignInPresentation?
    /// The introduction's request waits here while the terms are shown.
    @State private var pendingSignIn: SignInPresentation?
    /// The terms sheet, shown after the introduction rather than before it.
    /// The first thing a person should see is what the app is; the rules
    /// belong after that, once they care (docs/09 §4).
    @State private var isShowingTerms = false
    /// Which feeds the person wants, chosen once after the first sign-in.
    /// Nil once the choice has been made.
    @State private var chosenModes: Set<FeedMode>?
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
    #if os(macOS)
        @Environment(\.alohaMiniWindow) var isMiniWindow
        /// Which of the split view's columns show. The mini timeline starts
        /// with the sidebar put away; every other window leaves it to the
        /// system and the person.
        @State var columnVisibility: NavigationSplitViewVisibility = .automatic
        /// The column of trends and suggestions beside the feed, and the
        /// multi-column view in its place: the Mac's options (`MacOptions`).
        @AppStorage(MacOptions.contextColumnKey) var showsContextColumn = false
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
    /// The window's width on the Mac, for the detail column beside a list.
    @State var windowWidth: CGFloat = 0
    @State var reportTarget: ReportTarget?
    @State private var hasAcceptedTerms = TermsGate.hasAccepted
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
    #if os(iOS)
        /// Which places a person pinned to the iPad's tab bar, and in what order.
        @AppStorage("aloha.iPad.tabCustomization")
        var tabCustomization = TabViewCustomization()
    #endif

    /// Set on a window opened for one destination. Such a window shows it and
    /// otherwise stays out of the way: the app-wide requests — compose, open a
    /// route, add an account — are for the main window, or every open thread
    /// window would answer them too.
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

    /// Notes this window as the one in front when it becomes so.
    private func noteFront(_ isFront: Bool) {
        // Before any window has been in front — the first one appearing at
        // launch — the first to appear is the one in front.
        guard isFront || environment.frontWindowID == nil, initialRoute == nil else { return }
        environment.frontWindowID = syncSceneID
    }

    var body: some View { windowChrome(content) }

    /// What this window adds around the shell: the account it keeps, and on
    /// the Mac the menu bar's own sheets. Apart from `content`, whose chain is
    /// already as long as the type checker will take.
    private func windowChrome(_ shell: some View) -> some View {
        shell
            // A request to show another account is the front window's to
            // take up; every other window stays on its own (`WindowAccount`).
            .onChange(of: environment.accountRequest) { _, _ in answerAccountRequest() }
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
            .overlay {
                if isCelebrating { ConfettiView(isFalling: isCelebrating) }
            }
            .overlay(alignment: .top) {
                LinkResolvingIndicator(resolver: linkResolver) { openURL($0) }
            }
            #if os(iOS)
                // The watch follows the active account, its token and its
                // colour; each can change without the others, so all three
                // are the trigger. A fresh sign-in keeps the account's id,
                // and without the token in here the watch kept the old one.
                .onChange(
                    of: WatchTrigger(
                        account: environment.activeSession?.id,
                        token: environment.activeSession?.tokenFingerprint,
                        accent: environment.serverAccent),
                    initial: true
                ) {
                    WatchBridge.shared.activate()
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
                if phase == .active, let pending = IntentNavigation.take() { open(pending) }
                if phase == .active { applyFocusFilter() }
                if phase == .active { Task { await DraftSync.shared.syncAll(ifOlderThan: 60) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: IntentNavigation.focusChanged)) {
                _ in applyFocusFilter()
            }
            .onReceive(NotificationCenter.default.publisher(for: IntentNavigation.routeRequested)) {
                _ in
                // A tapped notification, or an intent run in this process.
                if let pending = IntentNavigation.take() { open(pending) }
            }
            .onOpenURL { url in handle(url) }
            .onReceive(NotificationCenter.default.publisher(for: RouteResolver.composeRequested)) {
                note in
                // The compose deep link — from the quick-compose widget, a
                // Shortcut, or a draft handed off from another device —
                // reached here because the composer is a sheet the shell owns,
                // not a navigation destination.
                guard initialRoute == nil, windowSession != nil else { return }
                composing = ComposerPresentation(
                    draftText: note.userInfo?["draft"] as? String ?? "")
            }
            .onReceive(
                NotificationCenter.default.publisher(for: RouteResolver.storyComposerRequested)
            ) { _ in
                // Stories are a Nextcloud Social extension; on any other
                // server the control opens the app and nothing more.
                guard initialRoute == nil,
                    windowSession?.capabilities.stories == true
                else { return }
                storyStartsWithCamera = false
                isComposingStory = true
            }
            .onReceive(
                NotificationCenter.default.publisher(for: RouteResolver.storyCameraRequested)
            ) { _ in
                // The same rule as "New short"; the composer itself falls back
                // to its canvas where there is no camera.
                guard initialRoute == nil,
                    windowSession?.capabilities.stories == true
                else { return }
                storyStartsWithCamera = true
                isComposingStory = true
            }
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
            .onReceive(NotificationCenter.default.publisher(for: .alohaOpenRoute)) { note in
                // Where Handoff arrives.
                guard initialRoute == nil else { return }
                if let route = note.userInfo?["route"] as? Route { open(route) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .alohaAddAccount)) { _ in
                // Where the Settings scene's "Add account" row arrives: the
                // sign-in sheet belongs to this shell, wherever the request
                // came from.
                guard initialRoute == nil else { return }
                presentSignIn()
            }
            .onReceive(NotificationCenter.default.publisher(for: .alohaSignInAgain)) { note in
                // The Settings scene's "Sign in again", which has no shell of
                // its own to present from (`SignInAgainAction`).
                guard initialRoute == nil,
                    let id = note.userInfo?[SignInAgainAction.accountIDKey] as? UUID
                else { return }
                presentSignIn(renewing: id)
            }
            // Everything inside this window asks this window for the sheet.
            .environment(\.signInAgain, SignInAgainAction { presentSignIn(renewing: $0) })
            // The menu bar acts on the window in front (see `ShellCommands`).
            .focusedSceneValue(\.shellCommands, shellCommands)
    }

    /// Opens the sign-in sheet for another account. The introduction's address
    /// and server belong to its own attempt, not to a later one.
    func presentSignIn() {
        pendingSignIn = nil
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
        pendingSignIn = nil
        signIn = SignInPresentation(
            reauthenticating: SignInView.Reauthentication(
                handle: snapshot.qualifiedHandle, host: snapshot.instanceHost,
                apiBase: snapshot.apiBase))
    }

    /// What a person sees, in the order it is fair to ask it of them:
    ///
    /// 1. the introduction — what this app is, and where to sign in;
    /// 2. only then the terms, which nobody can agree to before they know
    ///    what they are agreeing inside;
    /// 3. the feeds they want, once there is a server whose answer to that
    ///    question is knowable;
    /// 4. the app.
    ///
    /// This used to lead with the terms, so the first screen a person ever
    /// saw was a page of dense rules — which is why the introduction behind
    /// it read as if it were not there.
    @ViewBuilder
    private var root: some View {
        if environment.isLoading {
            // Not a bare spinner: the app is saying what it is while it
            // loads, which is the only thing it can honestly say yet.
            VStack(spacing: AlohaMetrics.space4) {
                AnimatedAlohaLogoMark(size: 96)
                Text("Aloha Social", comment: "App name")
                    .font(AlohaType.wordmark.weight(.bold))
                    .fontDesign(.rounded)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.background)
        } else if let session = windowSession {
            shell(session)
                // Switching accounts has to change view identity: every
                // timeline holds its model in `@State`, and without this the
                // previous account's posts stay on screen and its client keeps
                // serving the actions (docs/03 §6).
                .id(session.id)
                // Deciding which feeds a first session gets belongs to the
                // moment the shell appears, not to the evaluation of this
                // body: `chosenModes` is state, and a `@ViewBuilder` will not
                // take a statement that returns `()` anyway.
                .onAppear {
                    repairFeedSelection(session.visibleModes)
                    promptForModesIfNeeded(session)
                }
                .onChange(of: session.visibleModes) { _, modes in
                    repairFeedSelection(modes)
                }
                .sheet(
                    item: Binding(
                        get: { self.chosenModes.map { ModeSelection(modes: $0) } },
                        set: { newValue in
                            if newValue == nil { self.chosenModes = nil }
                        })
                ) { selection in
                    NavigationStack {
                        ModeSelectionView(
                            selected: Binding(
                                get: { selection.modes },
                                set: { newValue in self.chosenModes = newValue }),
                            capabilities: session.capabilities,
                            onContinue: {
                                finishModeSelection(session)
                            }
                        )
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button {
                                    finishModeSelection(session)
                                } label: {
                                    Text("Continue", comment: "Settings action")
                                        .font(.body.weight(.semibold))
                                }
                                .disabled(
                                    self.chosenModes == nil || self.chosenModes?.isEmpty == true)
                            }
                        }
                    }
                }
        } else if !hasAcceptedTerms {
            introduction(offeringTerms: true)
        } else {
            introduction(offeringTerms: false)
        }
    }

    /// Offers the mode choice once, after the first sign-in — the one point at
    /// which the server's answer to "which feeds exist" is knowable. Without
    /// this `ModeSelectionView` was dead code that never appeared.
    private func promptForModesIfNeeded(_ session: AccountSession) {
        guard chosenModes == nil else { return }
        guard UserDefaults.standard.stringArray(forKey: Self.chosenModesKey) == nil else {
            return
        }
        chosenModes = Set(session.visibleModes)
    }

    private func finishModeSelection(_ session: AccountSession) {
        guard let chosenModes, !chosenModes.isEmpty else { return }
        let ordered = FeedMode.offered.filter {
            chosenModes.contains($0) && session.capabilities.supports($0)
        }
        guard !ordered.isEmpty else { return }
        self.chosenModes = nil
        Task {
            await session.updateSettings { $0.enabledModes = ordered }
            Self.recordChosenModes(Set(ordered))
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

    /// The introduction, and — for a first launch only — the terms behind it.
    private func introduction(offeringTerms: Bool) -> some View {
        WelcomeView { request in
            let pending =
                request.map {
                    SignInPresentation(address: $0.address, outcome: $0.outcome)
                } ?? SignInPresentation()
            if offeringTerms {
                pendingSignIn = pending
                isShowingTerms = true
            } else {
                signIn = pending
            }
        }
        .sheet(isPresented: $isShowingTerms) {
            TermsGate(
                onAccept: {
                    isShowingTerms = false
                    signIn = pendingSignIn
                    pendingSignIn = nil
                },
                onDecline: {
                    isShowingTerms = false
                    pendingSignIn = nil
                })
        }
    }

    /// The feeds chosen once, so `chosenModes` can hold a value.
    private struct ModeSelection: Hashable, Identifiable {
        let modes: Set<FeedMode>
        var id: String { "mode-selection" }
    }

    private static let chosenModesKey = "aloha.chosenModes"

    private static func recordChosenModes(_ modes: Set<FeedMode>) {
        UserDefaults.standard.set(
            modes.map(\.rawValue).sorted(), forKey: chosenModesKey)
    }

    private func start() async {
        guard !Self.hasStarted else {
            // Another window of a running app: the environment is loaded,
            // but this scene still has its own place to come back to.
            await environment.loadIfNeeded()
            pinWindowAccount()
            if initialRoute != nil { openInitialRoute() } else { restoreShell() }
            return
        }
        Self.hasStarted = true
        await environment.loadIfNeeded()
        #if DEBUG
            if MockMode.isEnabled {
                await MockMode.seedIfNeeded(environment)
                hasAcceptedTerms = !MockMode.startsSignedOut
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
        if let pending = IntentNavigation.take() { open(pending) }
        openInitialRoute()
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
            String(localized: "Block \(account.bestDisplayName)?", comment: "Block confirmation")
        case .mute:
            String(localized: "Mute \(account.bestDisplayName)?", comment: "Mute confirmation")
        }
    }

    var detail: String {
        switch kind {
        case .block:
            String(
                localized:
                    "They won't be able to follow you or see your posts, and you won't see theirs.",
                comment: "Block explanation")
        case .mute:
            String(
                localized: "You won't see their posts. They won't be told.",
                comment: "Mute explanation")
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
    }
#endif
