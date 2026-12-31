// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Network
import Observation
import TVServices
import UIKit

@MainActor
@Observable
final class TVModel {
    private(set) var client: APIClient?
    private(set) var apiBase: URL?
    /// The signed-in account, so its own posts offer no Follow.
    private(set) var ownAccountID: String?
    /// The shelves, in the order the spec lists them (docs/09 §5), after
    /// Continue watching.
    let following: TVFeedModel
    let local: TVFeedModel
    let everywhere: TVFeedModel
    let trending: TVFeedModel
    let shorts: TVFeedModel
    private(set) var continueWatching: [ContinueWatchingItem] = []
    private(set) var pendingAuthorisationURL: URL?
    private(set) var errorMessage: String?
    /// The server answered 401: the token was revoked. Everything stops and
    /// the app offers to sign in again; nothing is deleted until the person
    /// says so.
    private(set) var isSignedOut = false
    /// A short line after an action that did not go through. It goes away on
    /// its own.
    private(set) var notice: String?
    /// The one card playing a muted preview, by the id of the post it shows.
    var previewingID: String?
    /// A video a Top Shelf item or a short asked for, and where to start it.
    var presentedVideo: PresentedVideo?
    /// The colour of the signed-in server, read from Nextcloud's `theming`
    /// capability exactly as the phone reads it. `nil` leaves tvOS's own focus
    /// tint, which is also what a plain Mastodon gets.
    private(set) var serverTheme: AlohaThemeModifier.ServerTheme?

    /// What a like, boost or follow changed, over what the post or account
    /// said when it arrived. Keyed by the post shown (`displayed.id`) and the
    /// account id, so every card of the same video agrees.
    private(set) var favourited: [String: Bool] = [:]
    private(set) var boosted: [String: Bool] = [:]
    private(set) var follows: [String: TVFollowState] = [:]

    private var registration: ClientRegistration?
    private var endpoints: OAuthService.Endpoints?
    private var verifier: String?
    private var signInGeneration: UInt64 = 0
    private var isFinishingSignIn = false
    /// The account lives in the app group and the shared Keychain group, so
    /// the Top Shelf extension can read it; a sign-in made by an older build
    /// is moved there on the first read. The phone is a different device and
    /// shares none of it.
    private let accounts = TVAccountStore()
    private var accountID: UUID?
    private var continueWatchingRequestID = UUID()
    /// A link that arrived before the account was restored.
    private var pendingLink: TopShelfLink?
    /// Whether the server keeps watch positions at all. There is no
    /// capability probe on the TV, so the Continue Watching route answers it:
    /// a 404 there is a server without Nextcloud Social's video surface, and
    /// reporting to it would only collect more 404s. `nil` until asked.
    private var keepsWatchPositions: Bool?
    /// When each video last reported, so a periodic tick and the report on
    /// leaving the player never land within the server's coalescing gap.
    private var lastReported: [String: Date] = [:]
    /// When the shelves last loaded. Coming back to the Video tab reloads
    /// them only once they are this old, so focus and paging are not thrown
    /// away by every return from the player.
    private var shelvesLoadedAt: Date?
    private static let shelfFreshness: TimeInterval = 15 * 60
    private let network = TVNetworkPath()
    private var noticeTask: Task<Void, Never>?

    struct PresentedVideo: Identifiable {
        var status: Status
        var position: Double?
        var id: String { status.id }
    }

    init() {
        following = TVFeedModel(source: .following)
        local = TVFeedModel(source: .local)
        everywhere = TVFeedModel(source: .everywhere)
        trending = TVFeedModel(source: .trending)
        shorts = TVFeedModel(source: .shorts)
        for feed in allFeeds { feed.owner = self }
    }

    private var allFeeds: [TVFeedModel] { [following, local, everywhere, trending, shorts] }

    /// Muted card previews play only where the person lets video start on
    /// its own, and not on a network marked Low Data (docs/09 §5).
    var previewsAllowed: Bool {
        UIAccessibility.isVideoAutoplayEnabled && !network.isConstrained
    }

