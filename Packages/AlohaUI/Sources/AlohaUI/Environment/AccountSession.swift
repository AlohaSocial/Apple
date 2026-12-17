// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaModels
import AlohaNetwork
import AlohaStore
import CryptoKit
import Foundation
import OSLog
import Observation

/// One signed-in account's live services. Created and torn down with the
/// account — a signed-out account leaves no live object and no cached bytes.
///
/// On the main actor, where SwiftUI reads it: its snapshot and flags change
/// only there, so a view never sees one half-written. The network and store
/// work it starts runs on their own actors.
@MainActor
@Observable
public final class AccountSession: Identifiable {
    public let id: UUID
    public private(set) var snapshot: AccountStore.Snapshot
    public let client: APIClient
    /// A short digest of the token this session was built with, never the
    /// token itself. A fresh sign-in keeps the account's id but builds a new
    /// session with the new token, and this is how the watch, which is handed
    /// the token, hears that it changed.
    public let tokenFingerprint: String?

    private let timelines: TimelineStore
    private let support: SupportStore
    private let accounts: AccountStore
    private let logger = Logger(subsystem: "social.aloha.app", category: "session")

    public init(
        snapshot: AccountStore.Snapshot,
        token: String?,
        transport: any HTTPTransport,
        timelines: TimelineStore,
        support: SupportStore,
        accounts: AccountStore,
        rateLimiter: RateLimiter = RateLimiter()
    ) {
        self.id = snapshot.id
        self.snapshot = snapshot
        self.timelines = timelines
        self.support = support
        self.accounts = accounts
        self.tokenFingerprint = token.map(Self.fingerprint)
        // The limiter is the environment's, one for every account: its
        // buckets are per host, and five accounts on one small instance
        // should spend one budget between them rather than five (docs/08 §3).
        self.client = APIClient(
            accountID: snapshot.id,
            apiBase: snapshot.capabilities.apiBase,
            accessToken: token,
            transport: transport,
            rateLimiter: rateLimiter
        )
    }

