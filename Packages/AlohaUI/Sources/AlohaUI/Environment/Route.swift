// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

/// A typed, `Codable` destination — which makes state restoration, Handoff and
/// deep linking one mechanism rather than three (docs/01 §5).
public enum Route: Codable, Hashable, Sendable {
    case timeline(TimelineKey)
    case thread(statusID: String)
    case profile(accountID: String)
    case handle(String)
    case hashtag(String)
    case notifications
    case search(query: String?)
    case conversations
    case bookmarks
    case favourites
    case settings
    /// One group of Settings on iPhone, iPad and Vision Pro. A route, not a
    /// view pushed by itself, so a link on the group's page (Filtered words,
    /// Moderation) adds to the stack instead of replacing the page.
    case settingsGroup(SettingsGroup)
    case drafts
    /// Posts waiting for their time, which can be moved or cancelled.
    case scheduledPosts
    case explore
    case lists
    case filters
    case safety
    case notificationRequests
    case followRequests
    /// The notification policy screen (when the server supports it).
    case notificationPolicy
    /// One direct-message thread. Carries the conversation because Mastodon
    /// has no endpoint to fetch one by id.
    case conversation(Conversation)
    /// The watch page for a long-form video.
    case video(statusID: String)

    // Nextcloud Social surfaces the web app has and this app did not.
    /// For you's settings: the hashtags the server has learned you read, and
    /// the switches that govern the learning. The feed itself is the
    /// `.interests` scope of My Feed.
    case interests
    /// "On this day" memories and the weekly recap, with their settings.
    case memories
    /// Your own posts a moderator has not yet looked at.
    case heldPosts
    case starterPacks
    case starterPack(slug: String)
    /// Public posts from one place.
    case place(id: String)
    /// Your own archived posts: off your profile, not deleted.
    case archived
    case statistics
    case migration
    case authorizedApps
    case featuredTags
    case editProfile
    /// Video channels, the PeerTube notion.
    case channels
    /// Collections. `nil` is the viewer's own.
    case collections(accountID: String?)
    case followers(accountID: String)
    case following(accountID: String)
    /// Photos an account is tagged in.
    case tagged(accountID: String)
    /// Posts quoting a status.
    case quotes(statusID: String)

    // Aloha Social's own.
    /// The Bluesky feeds and lists the reader keeps.
    case blueskyFeeds
    /// One of them, as a timeline.
    case blueskyFeed(uri: String, name: String)
    /// The reader's own account on Bluesky.
    case blueskySettings
    /// A Bluesky starter pack, by its bsky.app address or `at://` URI.
    case blueskyStarterPack(address: String)
    /// Putting one post under a filter by name.
    case filterPost(statusID: String)
    /// The posts sharing one link — what a trending link opens.
    case linkTimeline(url: URL, title: String?)

    // Surfaces the web app has, or the server serves and nobody drew.
    /// "Your year": Mastodon's `#Wrapstodon`, which the web app has no page for.
    case annualReport
    /// What this server says about itself: activity, peers, published blocks.
    case serverInfo
    /// Deleting the Social account and keeping the Nextcloud one.
    case deleteAccount
    /// The moderator's hub. Every screen behind it 403s for anybody who is not
    /// an administrator of this Nextcloud, and says so.
    case moderation
    case moderationReports
    case moderationReport(id: String)
    case moderationAccounts
    case moderationTrends
    /// A thread its author wrote to themselves, unrolled into one article
    /// with everybody else's replies left out (`SelfThread`).
    case threadReader(statusID: String)
    /// The first run that helps a new account find people (docs/05 §11).
    case gettingStarted
}

/// A Route, and the account it has to be opened under when the entry point
/// named one.
public struct RouteDestination: Sendable, Hashable {
    public let accountID: UUID?
    public let route: Route

    public init(accountID: UUID?, route: Route) {
        self.accountID = accountID
        self.route = route
    }
}

/// The one place any entry point is parsed. Every scheme, universal link,
/// Handoff payload, intent and notification produces a `Route` and goes through
/// here, so they cannot behave differently (docs/09 §10).
public enum RouteResolver {
    public static let scheme = "alohasocial"

