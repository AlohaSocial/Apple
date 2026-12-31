// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaIntelligence
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import OSLog
import Observation
import SwiftData

/// The composition root. Owns the account list, the active account, the theme
/// and the shared services, and is injected through the SwiftUI environment.
@MainActor
@Observable
public final class AppEnvironment {
    public private(set) var sessions: [AccountSession] = []
    public private(set) var activeAccountID: UUID?
    public private(set) var isLoading = true

    public var theme: AlohaTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.themeKey) }
    }
    public var metrics: AlohaMetrics

    public let container: ModelContainer
    public let credentials: CredentialStore
    public let intelligence: any IntelligenceProviding
    public let transport: any HTTPTransport
    /// The servers offered to somebody without an account. Asks nobody
    /// anything until its screen is open.
    public let directory: AlohaDirectory
    public let sync: SyncEngine
    public let notifier: LocalNotifier
    /// Shared by every account's client. The buckets are per host, so two
    /// accounts on one server wait on each other and a 429 to one holds the
    /// other back too, as the server meant it to (docs/08 §3).
    public let rateLimiter = RateLimiter()
    /// Posts written while the server was out of reach (docs/07 §7).
    public let sendQueue = SendQueue()
    /// The shared one in the app; a test passes its own, so removing an
    /// account there does not empty a real cache on disk.
    let imageLoader: ImageLoader
    /// The suggestion to take a break after a long stretch of use, counted
    /// across every window (docs/05 §12).
    public let breakReminder = BreakReminder()

    /// Why this session runs on an empty store in memory, or nil when the
    /// real one opened (`StoreContainer.fallback(of:)`).
    let storeFallback: StoreContainer.Fallback?
    /// Why the accounts could not be read, for the line that says so; nil
    /// when they were.
    public private(set) var storeProblem: StoreContainer.Fallback?
    /// Whether `sessions` is the whole truth: read from the real store. Until
    /// then an empty list is no reason to tell anyone the accounts are gone.
    public private(set) var accountsAreKnown = false

    let accounts: AccountStore
    let timelines: TimelineStore
    let support: SupportStore

    private static let themeKey = "aloha.theme"
    private static let activeAccountKey = AppGroup.activeAccountKey
    private let logger = Logger(subsystem: "social.aloha.app", category: "environment")

    public init(
        container: ModelContainer,
        transport: any HTTPTransport = URLSessionTransport(),
        credentials: CredentialStore = .shared,
        intelligence: any IntelligenceProviding = OnDeviceIntelligence(),
        imageLoader: ImageLoader = .shared,
        directory: AlohaDirectory = AlohaDirectory(storage: DirectoryListFiles())
    ) {
        self.container = container
        self.storeFallback = StoreContainer.fallback(of: container)
        self.storeProblem = storeFallback
        self.imageLoader = imageLoader
        self.transport = transport
        self.credentials = credentials
        self.intelligence = intelligence
        self.directory = directory
        self.accounts = AccountStore(modelContainer: container)
        self.timelines = TimelineStore(modelContainer: container)
        self.support = SupportStore(modelContainer: container)

        self.notifier = LocalNotifier()
        self.sync = SyncEngine(notifier: notifier)

        let stored = UserDefaults.standard.string(forKey: Self.themeKey)
        self.theme = stored.flatMap(AlohaTheme.init(rawValue:)) ?? .system
        self.metrics = AlohaMetrics()
        // An intent run in this process uses these sessions rather than
        // opening the store a second time.
        IntentContext.live = self
    }

    /// The colour the app wears: the active account's Nextcloud, as its
    /// `theming` capability reports it.
    ///
    /// Not a preference. An administrator who has themed their Nextcloud has
    /// already chosen the colour their people know that server by, and asking
    /// the same question again in here gets two answers to it. `nil` on a plain
    /// Mastodon and on a Nextcloud with the Theming app off, which leaves the
    /// app's own accent in place (docs/05 §2).
    public var serverAccent: AlohaThemeModifier.ServerTheme? {
        serverAccent(for: activeSession)
    }

    /// What the watch needs to follow the active account, or `nil` when there
    /// is none. A function rather than a property because it reads the
    /// Keychain, which a view body should not do on every pass.
    public func watchPairing() -> WatchPairing? {
        guard let session = activeSession,
            let token = (try? credentials.token(for: session.id)) ?? nil
        else { return nil }
        let accent = serverAccent
        return WatchPairing(
            accountID: session.id, apiBase: session.snapshot.apiBase, token: token,
            handle: session.snapshot.qualifiedHandle,
            accentBrightHex: accent?.brightHex, accentDarkHex: accent?.darkHex,
            accentTextHex: accent?.textHex,
            defaultVisibility: session.settings.defaultVisibility)
    }

    public var activeSession: AccountSession? {
        guard let activeAccountID else { return sessions.first }
        return sessions.first { $0.id == activeAccountID } ?? sessions.first
    }

    /// The session a window shows: its own account where it has one that is
    /// still signed in here, the active account otherwise (`WindowAccount`).
    public func session(for accountID: UUID?) -> AccountSession? {
        if let accountID, let session = sessions.first(where: { $0.id == accountID }) {
            return session
        }
        return activeSession
    }

    /// The colour a window wears: its own account's server's, which is not
    /// the active account's once two windows show two accounts.
    public func serverAccent(for session: AccountSession?) -> AlohaThemeModifier.ServerTheme? {
        guard let theme = session?.capabilities.theme, theme.hasColour else { return nil }
        return AlohaThemeModifier.ServerTheme(
            brightHex: theme.hex(onDarkBackground: false),
            darkHex: theme.hex(onDarkBackground: true),
            textHex: theme.textHex)
    }

    /// The last request, from anywhere, to show an account (`setActiveAccount`).
    ///
    /// Each main window keeps its own account (docs/09 §2), so a request is
    /// not a global switch: only the window in front adopts it
    /// (`frontWindowID`), and the others stay where they were. A request
    /// made with every window closed is simply the account the next window
    /// opens on.
    public private(set) var accountRequest = WindowAccount.Request(serial: 0, accountID: nil)

    /// The main window that was last in front, by the id its shell gave the
    /// sync engine. Not observed: nothing redraws because focus moved, and
    /// the shells read it only when a request arrives.
    public var frontWindowID: UUID? { shellRequests.frontWindowID }

    /// App-wide requests — compose, open a place, add an account — waiting
    /// for the main window in front to take them.
    public let shellRequests = ShellRequests()

    public var hasAccounts: Bool { !sessions.isEmpty }

    // MARK: - Lifecycle

    /// The first load, shared by everyone who needs the accounts before the
    /// window has asked for them: a notification action answered from the
    /// lock screen launches the app in the background, and arrives before the
    /// shell's own load — or while it is still running.
    private var initialLoad: Task<Void, Never>?

    /// Loads the accounts once; later callers wait for the same load rather
    /// than starting a second one that would replace the sessions under them.
    public func loadIfNeeded() async {
        if let initialLoad {
            await initialLoad.value
            return
        }
        let task = Task { await load() }
        initialLoad = task
        await task.value
    }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        // Before the first read of the active account: a build that kept it
        // in the app's own defaults would otherwise open on the wrong one.
        AppGroup.adoptStandardDefaultsIfNeeded()

        // Listed before the store is read, so an account signed in to while
        // it is cannot look like one that is gone.
        let kept = mayRemoveOrphans ? (try? credentials.accountIDs()) ?? [] : []
        do {
            let snapshots = try await accounts.allAccounts()
            sessions = snapshots.map(makeSession)

            let storedActive = AppGroup.defaults.string(forKey: Self.activeAccountKey)
                .flatMap(UUID.init(uuidString:))
            activeAccountID =
                snapshots.contains { $0.id == storedActive } ? storedActive : snapshots.first?.id
            accountsAreKnown = storeFallback == nil
            if accountsAreKnown {
                Task(priority: .background) { await SpotlightIndexer.dropOutdatedIndex() }
            }
            let orphans = kept.subtracting(snapshots.map(\.id))
            if accountsAreKnown, !orphans.isEmpty {
                Task { await removeOrphans(orphans) }
            }
        } catch {
            logger.error("failed to load accounts: \(String(describing: error), privacy: .public)")
            sessions = []
            storeProblem = storeProblem ?? .unreadable
        }

        // Capabilities refresh on launch and every 24 h, and never block the
        // first paint.
        var userIDChecks: [Task<Void, Never>] = []
        for session in sessions {
            // A connected Nextcloud is remembered in the Keychain; the flag is
            // derived from it rather than stored twice.
            let nextcloud = (try? credentials.nextcloudCredentials(for: session.id)) ?? nil
            await session.setNextcloudConnection(nextcloud)
            if let nextcloud, nextcloud.needsUserID {
                userIDChecks.append(
                    Task { await completeNextcloudUserID(nextcloud, for: session) })
            }
            let connected = nextcloud != nil
            if connected, nextcloudRegistration(for: session.id) != nil {
                await session.setPushActive(true)
            } else if connected, deviceToken != nil {
                // The APNs token can arrive before the accounts are read —
                // at launch on the Mac and on iOS alike — and was then
                // registered for nobody until the next launch.
                Task { await registerForNextcloudPush(session: session) }
            }

            Task { await refreshCapabilitiesIfStale(session) }
            Task { await session.refreshServerState() }
            if !session.needsReauthentication {
                Task(priority: .background) { await SpotlightIndexer.refreshIfStale(session) }
            }
        }

        // Drafts follow the person between devices through their Nextcloud
        // (docs/14 §7): from now on after every save, and once now. Only in
        // the app: the share extension has a post to send and little memory
        // to spare, and what it saves is synced when the app next opens.
        if Bundle.main.bundleURL.pathExtension == "app" {
            await DraftSync.shared.attach(to: self)
            Task {
                // The drafts' folder is named by the user id, so one being
                // corrected is waited for rather than synced under.
                for check in userIDChecks { await check.value }
                await DraftSync.shared.syncAll()
            }
        }
    }

    private func makeSession(_ snapshot: AccountStore.Snapshot) -> AccountSession {
        AccountSession(
            snapshot: snapshot,
            token: try? credentials.token(for: snapshot.id),
            transport: transport,
            timelines: timelines,
            support: support,
            accounts: accounts,
            rateLimiter: rateLimiter
        )
    }

    /// Switching is instantaneous: the new account's cached timeline paints
    /// before any network call (docs/03 §6).
    ///
    /// The account becomes the default for windows opened from now on — and
    /// for the widgets, the Dock menu and the menu bar — and the window in
    /// front switches to it. Other windows keep the account they show.
    public func setActiveAccount(_ id: UUID) {
        guard sessions.contains(where: { $0.id == id }) else { return }
        activeAccountID = id
        storeActiveAccount()
        accountRequest = WindowAccount.Request(
            serial: accountRequest.serial + 1, accountID: id)
    }

    /// Remembers the active account for the next launch and the extensions —
    /// except on a stand-in store, whose accounts are gone by then and would
    /// take the place of the one that is remembered.
    private func storeActiveAccount() {
        guard storeFallback == nil else { return }
        if let activeAccountID {
            AppGroup.defaults.set(activeAccountID.uuidString, forKey: Self.activeAccountKey)
        } else {
            AppGroup.defaults.removeObject(forKey: Self.activeAccountKey)
        }
    }

    // MARK: - Adding and removing

    @discardableResult
    public func addAccount(
        instanceHost: String,
        apiBase: URL,
        account: Account,
        capabilities: ServerCapabilities,
        token: String
    ) async throws -> AccountSession {
        if let existing = existingSession(
            apiBase: apiBase, instanceHost: instanceHost, serverAccountID: account.id)
        {
            return try await signInAgain(existing, account: account, token: token)
        }
        let id = UUID()
        try credentials.setToken(token, for: id)

        let snapshot = try await accounts.addAccount(
            id: id, instanceHost: instanceHost, apiBase: apiBase,
            account: account, capabilities: capabilities)

        let session = makeSession(snapshot)
        sessions.append(session)
        setActiveAccount(session.id)
        // The engine was started for the accounts there were; this one would
        // otherwise not be polled until the app next came to the foreground.
        sync.startPolling(session)

        Task { await session.refreshServerState() }
        // The first account is the moment notifications become meaningful.
        // Only the app asks: an extension has no prompt to show, and outside
        // an app bundle the notification centre does not exist at all.
        var shouldAsk = sessions.count == 1 && Bundle.main.bundleURL.pathExtension == "app"
        #if DEBUG
            if MockMode.isEnabled { shouldAsk = false }
        #endif
        if shouldAsk { Task { await notifier.requestAuthorisation() } }
        return session
    }

    /// The account already signed in on this server as this person, if any:
    /// signing in to it again is a new token for it, not a second account.
    ///
    /// "This server" is the one the sign-in actually reached, by its API
    /// address. The domain and the account id are both the answering
    /// server's word, and a server that named another's domain and one of
    /// its accounts' public ids would otherwise have its own token and
    /// profile written over that account.
    func existingSession(
        apiBase: URL, instanceHost: String, serverAccountID: String
    ) -> AccountSession? {
        guard let key = apiBase.serverKey else { return nil }
        return sessions.first {
            Self.apiKeys(of: $0).contains(key)
                && $0.snapshot.instanceHost.lowercased() == instanceHost.lowercased()
                && $0.snapshot.serverAccountID == serverAccountID
        }
    }

    // MARK: - Client registrations

    /// The keys an account's server is known by: its API address now, and the
    /// one it signed in at, which a re-probe on the same host may have moved
    /// on from (a port, a rewrite).
    private static func apiKeys(of session: AccountSession) -> Set<String> {
        Set(
            [session.capabilities.apiBase.serverKey, session.snapshot.apiBase.serverKey]
                .compactMap { $0 })
    }

    /// The key earlier builds kept an account's registration under — the
    /// instance's domain — where it can be believed: the API's own host, or a
    /// domain the API host sits under (Mastodon's `WEB_DOMAIN`). Any other
    /// domain is only the server's claim, and the registration under it may
    /// be another server's.
    private static func legacyKey(of session: AccountSession) -> String? {
        let domain = session.snapshot.instanceHost.lowercased()
        guard let apiHost = session.capabilities.apiBase.host()?.lowercased(), !domain.isEmpty
        else { return nil }
        if domain == apiHost { return domain }
        return domain.contains(".") && ServerProbe.isHost(apiHost, under: domain) ? domain : nil
    }

    /// Every key the app's registration for an account's server may be kept
    /// under: its API addresses, and the instance domain earlier builds used.
    private static func registrationKeys(of session: AccountSession) -> Set<String> {
        apiKeys(of: session).union([legacyKey(of: session)].compactMap { $0 })
    }

    /// The app's client registration with the server at `apiBase`, if it
    /// already has one there.
    ///
    /// Kept under the API address's `serverKey`, never under the domain the
    /// server reports: a server that named another's domain would otherwise
    /// be sent that server's client secret. Earlier builds did key by the
    /// domain, which is the same key on most servers but not where the API
    /// is on another host or port (Mastodon's `WEB_DOMAIN`). Such a
    /// registration is still found — only through an account here that
    /// signed in at this very API address, under a domain that API host
    /// belongs to (`legacyKey(of:)`) — and is copied to the new key, so
    /// nobody registers the app a second time.
    func clientRegistration(for apiBase: URL) -> ClientRegistration? {
        guard let key = apiBase.serverKey else { return nil }
        if let current = try? credentials.registration(forHost: key) { return current }
        for session in sessions where Self.apiKeys(of: session).contains(key) {
            guard let legacy = Self.legacyKey(of: session), legacy != key,
                var registration = try? credentials.registration(forHost: legacy)
            else { continue }
            registration.host = key
            try? credentials.setRegistration(registration)
            return registration
        }
        return nil
    }

    /// Remembers a fresh registration with the server at `apiBase`, under the
    /// key `clientRegistration(for:)` finds it by.
    func saveClientRegistration(
        clientID: String, clientSecret: String, for apiBase: URL
    ) throws -> ClientRegistration {
        guard let key = apiBase.serverKey else { throw APIError.invalidResponse }
        let registration = ClientRegistration(
            host: key, clientID: clientID, clientSecret: clientSecret)
        try credentials.setRegistration(registration)
        return registration
    }

    /// A fresh sign-in to an account that is already here — the usual answer
    /// to "your sign-in expired". It keeps its id, so its drafts, its queue
    /// and its cache stay its own, and only the token and the flag change.
    private func signInAgain(
        _ session: AccountSession, account: Account, token: String
    ) async throws -> AccountSession {
        try credentials.setToken(token, for: session.id)
        try? await accounts.setNeedsReauthentication(false, for: session.id)
        try? await accounts.updateProfile(account, for: session.id)

        // The client holds the old token; a session built from the stored
        // row picks up the new one.
        let snapshot = (try? await accounts.account(id: session.id)) ?? session.snapshot
        let renewed = makeSession(snapshot)
        let nextcloud = (try? credentials.nextcloudCredentials(for: session.id)) ?? nil
        await renewed.setNextcloudConnection(nextcloud)
        await renewed.setPushActive(session.isPushActive)
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = renewed
        }
        ReadingSignals.forget(session.id)
        setActiveAccount(renewed.id)
        // The old session's loop polled with the old token, or not at all
        // once it was refused; the renewed one replaces it.
        sync.startPolling(renewed)
        Task { await renewed.refreshServerState() }
        return renewed
    }

    /// Removing takes everything with it — token, app password, push, rows,
    /// cached responses, drafts, snapshots, alerts (docs/11 §2) — in an order
    /// that cannot leave half an account behind.
    ///
    /// The account's rows go first. If they cannot be deleted nothing else is
    /// touched and `false` comes back: an account whose token was thrown
    /// away but whose row remains is a dead entry that can neither post nor
    /// be removed. Once the rows are gone, everything after is best effort
    /// and runs to the end whatever fails.
    ///
    /// Everything on this device goes before a server is asked anything:
    /// offline, the revocations used to be waited for with the secrets and
    /// the widgets' copies still in place. The secrets are read first, for
    /// the revocations to use, and deleted last, so an app killed on the way
    /// finds them at its next launch and finishes the job
    /// (`removeOrphans`).
    ///
    /// Before anything, polling and streaming for it stop: a poll that
    /// finished after the rows were deleted wrote them back, for an account
    /// that no longer exists.
    @discardableResult
    public func removeAccount(_ id: UUID) async -> Bool {
        guard let session = sessions.first(where: { $0.id == id }) else { return false }
        var removed = false
        // Held through the background, or a swipe home would suspend it.
        await BackgroundWork.finishingInBackground("sign-out") {
            removed = await self.remove(session)
        }
        return removed
    }

    private func remove(_ session: AccountSession) async -> Bool {
        let id = session.id
        await sync.forget(id)
        DraftSync.shared.forget(id)

        do {
            try await timelines.deleteEverything(forAccount: id)
        } catch {
            logger.error(
                "could not delete the account's rows: \(String(describing: error), privacy: .public)"
            )
            sync.readmit(id)
            return false
        }

        let grants = grants(of: session)

        // The app's registration with that server, under each key it may be
        // kept by, where no other account here is known by that key still —
        // which only a store that could be read can say.
        if storeFallback == nil {
            let stillUsed = sessions.filter { $0.id != id }
                .reduce(into: Set<String>()) { $0.formUnion(Self.registrationKeys(of: $1)) }
            for key in Self.registrationKeys(of: session).subtracting(stillUsed) {
                try? credentials.removeRegistration(forHost: key)
            }
        }

        sessions.removeAll { $0.id == id }
        if activeAccountID == id {
            activeAccountID = sessions.first?.id
            storeActiveAccount()
        }
        await clearLocalState(for: id)

        await revoke(grants)
        return true
    }

    /// What the extensions, the system and the caches hold for an account,
    /// then its secrets.
    private func clearLocalState(for id: UUID) async {
        AccountTeardown.removeSharedState(for: id, in: AppGroup.defaults)
        ReadingSignals.forget(id)
        // Clear responses old builds may have stored without an account key.
        // Current authenticated sessions do not use a shared URL cache.
        transport.removeCachedResponses()
        // Builds before this one fetched Nextcloud previews with the app
        // password through the shared session, whose cache kept them.
        URLCache.shared.removeAllCachedResponses()
        // Asked of the system, which may take its time or never answer:
        // Spotlight did not, and the secrets below stayed. The requests are
        // out by then and go on without being waited for.
        let notifier = notifier
        let forgetInSpotlight = forgetInSpotlight
        let system = Task {
            async let alerts: Void = notifier.removeAll(for: id)
            async let index: Void = forgetInSpotlight(id)
            _ = await (alerts, index)
        }
        await Self.wait(for: system, atMost: systemLimit)
        // Private media has its own cache scope and is removed with this
        // account; public media from other signed-in accounts stays available.
        await imageLoader.clear(accountID: id)
        await SpatialOriginal.clear(accountID: id)
        #if os(visionOS)
            await DepthFile.clear(accountID: id)
        #endif
        credentials.removeSecrets(for: id)
    }

    /// How long signing out waits for the notification centre and Spotlight.
    @ObservationIgnored var systemLimit: Duration = .seconds(5)

    /// Takes an account's posts out of Spotlight; tests put their own here.
    @ObservationIgnored var forgetInSpotlight: @Sendable (UUID) async -> Void = {
        await SpotlightIndexer.removeEverything(for: $0)
    }

    /// Returns when `work` is done, or after `limit` if that comes first. The
    /// work is not cancelled, and need not notice that nobody waits any more.
    private static func wait(for work: Task<Void, Never>, atMost limit: Duration) async {
        let (done, signal) = AsyncStream<Void>.makeStream()
        Task {
            await work.value
            signal.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            signal.finish()
        }
        for await _ in done {}
        timer.cancel()
    }

    /// What the servers granted an account, in memory once the Keychain has
    /// forgotten it.
    private struct Grants {
        var apiBase: URL
        var token: String?
        var registration: ClientRegistration?
        var nextcloud: NextcloudLoginFlow.Credentials?
        var push: NextcloudPush.Registration?
    }

    private func grants(of session: AccountSession) -> Grants {
        Grants(
            apiBase: session.capabilities.apiBase,
            token: (try? credentials.token(for: session.id)) ?? nil,
            registration: clientRegistration(for: session.capabilities.apiBase),
            nextcloud: (try? credentials.nextcloudCredentials(for: session.id)) ?? nil,
            push: nextcloudRegistration(for: session.id))
    }

    /// How long signing out waits for the servers, all told. Offline there is
    /// nothing to wait for, and the account is already gone from here.
    @ObservationIgnored var revocationLimit: Duration = .seconds(10)

    /// Hands back what the servers granted. Best effort: a failure does not
    /// block the local sign-out, which is done.
    private func revoke(_ grants: Grants) async {
        let transport = transport
        let work = Task {
            async let nextcloud: Void = Self.revokeNextcloud(grants, transport: transport)
            async let token: Void = Self.revokeToken(grants, transport: transport)
            _ = await (nextcloud, token)
        }
        let limit = revocationLimit
        let timer = Task {
            try? await Task.sleep(for: limit)
            work.cancel()
        }
        await work.value
        timer.cancel()
    }

    /// The push subscription, then the app password it is taken back with,
    /// which reaches Files, Talk and the rest of the Nextcloud, not only
    /// Social: left alone it would stay valid long after the account it was
    /// granted for was gone from here.
    private static func revokeNextcloud(_ grants: Grants, transport: any HTTPTransport) async {
        guard let nextcloud = grants.nextcloud else { return }
        if let push = grants.push {
            await NextcloudPush(transport: transport).unsubscribe(
                credentials: nextcloud, registration: push)
        }
        await NextcloudLoginFlow(transport: transport).revoke(nextcloud)
    }

    private static func revokeToken(_ grants: Grants, transport: any HTTPTransport) async {
        guard let token = grants.token, let registration = grants.registration else { return }
        let service = OAuthService(transport: transport)
        let endpoints = await service.discoverEndpoints(base: grants.apiBase)
        try? await service.revoke(
            token: token, endpoints: endpoints,
            clientID: registration.clientID, clientSecret: registration.clientSecret)
    }

    // MARK: - Left behind

    /// Whether secrets of accounts the store does not have may be deleted.
    /// Only where the store's word is good: the app's own store, opened and
    /// read, shared by every process the Keychain items are shared with, and
    /// none moved aside whose accounts might be put back.
    private var mayRemoveOrphans: Bool {
        storeFallback == nil && Bundle.main.bundleURL.pathExtension == "app"
            && container.configurations.allSatisfy { !$0.isStoredInMemoryOnly }
            && (AppGroup.isEnabled || AppGroup.keychainAccessGroup == nil)
            && !StoreContainer.hasStoresMovedAside()
    }

    /// Finishes removals that were cut short, and forgets the secrets that
    /// outlive an app deleted without signing out: whatever the Keychain
    /// keeps for an account the store does not know.
    func removeOrphans(_ orphans: Set<UUID>) async {
        guard storeFallback == nil else { return }
        for id in orphans where !sessions.contains(where: { $0.id == id }) {
            logger.notice("removing what was left of an account that is no longer here")
            await clearLocalState(for: id)
        }
    }

    // MARK: - Capabilities

    func refreshCapabilitiesIfStale(_ session: AccountSession) async {
        guard session.capabilities.isStale() else { return }

        let probe = ServerProbe(transport: transport)
        guard let resolved = await probe.resolveInstance(base: session.capabilities.apiBase)
        else {
            // A 404 where a route should exist may mean an administrator added
            // or removed the rewrite; re-probe, at most once an hour.
            await reprobeAPIBase(session)
            return
        }
        // An answer that came from another host, through a redirect, is not
        // this server's: its streaming address and the rest would otherwise
        // be adopted as though it were. The same rule as a re-probe.
        guard
            ServerProbe.mayAdopt(apiBase: resolved.base, replacing: session.capabilities.apiBase)
        else {
            logger.notice("instance answered from another host; keeping the stored capabilities")
            return
        }
        let instance = resolved.instance

        let nodeInfo = await probe.fetchNodeInfo(
            origin: session.capabilities.apiBase.originString)
        let detector = CapabilityDetector(transport: transport)
        let token = try? credentials.token(for: session.id)
        let capabilities = await detector.detect(
            apiBase: session.capabilities.apiBase, accessToken: token,
            instance: instance, nodeInfo: nodeInfo)

        await session.updateCapabilities(capabilities)
    }

    private var lastReprobe: [UUID: Date] = [:]

    private func reprobeAPIBase(_ session: AccountSession) async {
        let now = Date()
        guard ServerProbe.mayReprobe(lastAttempt: lastReprobe[session.id], now: now) else {
            return
        }
        lastReprobe[session.id] = now

        let probe = ServerProbe(transport: transport)
        // The address is rebuilt from the stored API base rather than from the
        // bare host: only the API base carries the scheme and the port, and a
        // private-network http account must be found again over http.
        let address = ServerProbe.ServerAddress(
            apiBase: session.capabilities.apiBase)
        guard let outcome = try? await probe.discover(address)
        else { return }

        guard outcome.apiBase != session.capabilities.apiBase else { return }
        guard
            ServerProbe.mayAdopt(
                apiBase: outcome.apiBase, replacing: session.capabilities.apiBase)
        else {
            logger.notice("API base answered from another host; keeping the stored one")
            return
        }
        logger.notice("API base moved; adopting the new one")

        var capabilities = session.capabilities
        capabilities.apiBase = outcome.apiBase
        await session.updateCapabilities(capabilities)
    }

    // MARK: - Maintenance

    private var maintenanceLoop: Task<Void, Never>?
    private var isSweeping = false

    /// Sweeps by itself once a day, a while after launch and then on a long
    /// timer, on top of the maintenance background task (`MaintenanceSchedule`).
    /// Safe to call from every window: the loop starts once.
    public func startMaintenance() {
        guard maintenanceLoop == nil else { return }
        maintenanceLoop = Task { [weak self] in
            try? await Task.sleep(for: MaintenanceSchedule.launchDelay)
            while !Task.isCancelled {
                await self?.sweepCachesIfDue()
                // On iOS the app is suspended in between; the clock is not,
                // so the first check after coming back is right away, and the
                // settle delay keeps it behind that return's own refresh.
                try? await Task.sleep(for: MaintenanceSchedule.checkInterval)
                try? await Task.sleep(for: MaintenanceSchedule.settleDelay)
            }
        }
    }

    func sweepCachesIfDue(now: Date = Date()) async {
        guard MaintenanceSchedule.isDue(lastRun: MaintenanceSchedule.lastRun(), now: now)
        else { return }
        // Only in the foreground where the system suspends the app: a sweep
        // still writing to the shared store when a background wake ends gets
        // the app killed for holding the file. A Mac keeps running.
        guard SyncEngine.processOutlivesScenes || sync.hasForegroundScene else { return }
        await BackgroundWork.finishingInBackground("maintenance") {
            await self.sweepCaches()
        }
    }

    /// The budgeted sweep of the store, the image cache's eviction and the
    /// composer's leftover originals, from the background task or from
    /// `startMaintenance`.
    public func sweepCaches() async {
        // A stand-in store knows of no drafts, so whatever belongs to one
        // would look left over.
        guard !isSweeping, storeFallback == nil else { return }
        isSweeping = true
        defer { isSweeping = false }
        await Self.sweep(container)
        MaintenanceSchedule.recordRun(at: Date())
    }

    /// Off the main actor on purpose, with a timeline store of its own: a
    /// whole pass takes a while, and on the shared one every timeline opened
    /// meanwhile would wait behind it.
    ///
    /// It is a second context on the same file, as the widgets' and the
    /// share extension's are. SQLite takes the two contexts' writes one at a
    /// time, and every call on the shared store fetches afresh, so it never
    /// holds a row across calls that the sweep could take from under it.
    /// What the sweep removes — timelines that gained nothing for a week,
    /// statuses nothing points at — is what a sync is least likely to be
    /// writing. Where one was, the deletion stands and the other save still
    /// succeeds; the row is missing from the cache until the next fetch
    /// writes it again, which is all a cache needs.
    @concurrent
    private static func sweep(_ container: ModelContainer) async {
        let timelines = TimelineStore(modelContainer: container)
        try? await timelines.sweep()
        await ImageLoader.shared.evictDiskCacheIfNeeded()
        ComposerUploader.sweepStaleOriginals()
    }

    // MARK: - Nextcloud push

    /// The APNs token, handed over by the app delegate.
    public private(set) var deviceToken: Data?

    public func setDeviceToken(_ token: Data) async {
        deviceToken = token
        for session in sessions where session.hasNextcloudConnection {
            await registerForNextcloudPush(session: session)
        }
    }

    /// A connection made before the user ID was asked for learns it once, so
    /// Files is browsed under the right name where it is not the login name.
    /// So does one whose id was asked for by a build that sent cookies, and
    /// may be another account's (`Credentials.isUserIDConfirmed`).
    /// Written back only if the connection is still the one asked about: a
    /// disconnect while the request was out must stay a disconnect.
    func completeNextcloudUserID(
        _ nextcloud: NextcloudLoginFlow.Credentials, for session: AccountSession
    ) async {
        let flow = NextcloudLoginFlow(transport: transport)
        guard let userID = await flow.userID(for: nextcloud),
            let current = (try? credentials.nextcloudCredentials(for: session.id)) ?? nil,
            current == nextcloud
        else { return }
        let completed = current.confirming(userID: userID)
        try? credentials.setNextcloudCredentials(completed, for: session.id)
        await session.setNextcloudConnection(completed)
    }

    /// Registers through **Nextcloud's own push proxy**, which is what the
    /// official client uses. Social serves no Web Push of its own, but the
    /// Nextcloud underneath it does — so where the person has connected it,
    /// this is a real push path and polling can stand down (docs/08 §6).
    public func registerForNextcloudPush(session: AccountSession) async {
        guard let deviceToken,
            let credentials = (try? credentials.nextcloudCredentials(for: session.id)) ?? nil
        else { return }

        let keys: NextcloudPushKeys
        if let existing = nextcloudPushKeys(for: session.id) {
            keys = existing
        } else {
            guard let generated = try? NextcloudPushKeys.generate() else { return }
            keys = generated
            storeNextcloudPushKeys(generated, for: session.id)
        }

        do {
            let registration = try await NextcloudPush(transport: transport).subscribe(
                credentials: credentials, deviceToken: deviceToken, keys: keys)
            storeNextcloudRegistration(registration, for: session.id)
            await session.setPushActive(true)
            logger.info("nextcloud push active for an account")
        } catch NextcloudPush.PushError.notificationsAppUnavailable {
            // A Nextcloud without the notifications app. Polling continues.
            logger.notice("nextcloud has no notifications app; polling continues")
        } catch {
            logger.error(
                "nextcloud push registration failed: \(String(describing: error), privacy: .public)"
            )
        }
    }

    public func unregisterNextcloudPush(session: AccountSession) async {
        guard let credentials = (try? credentials.nextcloudCredentials(for: session.id)) ?? nil,
            let registration = nextcloudRegistration(for: session.id)
        else { return }

        await NextcloudPush(transport: transport).unsubscribe(
            credentials: credentials, registration: registration)
        removeNextcloudPushState(for: session.id)
        await session.setPushActive(false)
    }

    // Stored in the Keychain beside the token, under the same accessibility
    // class: a push key that syncs is a push key another device can read.
    func nextcloudPushKeys(for accountID: UUID) -> NextcloudPushKeys? {
        guard let raw = (try? credentials.pushKeys(for: accountID)) ?? nil,
            let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(NextcloudPushKeys.self, from: data)
    }

    private func storeNextcloudPushKeys(_ keys: NextcloudPushKeys, for accountID: UUID) {
        guard let data = try? JSONEncoder().encode(keys),
            let raw = String(data: data, encoding: .utf8)
        else { return }
        try? credentials.setPushKeys(raw, for: accountID)
    }

    func nextcloudRegistration(for accountID: UUID) -> NextcloudPush.Registration? {
        guard
            let data = AppGroup.defaults.data(
                forKey: "aloha.ncPush.\(accountID.uuidString)")
        else { return nil }
        return try? JSONDecoder().decode(NextcloudPush.Registration.self, from: data)
    }

    private func storeNextcloudRegistration(
        _ registration: NextcloudPush.Registration, for accountID: UUID
    ) {
        guard let data = try? JSONEncoder().encode(registration) else { return }
        AppGroup.defaults.set(data, forKey: "aloha.ncPush.\(accountID.uuidString)")
    }

    private func removeNextcloudPushState(for accountID: UUID) {
        try? credentials.removePushKeys(for: accountID)
        AppGroup.defaults.removeObject(forKey: "aloha.ncPush.\(accountID.uuidString)")
    }

    /// Entry point for `BGAppRefreshTask`.
    ///
    /// Kept short on purpose: iOS grants fewer wakes to an app whose
    /// refreshes run long, and every wake it withholds is an alert that
    /// comes late (docs/08 §4). The caller reloads the widgets once it returns.
    public func performBackgroundRefresh() async -> Int {
        await loadIfNeeded()
        sync.attach(to: self)
        // Notifications and the badge first: they are what the wake is for,
        // and a post being uploaded could otherwise spend all of its time.
        let fresh = await sync.performBackgroundRefresh()
        // Then a post waiting for the network, in what is left.
        sendQueue.attach(to: self)
        await sendQueue.drainAll()
        // Direct messages, photos and the countdowns' scheduled posts and
        // poll, briefly: a snapshot that is still fresh is not fetched again.
        await WidgetSnapshotWriter.refreshAll(self, budget: .seconds(4), reloadsWidgets: false)
        // A countdown whose poll closed or post went out ends (docs/09 §9).
        await EventLiveActivities.endFinished()
        // Drafts are not synced here: they wait happily for the next launch.
        return fresh
    }
}