    func restore() async {
        guard client == nil, let account = accounts.load(adoptingLegacy: true) else { return }

        apiBase = account.apiBase
        accountID = account.id
        client = APIClient(
            accountID: account.id, apiBase: account.apiBase, accessToken: account.token)
        if let pendingLink {
            self.pendingLink = nil
            await open(pendingLink)
        }
        await loadServerTheme()
        await loadOwnAccount()
    }

    /// A Top Shelf item: `alohasocial://tv/play/<id>` or `…/show/<id>`.
    func open(_ url: URL) async {
        guard let link = TopShelfLink(url: url) else { return }
        guard client != nil else {
            pendingLink = link
            return
        }
        await open(link)
    }

    private func open(_ link: TopShelfLink) async {
        guard let client, let requestedAccountID = accountID, !isSignedOut else { return }
        do {
            let status = try await client.decode(
                Status.self, from: Endpoint.statuses.status(link.statusID))
            guard isCurrentAccount(requestedAccountID) else { return }
            presentedVideo = PresentedVideo(status: status, position: link.position)
        } catch {
            guard isCurrentAccount(requestedAccountID) else { return }
            handle(
                error,
                notice: String(
                    localized: "Couldn't open that video.", comment: "tvOS Top Shelf link failure"))
        }
    }

    /// Who is signed in. Also the first sign of a revoked token, before any
    /// shelf has asked.
    private func loadOwnAccount() async {
        guard let client, let requestedAccountID = accountID, !isSignedOut else { return }
        do {
            let ownAccountID = try await client.decode(
                Account.self, from: Endpoint.session.verifyCredentials
            ).id
            guard isCurrentAccount(requestedAccountID) else { return }
            self.ownAccountID = ownAccountID
        } catch {
            guard isCurrentAccount(requestedAccountID) else { return }
            handle(error, notice: nil)
        }
    }

    /// Public and unauthenticated, so it can run before anything else does;
    /// fetched per launch rather than stored, because a TV app launches rarely
    /// and an administrator may have changed the colour since.
    func loadServerTheme() async {
        guard let apiBase, let requestedAccountID = accountID, !isSignedOut else { return }
        let root = ServerCapabilities.minimal(apiBase: apiBase).nextcloudRoot
        let theme = await NextcloudThemeProbe().theme(nextcloudRoot: root)
        guard isCurrentAccount(requestedAccountID), self.apiBase == apiBase else { return }
        guard let theme, theme.hasColour else {
            serverTheme = nil
            return
        }
        serverTheme = AlohaThemeModifier.ServerTheme(
            brightHex: theme.hex(onDarkBackground: false),
            darkHex: theme.hex(onDarkBackground: true),
            textHex: theme.textHex)
    }

    // MARK: - Sign-in

    func beginSignIn(host: String) async {
        signInGeneration &+= 1
        let generation = signInGeneration
        errorMessage = nil
        pendingAuthorisationURL = nil
        registration = nil
        endpoints = nil
        verifier = nil
        isFinishingSignIn = false
        if client == nil { apiBase = nil }
        guard let address = ServerProbe.ServerAddress(typed: host) else {
            errorMessage = String(
                localized: "That doesn't look like a server address.", comment: "tvOS sign-in error"
            )
            return
        }

        do {
            let outcome = try await ServerProbe().discover(address)
            guard isCurrentSignIn(generation) else { return }
            apiBase = outcome.apiBase

            let service = OAuthService()
            // The out-of-band redirect is what makes this possible at all:
            // tvOS has no web authentication session.
            let application = try await service.registerApplication(
                base: outcome.apiBase, redirectURI: OAuthService.outOfBandRedirectURI)
            guard isCurrentSignIn(generation) else { return }
            guard let clientID = application.clientID,
                let clientSecret = application.clientSecret
            else { throw APIError.invalidResponse }

            let registration = ClientRegistration(
                host: outcome.instance.domain, clientID: clientID, clientSecret: clientSecret,
                redirectURI: OAuthService.outOfBandRedirectURI)
            self.registration = registration

            let endpoints = await service.discoverEndpoints(base: outcome.apiBase)
            guard isCurrentSignIn(generation) else { return }
            self.endpoints = endpoints

            guard
                let request = service.makeAuthorisationRequest(
                    endpoints: endpoints, clientID: clientID,
                    redirectURI: OAuthService.outOfBandRedirectURI)
            else { throw APIError.invalidResponse }

            guard isCurrentSignIn(generation) else { return }
            verifier = request.pkce.verifier
            pendingAuthorisationURL = request.url
        } catch {
            guard isCurrentSignIn(generation) else { return }
            errorMessage = String(
                localized: "Couldn't reach that server.", comment: "tvOS sign-in error")
        }
    }