    /// Posted when `alohasocial://compose` is opened. The composer is a sheet
    /// from the shell rather than a navigation destination, so a deep link to
    /// it has to arrive as something the shell is watching for.
    public static let composeRequested = Notification.Name("alohasocial.compose.requested")

    /// Posted when `alohasocial://story` is opened — the Control Center
    /// "New short" control. The story composer is a sheet too.
    public static let storyComposerRequested = Notification.Name("alohasocial.story.requested")

    /// Posted when `alohasocial://story?camera=1` is opened — the "Short
    /// camera" control: the story composer with the full-screen camera
    /// already up, for a picture or a video taken now.
    public static let storyCameraRequested = Notification.Name("alohasocial.story.camera.requested")

    /// Something a link asks the shell to present rather than navigate to.
    public enum Presentation: Equatable, Sendable {
        case composer
        case storyComposer
        /// The story composer, opened on its camera.
        case storyCamera

        /// The notification the shell watches for this presentation.
        public var notification: Notification.Name {
            switch self {
            case .composer: RouteResolver.composeRequested
            case .storyComposer: RouteResolver.storyComposerRequested
            case .storyCamera: RouteResolver.storyCameraRequested
            }
        }
    }

    /// The sheet the URL asks for, or nil when it names a destination (or
    /// nothing at all).
    public static func presentation(for url: URL) -> Presentation? {
        guard url.scheme == scheme else { return nil }
        switch url.host() {
        case "compose": return .composer
        case "story":
            let camera = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "camera" }?.value
            return camera == "1" ? .storyCamera : .storyComposer
        default: return nil
        }
    }

    /// Returns the Route the URL names, or nil where the URL asks for
    /// something that is not a destination — the sign-in callback, and the
    /// compose and story requests.
    public static func route(for url: URL) -> Route? {
        destination(for: url)?.route
    }

    /// The Route a URL names, and the account it belongs to when the URL says.
    ///
    /// `alohasocial://status/<account>/<id>` and `…/profile/<account>/<id>`
    /// carry the local account's UUID, because a post id is one server's id:
    /// opened under another account it is somebody else's post, or nothing.
    /// The widgets write `0` where they do not know, which is no account.
    public static func destination(for url: URL) -> RouteDestination? {
        guard let route = parse(url) else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }
        var accountID: UUID?
        switch url.host() {
        case "status", "profile":
            if components.count >= 2 { accountID = UUID(uuidString: components[0]) }
        case let host? where accountScopedHosts.contains(host):
            accountID = components.first.flatMap(UUID.init(uuidString:))
        default: break
        }
        return RouteDestination(accountID: accountID, route: route)
    }

    /// The screens a widget opens for the account it is set to, as
    /// `alohasocial://<host>/<account UUID>`; without the UUID, the active
    /// account's.
    static let accountScopedHosts: Set<String> = [
        "notifications", "conversations", "scheduled", "drafts", "follow-requests",
        "notification-requests", "statistics", "reports", "explore", "year",
    ]

    private static func parse(_ url: URL) -> Route? {
        guard url.scheme == scheme else { return nil }
        let components = url.pathComponents.filter { $0 != "/" }

        switch url.host() {
        case "timeline":
            guard let modeName = components.first, let mode = FeedMode(rawValue: modeName)
            else { return .timeline(.home()) }
            let source: TimelineSource
            switch components.dropFirst().first {
            case "local": source = .local
            case "federated": source = .federated
            // The web app's path for For you (`/timeline/interests`).
            case "interests": source = .interests
            default: source = .home
            }
            return .timeline(TimelineKey(mode: mode, source: source))

        case "status":
            guard let id = components.last else { return nil }
            return .thread(statusID: id)

        case "profile":
            guard let id = components.last else { return nil }
            return .profile(accountID: id)

        case "tag":
            guard let name = components.first else { return nil }
            return .hashtag(name)

        case "search":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "q" }?.value
            return .search(query: query)

        case "moderation": return .moderation
        case "year": return .annualReport
        case "notifications": return .notifications
        case "bookmarks": return .bookmarks
        case "favourites": return .favourites
        case "settings": return .settings
        case "explore": return .explore
        case "lists": return .lists
        case "memories": return .memories
        case "conversations": return .conversations
        case "scheduled": return .scheduledPosts
        case "drafts": return .drafts
        case "follow-requests": return .followRequests
        case "notification-requests": return .notificationRequests
        case "statistics": return .statistics
        case "reports": return .moderationReports
        // "compose" opens the composer rather than any of the Routes: the
        // composer is presented as a sheet from the shell, not pushed onto a
        // navigation stack, so there is no destination to name. Sending the
        // person to Drafts — which is what this used to do — meant a widget
        // button labelled "New post" landed them in a list of things they had
        // not written yet (docs/09 §8).
        case "compose", "story": return nil
        default: return nil
        }
    }

    /// Whether a web link looks like a fediverse post or profile, and so is
    /// worth asking the **active account's** server about before it goes to
    /// the browser. Resolved there, a post opens with that reader's
    /// relationship state and working action buttons — the single most
    /// valuable link behaviour in a client of this kind (docs/09 §10).
    ///
    /// A guess from the address alone, and a cautious one: every candidate
    /// costs the reader a moment of waiting for the server, so a path has to
    /// have the shape of one of the fediverse's own, and the big sites that
    /// borrow those shapes (`youtube.com/@channel`, `medium.com/@writer`,
    /// `instagram.com/p/…`) are not asked about.
    nonisolated public static func isFediverseCandidate(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            let host = url.host()?.lowercased(), !host.isEmpty,
            !notFediverseHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return false }
        let path = fediversePath(url)
        guard let first = path.first, let last = path.last else { return false }
        if !last.hasPrefix("@"), let dot = last.lastIndex(of: "."),
            pageExtensions.contains(last[last.index(after: dot)...].lowercased())
        {
            return false
        }
        switch first {
        // Mastodon, Nextcloud Social, Misskey, Akkoma: `/@alice`,
        // `/@alice/109…`, `/@alice@elsewhere.example`.
        case _ where first.hasPrefix("@"): return first.count > 1 && path.count <= 2
        // ActivityPub ids: `/users/alice`, `/users/alice/statuses/109…`.
        case "users": return path.count == 2 || (path.count == 4 && path[2] == "statuses")
        // Pleroma and Akkoma (`/notice/…`, `/objects/…`), Misskey (`/notes/…`),
        // PeerTube's short video links (`/w/…`).
        case "notice", "objects", "notes", "w": return path.count == 2
        // Pixelfed: `/p/alice/123`.
        case "p": return path.count == 3
        // PeerTube: `/videos/watch/<uuid>`.
        case "videos": return path.count == 3 && path[1] == "watch"
        default: return false
        }
    }

    /// The path of a link with the prefix Nextcloud Social's pages carry
    /// removed — `/index.php/apps/social/@alice` without the rewrite rules,
    /// `/apps/social/@alice` with them — so it reads like everybody else's.
    nonisolated static func fediversePath(_ url: URL) -> [String] {
        var path = url.pathComponents.filter { $0 != "/" }[...]
        if path.first == "index.php" { path = path.dropFirst() }
        if path.starts(with: ["apps", "social"]) { path = path.dropFirst(2) }
        return Array(path)
    }

    /// Sites whose paths look like the fediverse's and are not part of it.
    nonisolated static let notFediverseHosts: Set<String> = [
        "youtube.com", "youtu.be", "medium.com", "tiktok.com", "instagram.com",
        "twitter.com", "x.com", "facebook.com", "substack.com", "github.com",
        "linkedin.com", "reddit.com", "vimeo.com", "soundcloud.com", "apple.com",
    ]

    /// A last path segment ending in one of these is a file or a page, not
    /// a post.
    nonisolated static let pageExtensions: Set<String> = [
        "html", "htm", "php", "asp", "aspx", "pdf", "jpg", "jpeg", "png", "gif", "webp",
        "svg", "mp4", "mov", "mp3", "m4a", "zip", "txt", "json", "xml", "rss",
    ]
}

extension Notification.Name {
    /// Posted by Handoff continuation in the app target and observed by the
    /// shell. Declared here so both sides name the same thing.
    public static let alohaOpenRoute = Notification.Name("aloha.openRoute")

    /// Posted when something outside the main window asks for the sign-in
    /// screen — the Settings scene's "Add account" row. The shell owns the
    /// sign-in sheet, so it is the one watching for this.
    public static let alohaAddAccount = Notification.Name("aloha.addAccount")
}
