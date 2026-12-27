// SPDX-License-Identifier: MIT

// Debug builds only: the tests, previews and the screen tours (MockMode)
// use it, and a release build has no reason to carry three thousand lines
// of fake server.
#if DEBUG
    import AlohaModels
    import CoreGraphics
    import Foundation
    import ImageIO
    import UniformTypeIdentifiers

    /// A server that answers without a network, in any of the shapes the app has to
    /// cope with (docs/12 §2).
    ///
    /// Shipped in the library rather than the test target so the app's own debug
    /// builds and previews can use it too.
    public actor MockAPIServer: HTTPTransport {
        public enum Configuration: Sendable, Hashable {
            /// Routes at the domain root — PR #2250's rewrite rules applied.
            case nextcloudSocialWithRewrite
            /// Routes only under `/index.php/apps/social/`. **The most important
            /// configuration in the suite**: it is the difference between the app
            /// working for a self-hoster and not.
            case nextcloudSocialWithoutRewrite
            /// Stock Mastodon 4.3: streaming and Web Push advertised, none of the
            /// Nextcloud extensions present.
            case mastodon43
            /// Answers the Mastodon core and 404s every extension route.
            case coreOnly
            /// Answers 429 to everything.
            case rateLimited
            /// Signs in, then refuses every timeline. What a reader sees when the
            /// server is up but unwell.
            case timelinesUnavailable
            /// Serves a timeline whose third entry is malformed.
            case malformedEntities
            /// Mastodon before 4.3, GoToSocial, Akkoma and Pleroma: the core
            /// API without `notifications/unread_count`, v1 or v2. The badge
            /// has to be counted from the notifications marker instead
            /// (docs/02 §7).
            case withoutUnreadCount
        }

        public let configuration: Configuration
        public let host: String
        /// `https` except in the one tour that needs a real socket for video:
        /// AVFoundation cannot use the in-process transport, so that tour signs
        /// in to a loopback origin whose scheme is plain HTTP.
        public let scheme: String
        private(set) public var requestLog: [(method: String, path: String)] = []
        var statusFixtures: [[String: Any]]

        /// Situations a tour can ask the server to be in, beyond its shape.
        public struct Scenario: OptionSet, Sendable, Hashable {
            public let rawValue: Int
            public init(rawValue: Int) { self.rawValue = rawValue }

            /// The signed-in account follows nobody yet, so the getting
            /// started flow offers itself (docs/05 §11).
            public static let newAccount = Scenario(rawValue: 1 << 0)
            /// The reader has been away: the home marker sits well down the
            /// timeline and a dozen activities wait above the notifications
            /// marker, so "Catch me up" is offered (docs/10 §5).
            public static let awayForAWhile = Scenario(rawValue: 1 << 1)
        }

        public let scenario: Scenario
        /// The home marker where a scenario sets one. Without a scenario the
        /// server keeps none, as before, so no tour finds a divider it did
        /// not ask for.
        private var homeMarker: String?
        /// How many activities the notification routes list.
        private let activityCount: Int

        public init(
            configuration: Configuration,
            host: String = "cloud.example.test",
            scheme: String = "https",
            statusCount: Int = 20,
            scenario: Scenario = []
        ) {
            self.configuration = configuration
            self.host = host
            self.scheme = scheme
            self.scenario = scenario
            // With the host, not without: a fixture that carries the default
            // domain points every media URL at a name that does not resolve.
            self.statusFixtures = (0..<statusCount).map { Fixtures.status(index: $0, host: host) }
            if scenario.contains(.awayForAWhile) {
                // Twenty-four posts above the marker, eleven activities above
                // theirs (`Fixtures.status` counts ids down from 1000, the
                // activities from 9000).
                let unread = min(24, max(0, statusCount - 1))
                homeMarker = String(1000 - unread)
                activityCount = 12
                notificationsMarker = String(9000 - 11)
                // The fixtures are mostly the signed-in account's own posts,
                // which nobody needs caught up on; while away, other people
                // wrote them.
                let people = ["carol", "dave", "erin"]
                for index in 0..<unread
                where (statusFixtures[index]["account"] as? [String: Any])?["id"] as? String == "1"
                {
                    let name = people[index % people.count]
                    statusFixtures[index]["account"] = Fixtures.account(
                        id: String(3 + index % people.count), username: name, host: host)
                }
            } else {
                activityCount = 3
            }
        }

        public var loggedPaths: [String] { requestLog.map(\.path) }

        /// Posts that arrived while the reader was away: `count` new ones
        /// above the newest, numbered upwards as a server numbers them.
        public func publishPosts(_ count: Int) {
            guard count > 0 else { return }
            let newest = statusFixtures.compactMap { Int($0["id"] as? String ?? "") }.max() ?? 0
            let posts = (1...count).reversed().map { offset -> [String: Any] in
                // A plain post by Alice: no media, poll, card or boost.
                var post = Fixtures.status(index: 11, host: host)
                let id = String(newest + offset)
                post["id"] = id
                post["uri"] = "https://\(host)/statuses/\(id)"
                post["url"] = "https://\(host)/@alice/\(id)"
                post["content"] = "<p>New post \(id).</p>"
                // Fixture 11 is the quote post; these generated posts are
                // plain and must not inherit a quote the server never saw.
                post["quote_id"] = NSNull()
                return post
            }
            statusFixtures.insert(contentsOf: posts, at: 0)
        }

        /// Where this configuration actually serves the Mastodon API.
        public var apiPrefix: String {
            switch configuration {
            case .nextcloudSocialWithoutRewrite: "/index.php/apps/social/"
            default: "/"
            }
        }

        private var isNextcloud: Bool {
            configuration == .nextcloudSocialWithRewrite
                || configuration == .nextcloudSocialWithoutRewrite
        }

        // MARK: - Transport

        /// The token the second seeded account signs in with. Each account
        /// has its own, as on a real server, so `verify_credentials` can say
        /// which of them is asking.
        public static let secondAccountToken = "mock-access-token-bob"
        /// Whether the mock shows the numbers (its counts setting starts with
        /// `hide: false`). The real server and the app both hide them until
        /// asked, but the screen tours photograph rows with their numbers on;
        /// the mock's seeded accounts start from this too (`MockMode`).
        public static let showsCountsByDefault = true

        public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard let url = request.url else { throw APIError.invalidResponse }

            // A request aimed at some other host does not reach this server at all.
            // Answering it anyway would let a discovery bug pass unnoticed. The
            // configured host may carry a port (`localhost:8123`, for the tour
            // whose media needs a real socket); `URL.host()` never does.
            let hostname = host.split(separator: ":").first.map(String.init) ?? host
            guard url.host()?.lowercased() == hostname.lowercased() else {
                throw APIError.transport(URLError(.cannotFindHost))
            }

            let method = request.httpMethod ?? "GET"
            requestLog.append((method, url.path()))

            if configuration == .rateLimited {
                return respond(url: url, status: 429, body: #"{"error":"Too many requests"}"#)
            }

            // NodeInfo and WebFinger are served at the true domain root whatever the
            // rewrite state — which is exactly what makes nodeinfo usable as the
            // cross-check in API base discovery.
            // Avatars, thumbnails and card images. Without these the tours never
            // exercise ImageLoader, its disk cache or the decode path, and every
            // screenshot shows a monogram or a blurhash.
            if let image = Self.imageResponse(for: url) {
                return respond(
                    url: url, status: 200, data: image,
                    headers: [
                        "Content-Type": "image/png"
                    ])
            }

            if url.path().hasPrefix("/.well-known/nodeinfo") {
                return respond(
                    url: url, status: 200, json: Fixtures.nodeInfo(nextcloud: isNextcloud))
            }

            guard let route = route(for: url) else {
                return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
            }
            // With one answer for every token, the profile refresh rewrote the
            // second account as Alice, and the switcher offered her twice.
            if route == "api/v1/accounts/verify_credentials",
                request.value(forHTTPHeaderField: "Authorization")
                    == "Bearer \(Self.secondAccountToken)"
            {
                return respond(
                    url: url, status: 200,
                    json: Fixtures.account(id: "2", username: "bob", host: host))
            }
            return try answer(route: route, url: url, method: method, body: request.httpBody)
        }

        /// A plausible picture for any media-looking path, coloured by the path so
        /// two attachments never look like the same file.
        static func imageResponse(for url: URL) -> Data? {
            let path = url.path()
            let isImage =
                path.hasSuffix(".png") || path.hasSuffix(".jpg")
                || path.hasPrefix("/avatars/") || path.hasPrefix("/headers/")
            guard isImage else { return nil }

            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in path.utf8 {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01b3
            }
            let hue = Double(hash % 360) / 360
            let isAvatar = path.hasPrefix("/avatars/")
            let size = isAvatar ? 96 : 480
            let height = path.contains("_small") || isAvatar ? size : Int(Double(size) * 0.66)

            guard
                let context = CGContext(
                    data: nil, width: size, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }

            let top = colour(hue: hue, brightness: 0.85)
            let bottom = colour(
                hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), brightness: 0.45)
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top, bottom] as CFArray,
                locations: [0, 1])
            {
                context.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: size, y: height), options: [])
            }
            guard let image = context.makeImage() else { return nil }

            let data = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    data, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }

        private static func colour(hue: Double, brightness: Double) -> CGColor {
            // A small HSB-to-RGB, so the mock needs no UI framework.
            let sector = hue * 6
            let index = Int(sector) % 6
            let fraction = sector - Double(Int(sector))
            let saturation = 0.55
            let p = brightness * (1 - saturation)
            let q = brightness * (1 - saturation * fraction)
            let t = brightness * (1 - saturation * (1 - fraction))
            let rgb: (Double, Double, Double)
            switch index {
            case 0: rgb = (brightness, t, p)
            case 1: rgb = (q, brightness, p)
            case 2: rgb = (p, brightness, t)
            case 3: rgb = (p, q, brightness)
            case 4: rgb = (t, p, brightness)
            default: rgb = (brightness, p, q)
            }
            return CGColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        }

        /// Snowflake order: a longer id is newer, and equal lengths compare as
        /// text — the same rule as the client's (`SupportStore.isNewer`).
        static func isNewer(_ candidate: String, than current: String) -> Bool {
            if candidate.count != current.count { return candidate.count > current.count }
            return candidate > current
        }

        func formFields(_ body: Data?) -> [String: String] {
            guard let body, let text = String(data: body, encoding: .utf8) else { return [:] }
            if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                return object.compactMapValues { $0 as? String }
            }
            var fields: [String: String] = [:]
            for pair in text.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard let key = parts.first?.removingPercentEncoding else { continue }
                fields[key] =
                    (parts.count > 1 ? parts[1] : "")
                    .replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            }
            return fields
        }

        private var nextStatusID = 2000
        /// The notifications marker, as the last `POST api/v1/markers` left
        /// it. Like the server's, it never moves backwards.
        private var notificationsMarker: String?
        /// Posts sent with a time, which `GET api/v1/scheduled_statuses` lists.
        private var scheduledFixtures: [[String: Any]] = []

        /// A post sent with a `scheduled_at`, answered as Mastodon answers it:
        /// a time still to come is not a post yet but a scheduled one — an id,
        /// the time and the parameters, with no account and no content
        /// (`REST::ScheduledStatusSerializer`) — and one less than five
        /// minutes out is refused (`ScheduledStatusValidator`). A time already
        /// past is posted at once, so that answer is the caller's: nil.
        ///
        /// Answering with a status here let the composer read a scheduled post
        /// as a status, which no real server ever sends.
        private func scheduledPost(
            _ fields: [String: String], url: URL
        ) -> (Data, HTTPURLResponse)? {
            guard let raw = fields["scheduled_at"], !raw.isEmpty,
                let date = DateParsing.parse(raw), date > Date()
            else { return nil }
            guard date >= Date().addingTimeInterval(5 * 60) else {
                return respond(
                    url: url, status: 422,
                    body:
                        #"{"error":"Validation failed: Scheduled at The scheduled date must be in the future"}"#
                )
            }
            nextStatusID += 1
            let reply = fields["in_reply_to_id"].flatMap { $0.isEmpty ? nil : $0 }
            let params: [String: Any] = [
                "text": fields["status"] ?? "",
                "visibility": fields["visibility"] ?? "public",
                "spoiler_text": fields["spoiler_text"].map { $0 as Any } ?? NSNull(),
                "sensitive": fields["sensitive"] == "true",
                "language": fields["language"].map { $0 as Any } ?? NSNull(),
                "in_reply_to_id": reply.map { $0 as Any } ?? NSNull(),
                "media_ids": NSNull(),
                "poll": NSNull(),
                "scheduled_at": NSNull(),
                "application_id": 1,
                "idempotency": NSNull(),
                "with_rate_limit": false,
            ]
            let scheduled: [String: Any] = [
                "id": String(nextStatusID),
                "scheduled_at": DateParsing.format(date),
                "params": params,
                "media_attachments": [] as [Any],
            ]
            scheduledFixtures.append(scheduled)
            return respond(url: url, status: 200, json: scheduled)
        }

        /// Strips the prefix this configuration serves under. A request to the root
        /// on a no-rewrite server finds nothing, which is the whole point.
        private func route(for url: URL) -> String? {
            let path = url.path()
            // OCS lives at the Nextcloud root whatever prefix the Social API is
            // served under, so it is matched before the prefix is stripped.
            if path.hasSuffix("/ocs/v2.php/cloud/capabilities") { return "ocs/capabilities" }
            guard path.hasPrefix(apiPrefix) else { return nil }
            var route = String(path.dropFirst(apiPrefix.count))
            if route.hasPrefix("/") { route.removeFirst() }
            return route
        }

        private func answer(
            route: String, url: URL, method: String, body: Data?
        ) throws -> (Data, HTTPURLResponse) {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

            if let answered = serverFeaturesMock(
                route: route, url: url, method: method, query: query, body: body)
            {
                return answered
            }

            switch route {
            // MARK: Posting

            case "api/v1/statuses" where method == "POST":
                let fields = formFields(body)
                if let scheduled = scheduledPost(fields, url: url) { return scheduled }
                var status = Fixtures.status(index: 0, host: host)
                nextStatusID += 1
                status["id"] = String(nextStatusID)
                status["content"] = "<p>\(fields["status"] ?? "")</p>"
                status["spoiler_text"] = fields["spoiler_text"] ?? ""
                status["visibility"] = fields["visibility"] ?? "public"
                status["sensitive"] = false
                status["media_attachments"] = []
                status["favourites_count"] = 0
                status["reblogs_count"] = 0
                status["replies_count"] = 0
                status["account"] = Fixtures.account(id: "1", username: "alice", host: host)
                status["created_at"] = ISO8601DateFormatter().string(from: Date())
                if let reply = fields["in_reply_to_id"], !reply.isEmpty {
                    status["in_reply_to_id"] = reply
                    status["in_reply_to_account_id"] = "1"
                }
                statusFixtures.insert(status, at: 0)
                return respond(url: url, status: 200, json: status)

            // MARK: Discovery

            case "api/v2/search":
                let q = (query.first { $0.name == "q" }?.value ?? "").lowercased()
                let accounts = [("1", "alice"), ("2", "bob")]
                    .filter { q.isEmpty || $0.1.contains(q) }
                    .map { Fixtures.account(id: $0.0, username: $0.1, host: host) }
                // A post's own address finds it too, the way `resolve=true`
                // looks a post up from another account's server.
                let byAddress = statusFixtures.filter { status in
                    [status["uri"], status["url"]].contains { ($0 as? String)?.lowercased() == q }
                }
                let statuses =
                    byAddress.isEmpty
                    ? Array(
                        statusFixtures.prefix(6).filter {
                            (($0["content"] as? String) ?? "").lowercased().contains(q)
                        }) : Array(byAddress.prefix(1))
                let tags = ["nextcloud", "fediverse", "photography"].filter { $0.contains(q) }
                var json: [String: Any] = [
                    "accounts": accounts, "statuses": Array(statuses),
                    "hashtags": tags.map { Fixtures.tag($0, host: host) },
                ]
                // Narrowed to one kind, the server pages it with `offset` and
                // `limit` and leaves the other two empty, as Mastodon does.
                if let type = query.first(where: { $0.name == "type" })?.value {
                    let offset = Int(query.first { $0.name == "offset" }?.value ?? "") ?? 0
                    let limit = Int(query.first { $0.name == "limit" }?.value ?? "") ?? 20
                    for key in ["accounts", "statuses", "hashtags"] {
                        let all = json[key] as? [Any] ?? []
                        json[key] = key == type ? Array(all.dropFirst(offset).prefix(limit)) : []
                    }
                }
                return respond(url: url, status: 200, json: json)

            case "api/v1/trends/tags":
                return respond(
                    url: url, status: 200,
                    json: ["nextcloud", "fediverse", "photography", "opensource"]
                        .map { Fixtures.tag($0, host: host) })

            case "api/v1/trends/links":
                return respond(url: url, status: 200, json: [Fixtures.card(host: host)])

            case "api/v1/trends/statuses":
                return respond(url: url, status: 200, json: Array(statusFixtures.prefix(5)))

            case "api/v2/suggestions":
                return respond(
                    url: url, status: 200,
                    json: [
                        [
                            "source": "staff", "sources": ["featured"],
                            "account": Fixtures.account(id: "2", username: "bob", host: host),
                        ]
                    ])

            case let route where route.hasPrefix("api/v1/tags/"):
                let name = String(
                    route.dropFirst("api/v1/tags/".count).split(separator: "/").first ?? "")
                return respond(
                    url: url, status: 200,
                    json: Fixtures.tag(name, host: host, following: route.hasSuffix("/follow")))

            // MARK: Lists, conversations, saved

            case "api/v1/lists":
                if method == "POST" {
                    let title = formFields(body)["title"] ?? "Untitled"
                    return respond(
                        url: url, status: 200,
                        json: [
                            "id": "9", "title": title, "replies_policy": "list", "exclusive": false,
                        ])
                }
                return respond(
                    url: url, status: 200,
                    json: [
                        [
                            "id": "1", "title": "Colleagues", "replies_policy": "list",
                            "exclusive": false,
                        ],
                        [
                            "id": "2", "title": "Photographers", "replies_policy": "followed",
                            "exclusive": true,
                        ],
                    ])

            case let route where route.hasPrefix("api/v1/lists/"):
                if route.hasSuffix("/accounts") {
                    return respond(
                        url: url, status: 200,
                        json: [Fixtures.account(id: "2", username: "bob", host: host)])
                }
                return respond(
                    url: url, status: 200,
                    json: [
                        "id": "1", "title": "Colleagues", "replies_policy": "list",
                        "exclusive": false,
                    ])

            case "api/v1/followed_tags":
                return respond(
                    url: url, status: 200,
                    json: [Fixtures.tag("nextcloud", host: host, following: true)])

            case "api/v1/conversations":
                return respond(
                    url: url, status: 200,
                    json: [
                        [
                            "id": "c1", "unread": true,
                            "accounts": [Fixtures.account(id: "2", username: "bob", host: host)],
                            "last_status": statusFixtures[2],
                        ]
                    ])

            case "api/v1/bookmarks", "api/v1/favourites", "api/v1/favourites/":
                return respond(url: url, status: 200, json: Array(statusFixtures.prefix(4)))

            case "api/v1/scheduled_statuses":
                return respond(url: url, status: 200, json: scheduledFixtures)

            case "api/v1/custom_emojis", "api/v1/announcements",
                "api/v1/blocks", "api/v1/mutes", "api/v1/domain_blocks",
                "api/v1/notifications/requests":
                return respond(url: url, status: 200, body: "[]")

            case "api/v1/markers":
                let fields = method == "POST" ? formFields(body) : [:]
                if let id = fields["notifications[last_read_id]"] {
                    if notificationsMarker.map({ Self.isNewer(id, than: $0) }) ?? true {
                        notificationsMarker = id
                    }
                }
                if let id = fields["home[last_read_id]"], let current = homeMarker,
                    Self.isNewer(id, than: current)
                {
                    homeMarker = id
                }
                var markers: [String: Any] = [:]
                for (timeline, marker) in [
                    ("notifications", notificationsMarker), ("home", homeMarker),
                ] {
                    guard let marker else { continue }
                    markers[timeline] = [
                        "last_read_id": marker, "version": 1,
                        "updated_at": "2026-09-20T12:00:00.000Z",
                    ]
                }
                return respond(url: url, status: 200, json: markers)

            case let route where route.hasPrefix("api/v1/polls/"):
                var poll = Fixtures.poll()
                poll["voted"] = true
                poll["own_votes"] = [0]
                return respond(url: url, status: 200, json: poll)

            case "api/v2/instance":
                return respond(
                    url: url, status: 200,
                    json: Fixtures.instanceV2(
                        host: host, nextcloud: isNextcloud))

            case "api/v1/instance", "api/v1/instance/":
                return respond(
                    url: url, status: 200,
                    json: Fixtures.instanceV1(
                        host: host, nextcloud: isNextcloud))

            case ".well-known/oauth-authorization-server":
                let base = "https://\(host)\(apiPrefix)"
                return respond(
                    url: url, status: 200,
                    json: [
                        "authorization_endpoint": base + "oauth/authorize",
                        "token_endpoint": base + "oauth/token",
                        "revocation_endpoint": base + "oauth/revoke",
                        "code_challenge_methods_supported": ["S256"],
                    ])

            case "api/v1/apps":
                return respond(
                    url: url, status: 200,
                    json: [
                        "id": "1",
                        "name": "Aloha Social",
                        "client_id": "mock-client-id",
                        "client_secret": "mock-client-secret",
                        "redirect_uri": OAuthService.redirectURI,
                        // Always present and always empty on Nextcloud Social.
                        "vapid_key": isNextcloud ? "" : "BNcTestVapidKey",
                    ])

            case "oauth/token":
                return respond(
                    url: url, status: 200,
                    json: [
                        "access_token": "mock-access-token",
                        "token_type": "Bearer",
                        "scope": OAuthService.scopes,
                        "created_at": 1_758_326_400,
                    ])

            case "oauth/revoke":
                return respond(url: url, status: 200, body: "{}")

            case "api/v1/accounts/verify_credentials":
                var account = Fixtures.account(id: "1", username: "alice", host: host)
                if scenario.contains(.newAccount) { account["following_count"] = 0 }
                return respond(url: url, status: 200, json: account)

            case "api/v1/apps/verify_credentials":
                return respond(
                    url: url, status: 200,
                    json: [
                        "name": "Aloha Social", "website": OAuthService.website, "vapid_key": "",
                    ])

            case "api/v1/preferences":
                var preferences: [String: Any] = [
                    "posting:default:visibility": "public",
                    "posting:default:sensitive": false,
                    "posting:default:language": "en",
                    "reading:expand:media": "default",
                    "reading:expand:spoilers": false,
                    "reading:learn": learnsFromReading,
                ]
                // Aloha Social's own key; a Mastodon has no such thing.
                if configuration == .nextcloudSocialWithRewrite
                    || configuration == .nextcloudSocialWithoutRewrite
                {
                    preferences["wellbeing:break_reminder_minutes"] = mockBreakReminderMinutes
                }
                return respond(url: url, status: 200, json: preferences)

            // MARK: Timelines

            case let route where route.hasPrefix("api/v1/timelines/"):
                if configuration == .timelinesUnavailable {
                    return respond(url: url, status: 429, body: #"{"error":"Too many requests"}"#)
                }
                // Aloha Social's link and Bluesky timelines are not `{timeline}`s.
                if let answered = socialMock(
                    route: route, url: url, method: method, query: query, body: body)
                {
                    return answered
                }
                return try timeline(url: url, route: route, query: query)

            // MARK: Extension routes

            case "api/v1/videos/continue", "api/v1/stories/carousel", "api/v1/collections":
                guard isNextcloud else {
                    return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
                }
                return respond(url: url, status: 200, body: "[]")

            case "api/v1/media/from-file":
                guard isNextcloud else {
                    return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
                }
                return respond(url: url, status: 405, body: #"{"error":"Method not allowed"}"#)

            case "api/v2/notifications", "api/v2/notifications/policy", "api/v2/filters":
                if configuration == .coreOnly {
                    return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
                }
                if route == "api/v2/notifications" {
                    return respond(
                        url: url, status: 200,
                        json: Fixtures.groupedNotifications(
                            statuses: Array(statusFixtures.prefix(activityCount)), host: host))
                }
                let body = route == "api/v2/filters" ? "[]" : #"{"for_not_following":"accept"}"#
                return respond(url: url, status: 200, body: body)

            case "api/v1/notifications":
                // `min_id` and `since_id` both mean "newer than this", which
                // is how the badge is counted where `unread_count` is missing.
                let newerThan = query.first { $0.name == "min_id" || $0.name == "since_id" }?.value
                let page = Fixtures.flatNotifications(
                    statuses: Array(statusFixtures.prefix(activityCount)), host: host
                ).filter { notification in
                    guard let newerThan, let id = notification["id"] as? String else {
                        return true
                    }
                    return Self.isNewer(id, than: newerThan)
                }
                return respond(url: url, status: 200, json: page)

            case "api/v1/notifications/unread_count", "api/v2/notifications/unread_count":
                if configuration == .withoutUnreadCount {
                    return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
                }
                return respond(url: url, status: 200, body: #"{"count":3}"#)

            case "api/v1/accounts/relationships":
                let ids = query.filter { $0.name == "id[]" || $0.name == "id" }.compactMap(\.value)
                return respond(
                    url: url, status: 200, json: ids.map { Fixtures.relationship(id: $0) })

            // MARK: Single status / account

            case let route where route.hasPrefix("api/v1/statuses/"):
                // The Nextcloud-only sub-routes (delivery, quotes, pin, dislike…)
                // answer from their own files and get first refusal.
                if let answered = extensionAnswer(
                    route: route, url: url, method: method, query: query, body: body)
                {
                    return answered
                }
                let parts = route.dropFirst("api/v1/statuses/".count).split(separator: "/")
                guard let id = parts.first.map(String.init),
                    let status = statusFixtures.first(where: { ($0["id"] as? String) == id })
                else {
                    return respond(url: url, status: 404, body: #"{"error":"Record not found"}"#)
                }
                switch parts.dropFirst().first {
                case nil:
                    return respond(url: url, status: 200, json: status)
                case "context":
                    // Two replies, so the thread has something below the fold.
                    let replies = (1...2).map { offset -> [String: Any] in
                        var reply = Fixtures.status(index: 500 + offset, host: host)
                        reply["id"] = "\(id)-r\(offset)"
                        reply["in_reply_to_id"] = id
                        reply["in_reply_to_account_id"] =
                            (status["account"] as? [String: Any])?["id"]
                        reply["content"] = "<p>Reply \(offset) to that.</p>"
                        reply["media_attachments"] = []
                        reply["spoiler_text"] = ""
                        return reply
                    }
                    return respond(
                        url: url, status: 200, json: ["ancestors": [], "descendants": replies])
                case "favourite", "unfavourite", "reblog", "unreblog", "bookmark", "unbookmark":
                    var updated = status
                    let action = String(parts[1])
                    switch action {
                    case "favourite":
                        updated["favourited"] = true
                        updated["favourites_count"] =
                            ((status["favourites_count"] as? Int) ?? 0) + 1
                    case "unfavourite":
                        updated["favourited"] = false
                        updated["favourites_count"] = max(
                            0, ((status["favourites_count"] as? Int) ?? 0) - 1)
                    case "reblog":
                        updated["reblogged"] = true
                        updated["reblogs_count"] = ((status["reblogs_count"] as? Int) ?? 0) + 1
                    case "unreblog":
                        updated["reblogged"] = false
                        updated["reblogs_count"] = max(
                            0, ((status["reblogs_count"] as? Int) ?? 0) - 1)
                    case "bookmark": updated["bookmarked"] = true
                    default: updated["bookmarked"] = false
                    }
                    if let index = statusFixtures.firstIndex(where: { ($0["id"] as? String) == id })
                    {
                        statusFixtures[index] = updated
                    }
                    return respond(url: url, status: 200, json: updated)
                case "source":
                    return respond(
                        url: url, status: 200,
                        json: [
                            "id": id,
                            "text": (status["content"] as? String ?? "")
                                .replacingOccurrences(
                                    of: "<[^>]+>", with: "", options: .regularExpression),
                            "spoiler_text": status["spoiler_text"] as? String ?? "",
                        ])
                case "favourited_by", "reblogged_by":
                    return respond(
                        url: url, status: 200,
                        json: [Fixtures.account(id: "2", username: "bob", host: host)])
                case "history":
                    return respond(url: url, status: 200, body: "[]")
                case "translate":
                    return respond(
                        url: url, status: 200,
                        json: [
                            "content": "<p>Testbeitrag mit einem Link.</p>", "spoiler_text": "",
                            "detected_source_language": "en", "provider": "Mock",
                        ])
                default:
                    return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
                }

            case let route where route.hasPrefix("api/v1/accounts/"):
                // update_credentials, familiar_followers, highlights, notes and the
                // rest of the Nextcloud-only account routes answer from their own
                // files and get first refusal.
                if let answered = extensionAnswer(
                    route: route, url: url, method: method, query: query, body: body)
                {
                    return answered
                }
                let parts = route.dropFirst("api/v1/accounts/".count).split(separator: "/")
                // Carol (4) is the follow request in Activities; the remote
                // photographer (5) writes the post with a very long handle.
                // Carol (3) is the suggestion in Discover: both Carol fixtures
                // keep their own server's identity.
                guard let id = parts.first.map(String.init), ["1", "2", "3", "4", "5"].contains(id)
                else {
                    return respond(url: url, status: 404, body: #"{"error":"Record not found"}"#)
                }
                let username =
                    [
                        "1": "alice", "2": "bob", "3": "carol",
                        "4": "carol", "5": "fieldnotesfromafederatedphotographer",
                    ][id] ?? "bob"
                let remoteHost = "a-very-long-instance-name.example"
                switch parts.dropFirst().first {
                case nil:
                    var profile = Fixtures.account(
                        id: id, username: username, host: id == "5" ? remoteHost : host)
                    if id == "5" {
                        profile["acct"] = "\(username)@\(remoteHost)"
                        profile["display_name"] = "Field Notes from the Northern Coast"
                    }
                    return respond(url: url, status: 200, json: profile)
                case "statuses":
                    let own = statusFixtures.filter {
                        (($0["account"] as? [String: Any])?["id"] as? String) == id
                    }
                    return respond(url: url, status: 200, json: Array(own.prefix(20)))
                case "followers", "following":
                    return respond(url: url, status: 200, body: "[]")
                default:
                    return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
                }

            case "api/v1/instance/translation_languages":
                return respond(
                    url: url, status: 200, json: isNextcloud ? ["de": ["en"], "en": ["de"]] : [:])

            default:
                // The Nextcloud-only surfaces each answer from their own file.
                if let answered = extensionAnswer(
                    route: route, url: url, method: method, query: query, body: body)
                {
                    return answered
                }
                return respond(url: url, status: 404, body: #"{"error":"Not found"}"#)
            }
        }

        private func timeline(
            url: URL, route: String, query: [URLQueryItem]
        ) throws -> (Data, HTTPURLResponse) {
            // Nextcloud Social answers 422 for a {timeline} it does not know; only
            // it accepts the three narrowings.
            let onlyVideo = query.first { $0.name == "only_video" }?.value == "true"
            let onlyNews = query.first { $0.name == "only_news" }?.value == "true"
            if (onlyVideo || onlyNews) && !isNextcloud {
                return respond(url: url, status: 422, body: #"{"error":"Unknown parameter"}"#)
            }

            let limit = Int(query.first { $0.name == "limit" }?.value ?? "") ?? 20
            let maxID = query.first { $0.name == "max_id" }?.value
            let minID = query.first { $0.name == "min_id" }?.value
            let sinceID = query.first { $0.name == "since_id" }?.value

            // Each of the three timelines says which one it is. Without this the
            // fixtures are identical and a switch is indistinguishable from a
            // switch that did nothing — which is how a broken source picker
            // survived every tour.
            let segment =
                route.contains("/public")
                ? (query.first { $0.name == "local" }?.value == "true" ? "Local" : "Global")
                : "Home"

            var rows = statusFixtures.map { row -> [String: Any] in
                guard segment != "Home" else { return row }
                // Only the words change. Clearing the attachments too left Shorts
                // with nothing to play.
                var copy = row
                let index = row["id"] as? String ?? ""
                copy["content"] = "<p>\(segment) timeline post \(index).</p>"
                return copy
            }
            if let maxID, let cutoff = Int(maxID) {
                rows = rows.filter { Int($0["id"] as? String ?? "") ?? 0 < cutoff }
            }
            if let sinceID, let cutoff = Int(sinceID) {
                rows = rows.filter { Int($0["id"] as? String ?? "") ?? 0 > cutoff }
            }
            // `min_id` is the page *immediately* newer than the id — the
            // oldest of what is newer, still sent newest first — where
            // `since_id` is the newest. Filling a gap from below depends on
            // the difference.
            var adjacentToMinID = false
            if let minID, let cutoff = Int(minID) {
                rows = rows.filter { Int($0["id"] as? String ?? "") ?? 0 > cutoff }
                adjacentToMinID = true
            }
            let onlyMedia = query.first { $0.name == "only_media" }?.value == "true"
            if onlyMedia {
                rows = rows.filter {
                    !(($0["media_attachments"] as? [[String: Any]]) ?? []).isEmpty
                }
            }
            if onlyVideo {
                rows = rows.filter { row in
                    let media = row["media_attachments"] as? [[String: Any]] ?? []
                    return media.contains { ($0["type"] as? String) == "video" }
                }
            }
            let page = adjacentToMinID ? Array(rows.suffix(limit)) : Array(rows.prefix(limit))

            var payload: [Any] = page
            if configuration == .malformedEntities, payload.count > 2 {
                payload[2] = ["id": "malformed", "this_is_not": "a status"]
            }

            var headers: [String: String] = [:]
            // `next` is sent only while a further page may exist; a page shorter
            // than `limit` is the last one.
            if page.count >= limit, let last = page.last?["id"] as? String {
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                components.queryItems =
                    (components.queryItems ?? [])
                    .filter { $0.name != "max_id" && $0.name != "min_id" }
                    + [URLQueryItem(name: "max_id", value: last)]
                headers["Link"] = "<\(components.url!.absoluteString)>; rel=\"next\""
            }

            let data = try JSONSerialization.data(withJSONObject: payload)
            return respond(url: url, status: 200, data: data, headers: headers)
        }

        // MARK: - Responses

        func respond(
            url: URL, status: Int, body: String = "", headers: [String: String] = [:]
        ) -> (Data, HTTPURLResponse) {
            respond(url: url, status: status, data: Data(body.utf8), headers: headers)
        }

        func respond(
            url: URL, status: Int, json: Any, headers: [String: String] = [:]
        ) -> (Data, HTTPURLResponse) {
            // Unescaped slashes, because the scheme rewrite below works on the
            // encoded text and `https:\/\/host` is not `https://host`.
            var data =
                (try? JSONSerialization.data(
                    withJSONObject: json, options: [.withoutEscapingSlashes])) ?? Data()
            // Every fixture writes its URLs as `https://<host>`. A tour whose
            // media lives on a loopback socket needs `http`, and rewriting the
            // encoded body once is cheaper than threading a scheme through
            // forty fixture builders.
            if scheme != "https",
                let text = String(data: data, encoding: .utf8),
                let rewritten = text.replacingOccurrences(
                    of: "https://\(host)", with: "\(scheme)://\(host)"
                ).data(using: .utf8)
            {
                data = rewritten
            }
            return respond(url: url, status: status, data: data, headers: headers)
        }

        func respond(
            url: URL, status: Int, data: Data, headers: [String: String] = [:]
        ) -> (Data, HTTPURLResponse) {
            var allHeaders = headers
            allHeaders["Content-Type"] = "application/json"
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: allHeaders)!
            return (data, response)
        }
    }

    /// JSON shaped the way the real servers shape it, including the awkward parts.
    public enum Fixtures {
        public static func nodeInfo(nextcloud: Bool) -> [String: Any] {
            [
                "version": "2.1",
                "software": [
                    "name": nextcloud ? "Nextcloud Social" : "mastodon",
                    "version": nextcloud ? "0.24.1" : "4.3.2",
                ],
                "protocols": ["activitypub"],
                "openRegistrations": false,
            ]
        }

        public static func instanceV2(host: String, nextcloud: Bool) -> [String: Any] {
            var configuration: [String: Any] = [
                "statuses": [
                    "max_characters": nextcloud ? 5000 : 500,
                    "max_media_attachments": 4,
                    "characters_reserved_per_url": 23,
                ],
                "media_attachments": [
                    "supported_mime_types": ["image/jpeg", "image/png", "video/mp4", "audio/mpeg"],
                    "image_size_limit": 10 * 1024 * 1024,
                    "video_size_limit": 2048 * 1024 * 1024,
                ],
                "polls": [
                    "max_options": 4, "max_characters_per_option": 50,
                    "min_expiration": 300, "max_expiration": 2_629_746,
                ],
                "translation": ["enabled": nextcloud],
            ]
            // Nextcloud Social sends an empty urls object and an empty vapid key:
            // both are deliberate signals meaning "do not wait, do not offer".
            configuration["urls"] =
                nextcloud
                ? [:] : ["streaming_api": "wss://\(host)/api/v1/streaming"]
            configuration["vapid"] = ["public_key": nextcloud ? "" : "BNcTestVapidKey"]

            return [
                "domain": host,
                "title": nextcloud ? "Example Nextcloud" : "Example Mastodon",
                "version": nextcloud
                    ? "4.2.0 (compatible; Nextcloud Social 0.24.1)" : "4.3.2",
                "description": "A test instance.",
                "thumbnail": ["url": "https://\(host)/thumbnail.png"],
                "languages": ["en"],
                "rules": [["id": "1", "text": "Be kind."]],
                // Real v2 servers report monthly actives here; without it the
                // sign-in screen's server facts have nothing to show.
                "usage": ["users": ["active_month": 128]],
                "registrations": ["enabled": false, "approval_required": false],
                "contact": ["email": "admin@\(host)"],
                "api_versions": ["mastodon": 3],
                "configuration": configuration,
            ]
        }

        public static func instanceV1(host: String, nextcloud: Bool) -> [String: Any] {
            var payload = instanceV2(host: host, nextcloud: nextcloud)
            payload["uri"] = host
            payload.removeValue(forKey: "domain")
            payload["thumbnail"] = "https://\(host)/thumbnail.png"
            payload["short_description"] = "A test instance."
            payload["urls"] = nextcloud ? [:] : ["streaming_api": "wss://\(host)/api/v1/streaming"]
            payload["stats"] = ["user_count": 42, "status_count": 1234, "domain_count": 99]
            payload["registrations"] = false
            payload["approval_required"] = false
            return payload
        }

        public static func account(id: String, username: String, host: String) -> [String: Any] {
            [
                "id": id,
                "username": username,
                "acct": username,
                "display_name": username.capitalized,
                "note": "<p>A test account.</p>",
                "url": "https://\(host)/@\(username)",
                // Deliberately empty: Nextcloud Social can send "" here, and a
                // decoder that insists on a URL fails the whole account.
                "avatar": id == "2" ? "" : "https://\(host)/avatars/\(username).png",
                "header": "https://\(host)/headers/\(username).png",
                "locked": false,
                "bot": false,
                "created_at": "2024-01-01T00:00:00.000Z",
                "followers_count": 120,
                "following_count": 80,
                "statuses_count": 400,
                "fields": [],
                "emojis": [],
            ]
        }

        /// Ids descend so that `max_id` paging behaves like a real timeline.
        public static func relationship(id: String) -> [String: Any] {
            [
                "id": id, "following": id == "2", "followed_by": id == "2", "blocking": false,
                "muting": false, "muting_notifications": false, "requested": false,
                "domain_blocking": false, "endorsed": false, "note": "",
                "showing_reblogs": true, "notifying": false,
            ]
        }

        public static func flatNotifications(
            statuses: [[String: Any]], host: String
        ) -> [[String: Any]] {
            let kinds = ["favourite", "reblog", "mention"]
            let posts: [[String: Any]] = statuses.enumerated().map { offset, status in
                [
                    "id": String(9000 - offset),
                    "type": kinds[offset % kinds.count],
                    "created_at": "2026-09-20T12:\(Self.minutes(offset)):00.000Z",
                    "account": account(id: "2", username: "bob", host: host),
                    "status": status,
                ]
            }
            return posts + eventNotifications(host: host, below: 9000 - statuses.count)
        }

        /// One of each activity that is not about a post — a follow request,
        /// the year in review, a moderation warning, lost follows, and an
        /// administrator's sign-up and report — a day older than the post
        /// activities, so those stay on top. Their ids count down from just
        /// below the post activities' (`below`), so the two never share one.
        public static func eventNotifications(
            host: String, below: Int = 8991
        ) -> [[String: Any]] {
            let year = Calendar.current.component(.year, from: Date()) - 1
            let carol = account(id: "4", username: "carol", host: host)
            let mallory = account(id: "3", username: "mallory", host: host)
            let alice = account(id: "1", username: "alice", host: host)
            return [
                [
                    "id": String(below - 1), "type": "follow_request",
                    "created_at": "2026-09-19T18:00:00.000Z", "account": carol,
                ],
                [
                    "id": String(below - 2), "type": "annual_report",
                    "created_at": "2026-09-19T17:00:00.000Z", "account": alice,
                    "annual_report": ["year": year],
                ],
                [
                    "id": String(below - 3), "type": "moderation_warning",
                    "created_at": "2026-09-19T16:00:00.000Z", "account": alice,
                    "moderation_warning": [
                        "id": "77", "action": "mark_statuses_as_sensitive",
                        "text": "Please add a content warning to graphic photos.",
                        "status_ids": ["1000"], "target_account": alice,
                        "appeal": NSNull(), "created_at": "2026-09-19T16:00:00.000Z",
                    ],
                ],
                [
                    "id": String(below - 4), "type": "severed_relationships",
                    "created_at": "2026-09-19T15:00:00.000Z", "account": alice,
                    "event": [
                        "id": "12", "type": "domain_block", "purged": false,
                        "target_name": "spam.example", "followers_count": 2,
                        "following_count": 1, "created_at": "2026-09-19T15:00:00.000Z",
                    ],
                ],
                [
                    "id": String(below - 5), "type": "admin.sign_up",
                    "created_at": "2026-09-19T14:00:00.000Z", "account": carol,
                ],
                [
                    "id": String(below - 6), "type": "admin.report",
                    "created_at": "2026-09-19T13:00:00.000Z", "account": alice,
                    "report": [
                        "id": "1", "action_taken": false, "category": "spam",
                        "comment": "Posting the same link under every hashtag.",
                        "forwarded": false, "created_at": "2026-09-19T13:00:00.000Z",
                        "status_ids": [], "rule_ids": [], "target_account": mallory,
                    ],
                ],
            ]
        }

        /// Two digits, so a dozen activities still have valid times.
        static func minutes(_ offset: Int) -> String {
            offset < 10 ? "0\(offset)" : String(offset % 60)
        }

        public static func groupedNotifications(
            statuses: [[String: Any]], host: String
        ) -> [String: Any] {
            let kinds = ["favourite", "reblog", "mention"]
            let groups: [[String: Any]] = statuses.enumerated().map { offset, status in
                [
                    "group_key": "\(kinds[offset % kinds.count])-\(status["id"] as? String ?? "")",
                    "notifications_count": offset + 1,
                    "type": kinds[offset % kinds.count],
                    "most_recent_notification_id": String(9000 - offset),
                    "page_min_id": String(9000 - offset),
                    "page_max_id": String(9000 - offset),
                    "latest_page_notification_at": "2026-09-20T12:\(Self.minutes(offset)):00.000Z",
                    "sample_account_ids": ["2"],
                    "status_id": status["id"] as? String ?? "",
                ]
            }
            // The same events as the flat list, as groups of one.
            let events: [[String: Any]] = eventNotifications(
                host: host, below: 9000 - statuses.count
            ).map { event in
                let id = event["id"] as? String ?? ""
                var group: [String: Any] = [
                    "group_key": "ungrouped-\(id)", "notifications_count": 1,
                    "type": event["type"] ?? "", "most_recent_notification_id": id,
                    "page_min_id": id, "page_max_id": id,
                    "latest_page_notification_at": event["created_at"] ?? "",
                    "sample_account_ids": [
                        (event["account"] as? [String: Any])?["id"] as? String ?? ""
                    ],
                    "status_id": NSNull(),
                ]
                for key in ["annual_report", "moderation_warning", "event", "report"] {
                    if let value = event[key] { group[key] = value }
                }
                return group
            }
            return [
                "accounts": [
                    account(id: "1", username: "alice", host: host),
                    account(id: "2", username: "bob", host: host),
                    account(id: "4", username: "carol", host: host),
                ],
                "statuses": statuses,
                "notification_groups": groups + events,
            ]
        }

        public static func tag(
            _ name: String, host: String, following: Bool = false
        ) -> [String: Any] {
            var history: [[String: String]] = []
            for day in 0..<7 {
                let stamp: Int = 1_758_000_000 - day * 86400
                let uses: Int = 40 - day * 3
                let accounts: Int = 20 - day
                history.append([
                    "day": String(stamp), "uses": String(uses), "accounts": String(accounts),
                ])
            }
            return [
                "name": name, "url": "https://\(host)/tags/\(name)", "following": following,
                "history": history,
            ]
        }

        public static func card(host: String) -> [String: Any] {
            [
                "url": "https://nextcloud.com/blog/", "title": "Nextcloud Hub 12 is here",
                "description": "Everything new in the release, in one place.", "type": "link",
                "author_name": "Nextcloud", "provider_name": "nextcloud.com",
                "image": "https://\(host)/media/card.jpg",
                "blurhash": "LEHV6nWB2yk8pyo0adR*.7kCMdnj",
                "width": 1200, "height": 630,
            ]
        }

        public static func poll() -> [String: Any] {
            [
                "id": "p1", "expires_at": "2026-12-31T00:00:00.000Z", "expired": false,
                "multiple": false, "votes_count": 12, "voters_count": 12, "voted": false,
                "own_votes": [],
                "options": [
                    ["title": "Nextcloud Social", "votes_count": 7],
                    ["title": "Mastodon", "votes_count": 3],
                    ["title": "Both, on the same client", "votes_count": 2],
                ],
                "emojis": [],
            ]
        }

        public static func status(index: Int, host: String = "cloud.example.test") -> [String: Any]
        {
            let id = String(1000 - index)
            let isVideo = index % 4 == 1
            let isPhoto = index % 4 == 2
            let hasMultiplePhotos = index == 10
            let hasQuote = index == 11
            let hasLongFederatedHandle = index == 12
            let hasPoll = index == 3
            let hasCard = index == 4
            let isBoost = index == 6
            let isReply = index == 8
            let mentionsBob = index == 3
            let hasTag = index == 4

            var media: [[String: Any]] = []
            if isVideo {
                media = [
                    [
                        "id": "m\(id)",
                        "type": "video",
                        "url": "https://\(host)/media/\(id).mp4",
                        "preview_url": "https://\(host)/media/\(id).jpg",
                        "remote_url": NSNull(),
                        "description": "A test video.",
                        "blurhash": "LEHV6nWB2yk8pyo0adR*.7kCMdnj",
                        "meta": ["original": ["width": 1080, "height": 1920, "duration": 22.5]],
                        // Nextcloud Social's own key, alongside Mastodon's.
                        "hls_url": "https://\(host)/media/hls/\(id)/master.m3u8",
                    ]
                ]
            } else if isPhoto {
                let first: [String: Any] = [
                    "id": "m\(id)",
                    "type": "image",
                    "url": "https://\(host)/media/\(id).jpg",
                    "preview_url": "https://\(host)/media/\(id)_small.jpg",
                    "remote_url": NSNull(),
                    "description": "A test photograph.",
                    "blurhash": "LEHV6nWB2yk8pyo0adR*.7kCMdnj",
                    "meta": ["original": ["width": 1600, "height": 1200]],
                ]
                media.append(first)
                if hasMultiplePhotos {
                    var second = first
                    second["id"] = "m\(id)-2"
                    second["url"] = "https://\(host)/media/second-\(id).jpg"
                    second["preview_url"] = "https://\(host)/media/second-\(id)_small.jpg"
                    second["description"] = "A second test photograph."
                    media.append(second)
                }
            }

            var base: [String: Any] = [
                "id": id,
                "uri": "https://\(host)/statuses/\(id)",
                "url": "https://\(host)/@alice/\(id)",
                "created_at": "2026-09-20T10:\(String(format: "%02d", index % 60)):00.000Z",
                "edited_at": NSNull(),
                "content": Self.content(
                    index: index, host: host, mentionsBob: mentionsBob, hasTag: hasTag),
                "spoiler_text": index % 7 == 0 ? "Testing" : "",
                "visibility": "public",
                "sensitive": index % 9 == 0,
                "language": "en",
                "account": account(
                    id: index % 5 == 0 ? "2" : "1", username: index % 5 == 0 ? "bob" : "alice",
                    host: host),
                "replies_count": index % 5,
                "reblogs_count": index % 3,
                "favourites_count": index,
                "favourited": false,
                "reblogged": false,
                "bookmarked": false,
                "pinned": false,
                "muted": false,
                "in_reply_to_id": isReply ? "1000" : NSNull(),
                "in_reply_to_account_id": isReply ? "2" : NSNull(),
                "media_attachments": media,
                "mentions": mentionsBob
                    ? [
                        [
                            "id": "2", "username": "bob", "acct": "bob",
                            "url": "https://\(host)/@bob",
                        ]
                    ]
                    : [],
                "tags": hasTag
                    ? [["name": "nextcloud", "url": "https://\(host)/tags/nextcloud"]] : [],
                "emojis": [],
                "poll": hasPoll ? poll() : NSNull(),
                "card": hasCard ? card(host: host) : NSNull(),
                "quote_id": hasQuote ? "998" : NSNull(),
            ]
            if hasLongFederatedHandle {
                var remote = account(
                    id: "5", username: "fieldnotesfromafederatedphotographer",
                    host: "a-very-long-instance-name.example")
                remote["acct"] =
                    "fieldnotesfromafederatedphotographer@a-very-long-instance-name.example"
                remote["display_name"] = "Field Notes from the Northern Coast"
                base["account"] = remote
            }
            if isVideo {
                // What a PeerTube-origin video carries on Nextcloud Social.
                base["video"] = [
                    "views": 1234, "likes": 12, "dislikes": 1,
                    "category": "Science & Technology", "language": "en", "licence": "CC BY 4.0",
                    "live": false, "support": "Buy me a coffee", "download": true,
                    "chapters": [
                        ["start": 0, "title": "Intro"],
                        ["start": 8, "title": "The demo"],
                        ["start": 17, "title": "Wrap-up"],
                    ],
                ]
                base["dislikes_count"] = 1
                base["disliked"] = false
            }
            if isBoost {
                // Bob boosting Alice's post: the row shows a context line and the
                // boosted status, not the wrapper.
                var inner = base
                inner["id"] = "b\(id)"
                inner["account"] = account(id: "1", username: "alice", host: host)
                inner["content"] = "<p>The post Bob boosted.</p>"
                inner["media_attachments"] = []
                inner["spoiler_text"] = ""
                base["reblog"] = inner
                base["content"] = ""
                base["media_attachments"] = []
                base["spoiler_text"] = ""
                base["account"] = account(id: "2", username: "bob", host: host)
            }
            return base
        }

        private static func content(
            index: Int, host: String, mentionsBob: Bool, hasTag: Bool
        ) -> String {
            var text = "Test post number \(index) with a <a href=\"https://example.test\">link</a>."
            if mentionsBob {
                text =
                    "<span class=\"h-card\"><a href=\"https://\(host)/@bob\" class=\"u-url mention\">@<span>bob</span></a></span> which one do you use? "
                    + text
            }
            if hasTag {
                text +=
                    " <a href=\"https://\(host)/tags/nextcloud\" class=\"mention hashtag\" rel=\"tag\">#<span>nextcloud</span></a>"
            }
            return "<p>\(text)</p>"
        }

    }
#endif
