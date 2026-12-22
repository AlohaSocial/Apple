// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import AppIntents
import CoreSpotlight
import Foundation
import OSLog
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Handoff and Spotlight, both resolving through `RouteResolver` so every entry
/// point behaves identically (docs/09 §11, §12).
public enum Continuity {
    public static let viewingTimeline = "social.aloha.app.viewingTimeline"
    public static let viewingStatus = "social.aloha.app.viewingStatus"
    public static let viewingProfile = "social.aloha.app.viewingProfile"
    public static let composing = "social.aloha.app.composing"

    public static let allActivityTypes = [
        viewingTimeline, viewingStatus, viewingProfile, composing,
    ]

    /// The activity type a screen advertises.
    public static func activityType(for route: Route) -> String {
        switch route {
        case .thread, .video: viewingStatus
        case .profile, .handle: viewingProfile
        default: viewingTimeline
        }
    }

    public static func activity(for route: Route, title: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: activityType(for: route))
        configure(activity, route: route, title: title, account: nil)
        return activity
    }

    /// Fills in an activity for one screen.
    ///
    /// The account travels with the route: a post id means nothing on another
    /// server, so the other device has to open it under the same account, or
    /// not at all. Where the screen has a web address the activity carries
    /// it too, so a device without the app opens the page in a browser.
    public static func configure(
        _ activity: NSUserActivity, route: Route, title: String,
        account: AccountIdentity?
    ) {
        activity.title = title
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = false
        #if !os(macOS)
            activity.isEligibleForPrediction = true
        #endif
        var info: [String: Any] = [:]
        if let data = try? JSONEncoder().encode(route) { info["route"] = data }
        if let account { info["account"] = account.handle }
        activity.userInfo = info
        activity.webpageURL = account.flatMap { webpageURL(for: route, host: $0.host) }
        // SwiftUI hands the same activity back as the screen changes, so a
        // screen with no entity clears the one before it.
        activity.appEntityIdentifier = entityIdentifier(for: route, accountID: account?.id)
    }

    /// The post or person on screen, as the App Entity Siri and Apple
    /// Intelligence resolve it, so "reply to this" or "who is this?" means
    /// what is being read. Their ids are server ids, with the account the
    /// screen is showing (`AccountScopedID`). A profile opened by handle has
    /// no id until it loads, and is left untagged.
    static func entityIdentifier(for route: Route, accountID: UUID? = nil) -> EntityIdentifier? {
        switch route {
        case .thread(let id), .threadReader(let id), .video(let id):
            EntityIdentifier(
                for: PostEntity.self,
                identifier: AccountScopedID(accountID: accountID, serverID: id).entityID)
        case .profile(let id):
            EntityIdentifier(
                for: PersonEntity.self,
                identifier: AccountScopedID(accountID: accountID, serverID: id).entityID)
        default:
            nil
        }
    }

    /// A draft continues between devices; its media does not, because it may
    /// not exist on the other one — and the activity says so.
    public static func composingActivity(draft: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: composing)
        configureComposing(activity, draft: draft, account: nil)
        return activity
    }

    public static func configureComposing(
        _ activity: NSUserActivity, draft: String, account: AccountIdentity?
    ) {
        activity.title = String(
            localized: "Writing a post", bundle: .module, comment: "Handoff title")
        activity.isEligibleForHandoff = true
        var info: [String: Any] = ["draft": draft]
        if let account { info["account"] = account.handle }
        activity.userInfo = info
    }

    public static func route(from activity: NSUserActivity) -> Route? {
        guard let data = activity.userInfo?["route"] as? Data else { return nil }
        return try? JSONDecoder().decode(Route.self, from: data)
    }

    public static func draft(from activity: NSUserActivity) -> String? {
        activity.userInfo?["draft"] as? String
    }

    /// The account an activity was advertised under, as its qualified handle.
    public static func accountHandle(from activity: NSUserActivity) -> String? {
        activity.userInfo?["account"] as? String
    }

    /// The public page for a screen, where Mastodon's web paths name one
    /// without a server-side lookup.
    static func webpageURL(for route: Route, host: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        switch route {
        case .hashtag(let name): components.path = "/tags/\(name)"
        case .handle(let handle):
            components.path = "/@\(handle.hasPrefix("@") ? String(handle.dropFirst()) : handle)"
        case .explore: components.path = "/explore"
        default: return nil
        }
        return components.url
    }

    /// A screen's Handoff title.
    static func title(for route: Route) -> String {
        switch route {
        case .thread, .video:
            String(localized: "Reading a post", bundle: .module, comment: "Handoff title")
        case .profile, .handle:
            String(localized: "Looking at a profile", bundle: .module, comment: "Handoff title")
        case .hashtag(let name):
            String(localized: "Reading #\(name)", bundle: .module, comment: "Handoff title")
        default:
            String(localized: "Reading Aloha Social", bundle: .module, comment: "Handoff title")
        }
    }
}

