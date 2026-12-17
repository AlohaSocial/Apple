// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import Foundation

/// What the Apple TV may put on screen (docs/09 §5).
public enum TVVideoRules {
    /// The video of a post the TV may show, or nil.
    ///
    /// A post marked sensitive, or behind a content warning, has none: the
    /// TV has no blur and no tap-to-reveal, a card or a preview plays the
    /// video big, and other people are in the room. The shelves, search,
    /// Shorts and the Top Shelf all ask here, so they cannot drift apart.
    public static func video(of status: Status) -> MediaAttachment? {
        let post = status.displayed
        guard !post.sensitive, post.spoilerText.isEmpty else { return nil }
        return post.mediaAttachments.first { $0.type == .video || $0.type == .gifv }
    }

    public static func isShowable(_ status: Status) -> Bool {
        video(of: status) != nil
    }
}

/// One row of videos on the TV: a shelf, Shorts, or the videos of a person
/// or a hashtag opened from search.
public enum TVFeedSource: Hashable, Sendable {
    case following
    case local
    case everywhere
    case trending
    case shorts
    case hashtag(String)
    case account(id: String)

    /// How many posts one request asks for. Shorts are narrowed on the
    /// device as well, so they ask for more.
    public var pageSize: Int {
        self == .shorts ? 40 : Endpoint.defaultLimit
    }

    /// `trends/statuses` ranks rather than orders by id: it pages with
    /// `offset`, and a `max_id` there would be ignored and serve page one
    /// again.
    var pagesByOffset: Bool { self == .trending }

    /// Whether a post belongs in this feed once it has arrived. The server's
    /// narrowing is a request a server may not know (`only_video` on stock
    /// Mastodon, `only_short` anywhere but Aloha Social), so the device
    /// checks again.
    public func keeps(_ status: Status) -> Bool {
        guard TVVideoRules.isShowable(status) else { return false }
        if self == .shorts { return ContentClassifier.classify(status) == .short }
        return true
    }

    /// The request for the first page, or for one anchored by `cursor`. A
    /// `Link` cursor is followed verbatim instead, and the end has no request.
    public func endpoint(for cursor: TVFeedCursor) -> Endpoint? {
        let anchor: PageAnchor
        var offset: Int?
        switch cursor {
        case .start: anchor = .cold
        case .olderThan(let id): anchor = .olderThan(id)
        case .offset(let value):
            anchor = .cold
            offset = value
        case .link, .end: return nil
        }
        let video = TimelineFilters(onlyVideo: true)
        var endpoint: Endpoint
        switch self {
        case .following:
            endpoint = .timelines.timeline(.home, filters: video, limit: pageSize, anchor: anchor)
        case .local:
            endpoint = .timelines.timeline(.local, filters: video, limit: pageSize, anchor: anchor)
        case .everywhere:
            endpoint = .timelines.timeline(
                .federated, filters: video, limit: pageSize, anchor: anchor)
        case .trending:
            endpoint = .timelines.timeline(
                .trending, filters: video, limit: pageSize, anchor: anchor)
        case .shorts:
            endpoint = .timelines.timeline(
                .federated, filters: TimelineFilters(onlyVideo: true, onlyShort: true),
                limit: pageSize, anchor: anchor)
        case .hashtag(let name):
            endpoint = .timelines.timeline(
                .hashtag(name: name), filters: video, limit: pageSize, anchor: anchor)
        case .account(let id):
            endpoint = .timelines.timeline(
                .profile(id: id, filter: ProfilePostFilter(mediaKind: .video)),
                limit: pageSize, anchor: anchor)
        }
        if let offset, offset > 0 {
            endpoint.query.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        return endpoint
    }
}

/// Where the next page of a feed starts.
public enum TVFeedCursor: Hashable, Sendable {
    case start
    /// The server's own `next` link, followed as it is so the narrowing it
    /// carries is kept (docs/02 §5).
    case link(URL)
    /// `max_id`, for a server that sends no `Link` header.
    case olderThan(String)
    /// `offset`, for trends.
    case offset(Int)
    case end