    /// Eight bytes of SHA-256: enough to tell two tokens apart, too little
    /// to stand in for either.
    static func fingerprint(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public var capabilities: ServerCapabilities { snapshot.capabilities }
    public var settings: AccountSettings { snapshot.settings }
    public var needsReauthentication: Bool { snapshot.needsReauthentication }

    /// Whether a Nextcloud app password has been granted for this account.
    /// Files browsing and push both depend on it.
    public private(set) var hasNextcloudConnection = false

    /// The status this account just posted. Timelines showing the account's own
    /// feed insert it at the top immediately — a post that only turns up after
    /// the next refresh, behind a "new posts" pill, reads as lost.
    public private(set) var lastPosted: Status?

    public func notePosted(_ status: Status) {
        lastPosted = status
    }

    /// Records whether a Nextcloud app password has been granted, and hands it
    /// to the client so the few `#[NoAdminRequired]` routes — deleting the
    /// Social account is the one that matters — can be reached at all. The
    /// Social OAuth token is not a Nextcloud session and those routes refuse
    /// it (docs/03 §5).
    public func setNextcloudConnection(_ credentials: NextcloudLoginFlow.Credentials?) async {
        hasNextcloudConnection = credentials != nil
        await client.updateNextcloudAuthorization(credentials?.basicAuthorization)
    }

    /// True once Nextcloud's proxy is delivering pushes for this account.
    /// The poller drops to a safety-net interval rather than stopping, because
    /// a push that never arrives should still be caught.
    public private(set) var isPushActive = false

    public func setPushActive(_ value: Bool) async {
        isPushActive = value
    }

    /// Set when the server said this Nextcloud user has not set up their
    /// Aloha Social account yet (`account-not-set-up`): where to finish, in a
    /// browser. A state, like re-authentication, rather than an error to show
    /// once and forget — every screen fails the same way until it is done.
    public private(set) var accountSetupURL: URL?
    /// Whether the server said so at all, with or without an address.
    public private(set) var needsAccountSetup = false
    /// Whether For you learns from this reader's reading right now, as the
    /// server last said. Off until it has said so: nothing is collected for a
    /// reader the server would not learn from (`ReadingSignals`).
    public internal(set) var learnsFromReading = false

    /// Whether this account's server reads Bluesky for it. Learned by asking
    /// (`BlueskyAvailability.probe`); `.unknown` until then.
    public private(set) var bluesky: BlueskyAvailability = .unknown

    public func refreshBlueskyAvailability() async {
        guard capabilities.isNextcloudSocial else {
            bluesky = .off
            return
        }
        bluesky = await BlueskyAvailability.probe(client)
    }

    /// The server's notification delivery as last read, so a write sends the
    /// parts this app does not edit (the passthrough switches) back as they
    /// were rather than as defaults.
    var serverNotificationDelivery: NotificationDeliverySettings?

    /// Where this account's break reminder is kept: `true` once the server
    /// has shown it has the preference (Aloha Social), `false` once it has
    /// said it has not (a 404, or any other server), `nil` before either.
    /// Only where it is `false` does the choice live on this device alone.
    public internal(set) var breakReminderIsOnServer: Bool?

    public var visibleModes: [FeedMode] {
        settings.visibleModes(capabilities: capabilities)
    }

    // MARK: - Stores

    public var timelineStore: TimelineStore { timelines }
    public var supportStore: SupportStore { support }

    /// Refreshes of this account's timelines under way, shared between the
    /// windows showing the same one: on a Mac with three windows on Home, a
    /// poll fetches and writes the head once, not three times.
    @ObservationIgnored let timelineRefreshes = TimelineRefreshCoordinator()

    // MARK: - Mutation

    public func updateSettings(_ transform: @Sendable (inout AccountSettings) -> Void) async {
        var settings = snapshot.settings
        transform(&settings)
        snapshot.settings = settings
        try? await accounts.updateSettings(settings, for: id)
    }

    public func updateCapabilities(_ capabilities: ServerCapabilities) async {
        snapshot.capabilities = capabilities
        await client.updateAPIBase(capabilities.apiBase)
        try? await accounts.updateCapabilities(capabilities, for: id)
    }

    /// A revoked token stops polling and raises a banner. It never deletes the
    /// account or its cache (docs/02 §6).
    public func markNeedsReauthentication() async {
        guard !snapshot.needsReauthentication else { return }
        snapshot.needsReauthentication = true
        try? await accounts.setNeedsReauthentication(true, for: id)
        logger.notice("account marked as needing re-authentication")
    }

    public func handle(_ error: any Error) async {
        if let apiError = error as? APIError, apiError.isAccountNotSetUp {
            needsAccountSetup = true
            accountSetupURL = apiError.accountSetupURL ?? accountSetupURL
            return
        }
        if let apiError = error as? APIError, apiError.requiresReauthentication {
            // A 401 on one route is not a revoked token.
            //
            // Nextcloud Social's own routes — statistics, interests, channels,
            // memories — and anything behind a token scope answer 401 for
            // reasons that say nothing about the account. Marking the whole
            // account from one request's failure is how a person ends up being
            // told their sign-in expired on half the screens while they are
            // perfectly signed in.
            //
            // So verify against the one endpoint that is authoritative before
            // believing it: if the token still works, the 401 belonged to that
            // route and nothing else changes.
            //
            // Already marked, there is nothing left to learn: only a fresh
            // sign-in clears it, and a 401 that arrives after the shared check
            // has ended would otherwise ask again.
            guard !snapshot.needsReauthentication else { return }
            guard await isTokenRefused() else { return }
            await markNeedsReauthentication()
        }
    }

    /// The check in flight, shared: ten screens failing at once ask once.
    /// No lock: the session is on the main actor, and so is every caller.
    private var tokenCheck: Task<Bool, Never>?

    /// Whether `verify_credentials` itself says the token is no good.
    ///
    /// Only its own 401 counts. Offline, a timeout or a 5xx says nothing
    /// about the token, and treating any failure as "signed out" is how a
    /// person on a train is asked to sign in again.
    private func isTokenRefused() async -> Bool {
        let check: Task<Bool, Never>
        if let running = tokenCheck {
            check = running
        } else {
            let client = client
            check = Task {
                do {
                    _ = try await client.decode(
                        Account.self, from: Endpoint.session.verifyCredentials)
                    return false
                } catch let error as APIError {
                    return error.requiresReauthentication
                } catch {
                    return false
                }
            }
            tokenCheck = check
        }
        let refused = await check.value
        if tokenCheck == check { tokenCheck = nil }
        return refused
    }

    /// Adopts the server's own statement of this account's defaults, and
    /// latches the three capabilities that have nothing to announce them.
    public func refreshServerState() async {
        await refreshProfile()
        do {
            let preferences = try? await client.decode(
                Preferences.self, from: Endpoint.instance.preferences)
            if let preferences {
                await updateSettings { $0.adopt(preferences) }
                // An answer at all means the account exists now.
                needsAccountSetup = false
                accountSetupURL = nil
            }
            if capabilities.isNextcloudSocial {
                await adoptServerReaderSettings()
                await refreshReadingLearning(preferences: preferences)
            }
            await refreshBreakReminder(preferences: preferences)
            if capabilities.filtersV2 {
                let filters = try await client.decode(
                    LossyArray<Filter>.self, from: Endpoint.filters.all)
                try await support.replaceFilters(filters.elements, accountID: id)
            }
        } catch {
            await handle(error)
        }
    }

    /// The account as the server has it now: a handle, a name or an avatar
    /// changed on the web would otherwise stay as they were at sign-in.
    func refreshProfile() async {
        guard
            let account = try? await client.decode(
                Account.self, from: Endpoint.session.verifyCredentials)
        else { return }
        adoptProfile(account)
        try? await accounts.updateProfile(account, for: id)
    }

    /// The profile fields of the snapshot, as `account` has them.
    func adoptProfile(_ account: Account) {
        snapshot.handle = account.acct
        snapshot.displayName = account.bestDisplayName
        snapshot.avatarURL = account.preferredAvatarURL
        snapshot.headerURL = account.preferredHeaderURL
    }

    /// Back to signed in, after a fresh sign-in to this same account.
    func clearNeedsReauthentication() async {
        guard snapshot.needsReauthentication else { return }
        snapshot.needsReauthentication = false
        try? await accounts.setNeedsReauthentication(false, for: id)
    }

    public func latchCapabilities(observing statuses: [Status]) async {
        var updated = snapshot.capabilities
        updated.latch(observing: statuses)
        guard updated != snapshot.capabilities else { return }
        await updateCapabilities(updated)
    }
}