/// Which account a Handoff or Spotlight item belongs to.
public struct AccountIdentity: Sendable, Hashable {
    /// `@name@server`, the same on every device signed into the account.
    public let handle: String
    public let host: String
    /// The account here, which means nothing on another device and does not
    /// travel.
    let id: UUID?

    public init(handle: String, host: String) {
        self.init(handle: handle, host: host, id: nil)
    }

    init(handle: String, host: String, id: UUID?) {
        self.handle = handle
        self.host = host
        self.id = id
    }

    init(session: AccountSession) {
        self.init(
            handle: session.snapshot.qualifiedHandle, host: session.snapshot.instanceHost,
            id: session.id)
    }
}

/// Only what a person chose is indexed: their bookmarks, their own posts, and
/// the people they follow — names and handles, never those people's posts.
/// And of the posts only public and unlisted ones: Spotlight shows its results
/// to whoever is looking at the screen, which a direct message or a
/// followers-only post was never written for.
/// Putting a stranger's posts into the device search index is not something
/// anybody consented to (docs/09 §12).
@MainActor
public enum SpotlightIndexer {
    private static let logger = Logger(subsystem: "social.aloha.app", category: "spotlight")

    /// The full rebuild — bookmarks, own posts, follows — is worth a few
    /// requests a few times a day, not on every activation. Bookmarks do not
    /// wait for it: they follow the store as they change
    /// (`observeChanges`).
    static let refreshInterval: TimeInterval = 6 * 60 * 60

    /// Every item of one account lives under this domain, so removing the
    /// account removes them all: Core Spotlight deletes a domain together with
    /// its subdomains.
    static func domain(for accountID: UUID) -> String {
        "social.aloha.app.\(accountID.uuidString)"
    }

    /// The identifier is the item's own deep link, so a tap resolves through
    /// `RouteResolver` like every other way into the app.
    static func identifier(statusID: String, accountID: UUID) -> String {
        "\(RouteResolver.scheme)://status/\(accountID.uuidString)/\(statusID)"
    }

    static func identifier(profileID: String, accountID: UUID) -> String {
        "\(RouteResolver.scheme)://profile/\(accountID.uuidString)/\(profileID)"
    }

    /// Rebuilds one account's index when it is older than a day.
    public static func refreshIfStale(_ session: AccountSession, now: Date = Date()) async {
        // The share extension loads the same environment as the app. Three
        // server requests and an index rebuild are the app's work, not
        // something to spend an extension's memory and seconds on.
        guard Bundle.main.bundleURL.pathExtension != "appex" else { return }
        observeChanges()
        await dropOutdatedIndex()
        let key = "aloha.spotlight.\(session.id.uuidString)"
        if let last = UserDefaults.standard.object(forKey: key) as? Date,
            now.timeIntervalSince(last) < refreshInterval
        {
            return
        }
        do {
            try await refresh(session)
            UserDefaults.standard.set(now, forKey: key)
            // The people followed have just been read; Siri learns their
            // names for "What's new from <person>" from the same list
            // (`PersonEntityQuery.suggestedEntities`).
            AlohaShortcuts.updateAppShortcutParameters()
        } catch {
            // The index is a convenience: a failure tries again next launch.
            logger.debug("index refresh failed: \(String(describing: error), privacy: .public)")
        }
    }