    /// The cursor after `page`, which was fetched from `self`.
    ///
    /// The header is trusted first. Without one, a page shorter than asked
    /// for is the last; a full one goes on from its oldest post, or by
    /// offset where the route ranks. A cursor that would ask for the same
    /// page again ends the feed instead of looping.
    public func next(
        afterPageOf rawCount: Int, requested limit: Int, lastID: String?, link: LinkHeader,
        pagesByOffset: Bool
    ) -> TVFeedCursor {
        if let next = link.next {
            return next == linkURL ? .end : .link(next)
        }
        if !link.isEmpty { return .end }
        guard rawCount > 0, rawCount >= limit else { return .end }
        if pagesByOffset {
            return .offset(currentOffset + rawCount)
        }
        guard let lastID, self != .olderThan(lastID) else { return .end }
        return .olderThan(lastID)
    }

    private var linkURL: URL? {
        if case .link(let url) = self { return url }
        return nil
    }

    private var currentOffset: Int {
        if case .offset(let value) = self { return value }
        return 0
    }
}

/// Why a feed could not load, as the TV says it.
public enum TVLoadFailure: Equatable, Sendable {
    /// 401: the token was revoked. Nothing on the TV works until the person
    /// signs in again, so the whole app says so, not each shelf.
    case signedOut
    /// Anything else: offline, a server error, an answer that did not parse.
    /// Worth a Try again.
    case failed

    /// Nil for a cancelled request: a shelf that scrolled away or a search
    /// that was typed over did not fail.
    public init?(_ error: any Error) {
        switch error {
        case is CancellationError: return nil
        case APIError.cancelled: return nil
        case APIError.transport(let urlError) where urlError.code == .cancelled: return nil
        case APIError.unauthorised: self = .signedOut
        default: self = .failed
        }
    }
}

/// Fetches pages of a feed.
public enum TVFeedLoader {
    public struct Page: Sendable {
        public var statuses: [Status]
        public var next: TVFeedCursor

        public init(statuses: [Status], next: TVFeedCursor) {
            self.statuses = statuses
            self.next = next
        }
    }

    /// The next page from `cursor`, narrowed to what the feed keeps.
    ///
    /// A page can come back with nothing the TV may show — every post on it
    /// sensitive, or not a short — and an empty page would look like the end
    /// of the shelf. So it goes on for up to `maxRequests` pages until it has
    /// something or the feed ends.
    public static func load(
        _ source: TVFeedSource, from cursor: TVFeedCursor, client: APIClient,
        maxRequests: Int = 3
    ) async throws -> Page {
        var cursor = cursor
        var kept: [Status] = []
        var requests = 0
        while kept.isEmpty, cursor != .end, requests < maxRequests {
            requests += 1
            let limit = source.pageSize
            let page: Paginated<LossyArray<Status>>
            if case .link(let url) = cursor {
                page = try await client.page(LossyArray<Status>.self, following: url, limit: limit)
            } else if let endpoint = source.endpoint(for: cursor) {
                page = try await client.page(LossyArray<Status>.self, from: endpoint, limit: limit)
            } else {
                break
            }
            let statuses = page.value.elements
            kept += statuses.filter(source.keeps)
            cursor = cursor.next(
                afterPageOf: max(page.rawCount, statuses.count), requested: limit,
                lastID: statuses.last?.id, link: page.link,
                pagesByOffset: source.pagesByOffset)
        }
        return Page(statuses: kept, next: cursor)
    }
}

/// What a feed has loaded so far, and where it goes on.
public struct TVFeedBuffer: Sendable, Equatable {
    public private(set) var items: [Status] = []
    public private(set) var cursor: TVFeedCursor = .start

    public init() {}

    public var hasMore: Bool { cursor != .end }

    /// Adds a page below what is there. A video boosted by two people is one
    /// card, keyed by the post it shows.
    public mutating func append(_ page: TVFeedLoader.Page) {
        var seen = Set(items.map(\.displayed.id))
        for status in page.statuses where seen.insert(status.displayed.id).inserted {
            items.append(status)
        }
        cursor = page.next
    }

    /// Replaces everything with a first page.
    public mutating func replace(with page: TVFeedLoader.Page) {
        self = TVFeedBuffer()
        append(page)
    }

    /// Whether the card for `id` is close enough to the end that the next
    /// page should load now, before focus reaches the last card.
    public func isNearEnd(_ id: String, within distance: Int = 5) -> Bool {
        guard hasMore, let index = items.firstIndex(where: { $0.displayed.id == id }) else {
            return false
        }
        return index >= items.count - distance
    }
}