    /// Back to the server field from the QR code: a typo in the address, or
    /// the wrong server. Nothing was saved yet, so there is nothing to undo
    /// beyond forgetting the half-made request.
    func cancelSignIn() {
        signInGeneration &+= 1
        isFinishingSignIn = false
        pendingAuthorisationURL = nil
        registration = nil
        endpoints = nil
        verifier = nil
        errorMessage = nil
        if client == nil { apiBase = nil }
    }

    func finishSignIn(code: String) async {
        guard !isFinishingSignIn, let endpoints, let registration, let apiBase, let verifier else {
            return
        }
        isFinishingSignIn = true
        signInGeneration &+= 1
        let generation = signInGeneration

        do {
            let token = try await OAuthService().exchange(
                code: code.trimmingCharacters(in: .whitespaces), endpoints: endpoints,
                clientID: registration.clientID, clientSecret: registration.clientSecret,
                redirectURI: OAuthService.outOfBandRedirectURI, verifier: verifier)
            guard isCurrentSignIn(generation) else { return }

            let id = UUID()
            try accounts.save(TVAccount(id: id, apiBase: apiBase, token: token.accessToken))

            accountID = id
            client = APIClient(accountID: id, apiBase: apiBase, accessToken: token.accessToken)
            pendingAuthorisationURL = nil
            self.registration = nil
            self.endpoints = nil
            self.verifier = nil
            errorMessage = nil
            isSignedOut = false
            isFinishingSignIn = false
            await loadServerTheme()
            await loadOwnAccount()
        } catch {
            guard isCurrentSignIn(generation) else { return }
            isFinishingSignIn = false
            errorMessage = String(
                localized: "That code didn't work. Try again.", comment: "tvOS sign-in error")
        }
    }