    static func refresh(_ session: AccountSession) async throws {
        let bookmarks = try await session.client.decode(
            LossyArray<Status>.self,
            from: Endpoint.timelines.timeline(.bookmarks, limit: 40)
        ).elements
        let ownPosts = try await session.client.decode(
            LossyArray<Status>.self,
            from: Endpoint.timelines.timeline(
                .account(
                    id: session.snapshot.serverAccountID, includeReplies: false,
                    onlyMedia: false),
                limit: 40)
        ).elements
        let following = try await session.client.decode(
            LossyArray<Account>.self,
            from: Endpoint.accounts.following(session.snapshot.serverAccountID, limit: 80)
        ).elements

        let domain = domain(for: session.id)
        let items = items(
            bookmarks: bookmarks, ownPosts: ownPosts, following: following, accountID: session.id)

        let index = CSSearchableIndex.default()
        // Replaced rather than added to, so an unbookmarked post or an
        // unfollowed account leaves the index on the next refresh.
        try await index.deleteSearchableItems(withDomainIdentifiers: [domain])
        try await index.indexSearchableItems(items)
    }

    static func items(
        bookmarks: [Status], ownPosts: [Status], following: [Account], accountID: UUID
    ) -> [CSSearchableItem] {
        let domain = domain(for: accountID)
        return bookmarks.filter(isIndexable).map {
            item(for: $0, accountID: accountID, domain: "\(domain).bookmarks")
        }
            + ownPosts.filter { $0.reblog == nil && isIndexable($0) }.map {
                item(for: $0, accountID: accountID, domain: "\(domain).posts")
            }
            + following.map { item(for: $0, accountID: accountID, domain: "\(domain).following") }
    }

    /// Public or unlisted. A visibility this build does not know is neither.
    nonisolated static func isIndexable(_ status: Status) -> Bool {
        switch status.displayed.visibility {
        case .public, .unlisted: true
        case .private, .direct, .unknownCase: false
        }
    }

    /// What the index holds, as a number: 2 leaves out private posts, which
    /// earlier builds put in.
    private static let indexVersion = 2
    private static let indexVersionKey = "aloha.spotlightVersion"
    private static var outdatedDrop: Task<Void, Never>?

    /// Empties, once, an index an earlier build wrote; each account's is then
    /// built again by its next refresh. At once and as a whole rather than
    /// with those refreshes: they need the server, and an account that is
    /// offline or signed out by it would keep its messages in Spotlight.
    static func dropOutdatedIndex() async {
        guard Bundle.main.bundleURL.pathExtension == "app",
            UserDefaults.standard.integer(forKey: indexVersionKey) < indexVersion
        else { return }
        // Shared, so a second account's drop cannot take what the first has
        // just indexed.
        let drop =
            outdatedDrop
            ?? Task {
                do {
                    try await CSSearchableIndex.default().deleteAllSearchableItems()
                    let defaults = UserDefaults.standard
                    for key in defaults.dictionaryRepresentation().keys
                    where key.hasPrefix("aloha.spotlight.") {
                        defaults.removeObject(forKey: key)
                    }
                    defaults.set(indexVersion, forKey: indexVersionKey)
                } catch {
                    logger.error(
                        "old index not dropped: \(String(describing: error), privacy: .public)")
                }
            }
        outdatedDrop = drop
        await drop.value
    }

    // MARK: - Following the store

    private static var observers: [any NSObjectProtocol] = []

    /// Installed once, by the first refresh in the app's process: from then
    /// on a bookmark made or taken back anywhere — a row, a thread, a
    /// notification action, an intent — reaches the index at once, because
    /// every one of them writes the post back through the store, which
    /// announces it (`TimelineStatusUpdate`). And each return to the app
    /// rebuilds what has gone stale, rather than only the first launch of
    /// the day.
    static func observeChanges() {
        guard observers.isEmpty else { return }
        let centre = NotificationCenter.default
        observers.append(
            centre.addObserver(
                forName: TimelineStatusUpdate.notification, object: nil, queue: .main
            ) { note in
                guard let update = note.object as? TimelineStatusUpdate else { return }
                MainActor.assumeIsolated { noteStatusUpdate(update) }
            })
        if let becameActive = appBecameActive {
            observers.append(
                centre.addObserver(forName: becameActive, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { refreshLiveSessions() }
                })
        }
    }

    private static var appBecameActive: Notification.Name? {
        #if canImport(UIKit)
            UIApplication.didBecomeActiveNotification
        #elseif canImport(AppKit)
            NSApplication.didBecomeActiveNotification
        #else
            nil
        #endif
    }

    private static func refreshLiveSessions() {
        guard let environment = IntentContext.live else { return }
        for session in environment.sessions where !session.needsReauthentication {
            Task(priority: .background) { await refreshIfStale(session) }
        }
    }

    /// A post bookmarked is indexed; one unbookmarked leaves — unless it is
    /// the person's own, which stays indexed as one of their posts.
    static func noteStatusUpdate(_ update: TimelineStatusUpdate) {
        guard
            let session = IntentContext.live?.sessions.first(where: { $0.id == update.accountID })
        else { return }
        let status = update.status
        if status.bookmarked, isIndexable(status) {
            Task { await index(bookmarks: [status], accountID: update.accountID) }
        } else if status.account.id != session.snapshot.serverAccountID || !isIndexable(status) {
            let identifier = identifier(statusID: status.id, accountID: update.accountID)
            Task {
                try? await CSSearchableIndex.default().deleteSearchableItems(
                    withIdentifiers: [identifier])
            }
        }
    }

    /// Adds bookmarks to the index without rebuilding the rest of it.
    public static func index(bookmarks: [Status], accountID: UUID) async {
        let domain = "\(domain(for: accountID)).bookmarks"
        let items = bookmarks.filter(isIndexable).map {
            item(for: $0, accountID: accountID, domain: domain)
        }
        try? await CSSearchableIndex.default().indexSearchableItems(items)
    }

    /// Removing an account clears its index entries immediately and completely
    /// — and only that account's.
    public static func removeEverything(for accountID: UUID) async {
        try? await CSSearchableIndex.default().deleteSearchableItems(
            withDomainIdentifiers: [domain(for: accountID)])
        UserDefaults.standard.removeObject(forKey: "aloha.spotlight.\(accountID.uuidString)")
    }

    private static func item(
        for status: Status, accountID: UUID, domain: String
    ) -> CSSearchableItem {
        let target = status.displayed
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = target.account.bestDisplayName
        // Spotlight shows what it indexes to whoever is looking at the
        // screen, with no warning in between: a post behind a content
        // warning is found by its warning, and one marked sensitive by its
        // author only — never by the words either covers.
        if !target.spoilerText.isEmpty {
            attributes.contentDescription = target.spoilerText
        } else if !target.sensitive {
            attributes.contentDescription = plain(target.content)
            attributes.keywords = target.tags.map(\.name)
        }
        let identifier = identifier(statusID: target.id, accountID: accountID)
        attributes.contentURL = URL(string: identifier)
        // The same post as Shortcuts and Siri know it (`PostEntity`), so a
        // Spotlight result can be handed to an intent as a post.
        attributes.associateAppEntity(PostEntity(status, accountID: accountID), priority: 0)
        return CSSearchableItem(
            uniqueIdentifier: identifier, domainIdentifier: domain, attributeSet: attributes)
    }