    /// From the "signed out" screen, after a 401: forgets the revoked
    /// account, here and on the Top Shelf, and goes back to sign-in.
    func signInAgain() {
        accounts.remove()
        continueWatchingRequestID = UUID()
        if let store = TopShelfSnapshotStore.shared {
            store.remove()
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
        client = nil
        accountID = nil
        ownAccountID = nil
        apiBase = nil
        serverTheme = nil
        isSignedOut = false
        continueWatching = []
        keepsWatchPositions = nil
        lastReported = [:]
        shelvesLoadedAt = nil
        favourited = [:]
        boosted = [:]
        follows = [:]
        previewingID = nil
        presentedVideo = nil
        for feed in allFeeds { feed.reset() }
        cancelSignIn()
    }

    /// Every failure reports here. A 401 stops the app; anything else is
    /// shown where it happened: as `notice` for an action, and as the
    /// shelf's own message for a load (which passes no notice).
    func handle(_ error: any Error, notice message: String?) {
        switch TVLoadFailure(error) {
        case .signedOut?:
            isSignedOut = true
        case .failed?:
            if let message { show(message) }
        case nil:
            break
        }
    }

    private func show(_ message: String) {
        notice = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: - Shelves

    /// Loads the shelves the first time the Video tab shows, and again once
    /// they are stale.
    func loadVideoIfNeeded(now: Date = Date()) async {
        guard client != nil, let requestedAccountID = accountID, !isSignedOut else { return }
        if let shelvesLoadedAt, now.timeIntervalSince(shelvesLoadedAt) < Self.shelfFreshness {
            return
        }
        shelvesLoadedAt = now
        async let followingLoad: Void = following.reload()
        async let localLoad: Void = local.reload()
        async let everywhereLoad: Void = everywhere.reload()
        async let trendingLoad: Void = trending.reload()
        async let resumeLoad: Void = loadContinueWatching()
        _ = await (followingLoad, localLoad, everywhereLoad, trendingLoad, resumeLoad)
        guard accountID == requestedAccountID, !isSignedOut else { return }
        // Nothing came back at all, most likely offline: the next visit to
        // the tab tries again rather than waiting out the freshness window.
        if [following, local, everywhere, trending].allSatisfy({ $0.failed && $0.items.isEmpty }) {
            shelvesLoadedAt = nil
        }
        updateTopShelf()
    }

    /// Every shelf again, from the top: the screen-wide Try again.
    func reloadShelves() async {
        shelvesLoadedAt = nil
        await loadVideoIfNeeded()
    }

    /// The Continue Watching shelf and the Top Shelf it feeds. Also run when
    /// the player closes, so the position just reported shows at once rather
    /// than on the next launch.
    func loadContinueWatching() async {
        guard let client, let requestedAccountID = accountID, !isSignedOut else { return }
        continueWatchingRequestID = UUID()
        let requestID = continueWatchingRequestID
        do {
            let items = try await client.decode(
                LossyArray<ContinueWatchingItem>.self,
                from: Endpoint.video.continueWatching()
            ).elements
            guard isCurrentContinueWatchingRequest(requestID, accountID: requestedAccountID) else {
                return
            }
            continueWatching = items
            keepsWatchPositions = true
        } catch APIError.notFound {
            guard isCurrentContinueWatchingRequest(requestID, accountID: requestedAccountID) else {
                return
            }
            continueWatching = []
            keepsWatchPositions = false
        } catch {
            guard isCurrentContinueWatchingRequest(requestID, accountID: requestedAccountID) else {
                return
            }
            // Offline or a server error says nothing about the route; the
            // shelf keeps what it last showed. A 401 still signs out.
            handle(error, notice: nil)
        }
        guard isCurrentContinueWatchingRequest(requestID, accountID: requestedAccountID) else {
            return
        }
        updateTopShelf()
    }

    private func isCurrentContinueWatchingRequest(_ requestID: UUID, accountID: UUID) -> Bool {
        self.accountID == accountID && !isSignedOut && continueWatchingRequestID == requestID
    }

    /// Where the person got to in a video, by the phone's rules
    /// (`WatchPositionRules`): nothing under ten seconds, never more than one
    /// report in five seconds, and a position past 95 % is the server's cue
    /// to forget it. Never federated, never shown to anybody else (docs/09 §5).
    ///
    /// - Parameter isFinal: the report made on leaving the player. It skips
    ///   the gap: it is one request, and the last seconds are the ones that
    ///   tell the server a video was finished.
    func reportWatched(
        statusID: String, position: Double, duration: Double, isFinal: Bool = false,
        now: Date = Date()
    ) async {
        guard let client, let requestedAccountID = accountID,
            isCurrentAccount(requestedAccountID), keepsWatchPositions != false,
            position.isFinite, duration.isFinite,
            WatchPositionRules.shouldReport(position: position, duration: duration)
        else { return }
        if !isFinal, let last = lastReported[statusID],
            now.timeIntervalSince(last) < WatchPositionRules.minimumReportGap
        {
            return
        }
        lastReported[statusID] = now
        _ = try? await client.send(
            Endpoint.video.reportWatched(statusID, position: position, duration: duration))
    }

    /// Hands the Top Shelf what this screen just loaded, and asks the system
    /// to redraw it only when that changed.
    private func updateTopShelf() {
        guard let accountID, let store = TopShelfSnapshotStore.shared else { return }
        let snapshot = TopShelfSnapshot.make(
            accountID: accountID, continueWatching: continueWatching, following: following.items)
        if (try? store.write(snapshot)) == true {
            TVTopShelfContentProvider.topShelfContentDidChange()
        }
    }

    private func isCurrentAccount(_ accountID: UUID) -> Bool {
        self.accountID == accountID && !isSignedOut
    }

    private func isCurrentSignIn(_ generation: UInt64) -> Bool {
        signInGeneration == generation
    }

    // MARK: - Search

    /// `/api/v2/search`, narrowed on the device to what the TV can play
    /// (docs/09 §5): video posts, and the people and hashtags whose videos
    /// open from there.
    func search(_ query: String) async throws -> SearchResults {
        guard let client, let requestedAccountID = accountID, !isSignedOut else {
            return SearchResults()
        }
        do {
            var results = try await client.decode(
                SearchResults.self, from: Endpoint.search.search(query, resolve: true))
            guard isCurrentAccount(requestedAccountID) else { return SearchResults() }
            results.statuses = results.statuses.filter(TVVideoRules.isShowable)
            return results
        } catch {
            guard isCurrentAccount(requestedAccountID) else { return SearchResults() }
            throw error
        }
    }

    // MARK: - Like, boost, follow

    func isFavourited(_ status: Status) -> Bool {
        favourited[status.displayed.id] ?? status.displayed.favourited
    }

    func isBoosted(_ status: Status) -> Bool {
        boosted[status.displayed.id] ?? status.displayed.reblogged
    }

    /// A followers-only or direct post cannot be boosted, by anyone.
    func canBoost(_ status: Status) -> Bool {
        let visibility = status.displayed.visibility
        return visibility == .public || visibility == .unlisted
    }

    func followState(of account: Account) -> TVFollowState {
        follows[account.id] ?? .unknown
    }

    func isOwn(_ account: Account) -> Bool {
        account.id == ownAccountID
    }

    func toggleFavourite(_ status: Status) async {
        guard let client, let requestedAccountID = accountID, !isSignedOut else { return }
        let id = status.displayed.id
        let wasOn = isFavourited(status)
        favourited[id] = !wasOn
        do {
            try await client.send(Endpoint.statuses.action(id, wasOn ? .unfavourite : .favourite))
        } catch {
            guard isCurrentAccount(requestedAccountID) else { return }
            favourited[id] = wasOn
            handle(
                error,
                notice: wasOn
                    ? String(
                        localized: "The post could not be removed from favorites.",
                        comment: "tvOS action failure")
                    : String(
                        localized: "The post could not be favorited.",
                        comment: "tvOS action failure"))
        }
    }

    func toggleBoost(_ status: Status) async {
        guard let client, let requestedAccountID = accountID, !isSignedOut else { return }
        let id = status.displayed.id
        let wasOn = isBoosted(status)
        boosted[id] = !wasOn
        do {
            try await client.send(Endpoint.statuses.action(id, wasOn ? .unreblog : .reblog))
        } catch {
            guard isCurrentAccount(requestedAccountID) else { return }
            boosted[id] = wasOn
            handle(
                error,
                notice: wasOn
                    ? String(
                        localized: "The boost could not be undone.", comment: "tvOS action failure")
                    : String(
                        localized: "The boost did not go through.", comment: "tvOS action failure"))
        }
    }

    /// Follows, or unfollows; a pending request is withdrawn the same way.
    func toggleFollow(_ account: Account) async {
        guard let client, let requestedAccountID = accountID, !isSignedOut, !isOwn(account) else {
            return
        }
        let before = followState(of: account)
        let unfollow = before == .following || before == .requested
        follows[account.id] = unfollow ? .notFollowing : .following
        do {
            let endpoint =
                unfollow
                ? Endpoint.accounts.simpleAction(account.id, "unfollow")
                : Endpoint.accounts.follow(account.id)
            let relationship = try await client.decode(Relationship.self, from: endpoint)
            guard isCurrentAccount(requestedAccountID) else { return }
            follows[account.id] = TVFollowState(relationship)
        } catch {
            guard isCurrentAccount(requestedAccountID) else { return }
            follows[account.id] = before
            handle(
                error,
                notice: unfollow
                    ? String(localized: "Couldn't unfollow.", comment: "tvOS action failure")
                    : String(localized: "Couldn't follow.", comment: "tvOS action failure"))
        }
    }

    /// Asks once per account whether it is followed, so Follow says the right
    /// thing before it is pressed. Called when a card has held focus long
    /// enough to preview, and when the player or a short opens.
    func loadFollowState(of account: Account) async {
        guard let client, let requestedAccountID = accountID, !isSignedOut,
            !isOwn(account), follows[account.id] == nil
        else { return }
        follows[account.id] = .unknown
        let relationship = try? await client.decode(
            LossyArray<Relationship>.self,
            from: Endpoint.accounts.relationships([account.id])
        ).elements.first
        guard isCurrentAccount(requestedAccountID) else { return }
        guard let relationship else {
            follows[account.id] = nil
            return
        }
        follows[account.id] = TVFollowState(relationship)
    }
}

enum TVFollowState: Equatable {
    case unknown, notFollowing, following, requested

    init(_ relationship: Relationship) {
        self =
            relationship.following
            ? .following : relationship.requested ? .requested : .notFollowing
    }
}

/// One shelf, Shorts, or the videos of a person or hashtag: what it has
/// loaded, whether it is loading, and whether its last load failed.
@MainActor
@Observable
final class TVFeedModel {
    let source: TVFeedSource
    private(set) var buffer = TVFeedBuffer()
    private(set) var isLoading = false
    /// Set when the last load failed for a reason Try again might fix. A
    /// revoked token is the app's to say, not the shelf's.
    private(set) var failed = false
    private(set) var hasLoaded = false
    @ObservationIgnored weak var owner: TVModel?
    /// Bumped by `reset` and `reload`, so a page that arrives for an older
    /// request is dropped rather than added to a newer one.
    @ObservationIgnored private var generation = 0

    init(source: TVFeedSource, owner: TVModel? = nil) {
        self.source = source
        self.owner = owner
    }

    var items: [Status] { buffer.items }
    var isEmptyAndSettled: Bool { hasLoaded && !isLoading && !failed && items.isEmpty }

    func reset() {
        generation += 1
        buffer = TVFeedBuffer()
        isLoading = false
        failed = false
        hasLoaded = false
    }

    /// The first page, replacing what was there.
    func reload() async {
        generation += 1
        await load(from: .start, replacing: true)
    }

    /// The first page, unless one was loaded already.
    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await reload()
    }

    /// The next page, unless one is already on its way or the feed ended.
    func loadMore() async {
        guard !isLoading, buffer.hasMore, hasLoaded else { return }
        await load(from: buffer.cursor, replacing: false)
    }

    /// Called as cards appear: loads the next page while there are still a
    /// few cards to go, so focus does not reach the end and wait. A failed
    /// page waits for Try again instead of retrying on every card.
    func loadMoreIfNeeded(near id: String) {
        guard !failed, buffer.isNearEnd(id) else { return }
        Task { await loadMore() }
    }

    /// Try again: the next page when there is something to go on from, the
    /// first otherwise.
    func retry() async {
        if items.isEmpty {
            await reload()
        } else {
            failed = false
            await loadMore()
        }
    }

    private func load(from cursor: TVFeedCursor, replacing: Bool) async {
        guard let owner, let client = owner.client, !owner.isSignedOut else { return }
        let started = generation
        isLoading = true
        failed = false
        do {
            let page = try await TVFeedLoader.load(source, from: cursor, client: client)
            guard started == generation else { return }
            if replacing {
                buffer.replace(with: page)
            } else {
                buffer.append(page)
            }
            hasLoaded = true
        } catch {
            guard started == generation else { return }
            hasLoaded = true
            if TVLoadFailure(error) == .failed { failed = true }
            owner.handle(error, notice: nil)
        }
        isLoading = false
    }
}

/// Whether the network is one the person asked to go easy on (Low Data
/// Mode). Card previews are a nicety and stop there; playing what was
/// chosen does not.
@MainActor
@Observable
final class TVNetworkPath {
    private(set) var isConstrained = false
    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        // `@Sendable`: the monitor calls it on its own queue, and a closure
        // isolated to the main actor called there traps.
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let constrained = path.isConstrained
            Task { @MainActor in
                guard let self, self.isConstrained != constrained else { return }
                self.isConstrained = constrained
            }
        }
        // Never cancelled: the model that owns this lives as long as the app.
        monitor.start(queue: DispatchQueue(label: "social.aloha.tv.network-path"))
    }
}