    private static func item(
        for account: Account, accountID: UUID, domain: String
    ) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .contact)
        attributes.title = account.bestDisplayName
        attributes.contentDescription = "@\(account.acct)"
        attributes.keywords = [account.acct, account.username]
        let identifier = identifier(profileID: account.id, accountID: accountID)
        attributes.contentURL = URL(string: identifier)
        return CSSearchableItem(
            uniqueIdentifier: identifier, domainIdentifier: domain, attributeSet: attributes)
    }

    private static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Where Handoff and Spotlight arrive, for both apps.
///
/// One modifier rather than a copy in each app's entry point, so the iPhone,
/// the iPad and the Mac cannot resume the same activity differently.
public struct ContinuityReceiver: ViewModifier {
    /// Passed in rather than read from the SwiftUI environment: the apps apply
    /// this outside the `.environment(_:)` that injects it.
    private let environment: AppEnvironment

    public init(environment: AppEnvironment) {
        self.environment = environment
    }

    public func body(content: Content) -> some View {
        content
            .onContinueUserActivity(Continuity.viewingStatus, perform: resume)
            .onContinueUserActivity(Continuity.viewingProfile, perform: resume)
            .onContinueUserActivity(Continuity.viewingTimeline, perform: resume)
            .onContinueUserActivity(Continuity.composing, perform: resumeComposing)
            .onContinueUserActivity(CSSearchableItemActionType, perform: resumeSearchItem)
    }

    private func resume(_ activity: NSUserActivity) {
        guard let route = Continuity.route(from: activity) else { return }
        // An activity from a build that did not name its account opens under
        // the active one, as it always did. One that names an account this
        // device does not have cannot open a post by its id at all.
        if let handle = Continuity.accountHandle(from: activity) {
            guard selectAccount(handle: handle) || !route.isServerSpecific else { return }
        }
        IntentNavigation.enqueue(route)
    }

    private func resumeComposing(_ activity: NSUserActivity) {
        _ = selectAccount(handle: Continuity.accountHandle(from: activity))
        NotificationCenter.default.post(
            name: RouteResolver.composeRequested, object: nil,
            userInfo: ["draft": Continuity.draft(from: activity) ?? ""])
    }

    private func resumeSearchItem(_ activity: NSUserActivity) {
        guard
            let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
            let url = URL(string: identifier),
            let destination = RouteResolver.destination(for: url)
        else { return }
        if let accountID = destination.accountID { environment.setActiveAccount(accountID) }
        IntentNavigation.enqueue(destination.route)
    }

    /// Switches to the account the activity was advertised under. Returns
    /// whether this device has that account at all.
    private func selectAccount(handle: String?) -> Bool {
        guard let handle else { return false }
        guard
            let session = environment.sessions.first(where: {
                $0.snapshot.qualifiedHandle.caseInsensitiveCompare(handle) == .orderedSame
            })
        else { return false }
        environment.setActiveAccount(session.id)
        return true
    }
}

/// Advertises a screen for Handoff.
struct ContinuityAdvertiser: ViewModifier {
    let route: Route
    let session: AccountSession

    func body(content: Content) -> some View {
        content.userActivity(Continuity.activityType(for: route)) { activity in
            Continuity.configure(
                activity, route: route, title: Continuity.title(for: route),
                account: AccountIdentity(session: session))
        }
    }
}

extension Route {
    /// Whether the route names something by one server's id, which another
    /// account — on another server — cannot open.
    var isServerSpecific: Bool {
        switch self {
        case .thread, .video, .profile, .conversation, .quotes, .followers, .following,
            .tagged, .place, .moderationReport, .collections(accountID: .some):
            true
        default: false
        }
    }
}
