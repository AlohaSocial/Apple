// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import OSLog

/// One per account. Owns the API base, the token, and the etiquette.
public actor APIClient {
    public let accountID: UUID
    public private(set) var apiBase: URL
    private var accessToken: String?
    /// `Basic …` for the Nextcloud app password, once one has been granted.
    /// Only the handful of `.nextcloudSession` routes ever send it.
    private var nextcloudAuthorization: String?

    private let transport: any HTTPTransport
    private let rateLimiter: RateLimiter
    private let logger = Logger(subsystem: "social.aloha.app", category: "network")

    public init(
        accountID: UUID,
        apiBase: URL,
        accessToken: String?,
        transport: any HTTPTransport = URLSessionTransport(),
        rateLimiter: RateLimiter = RateLimiter()
    ) {
        self.accountID = accountID
        self.apiBase = apiBase.normalisedAsAPIBase
        self.accessToken = accessToken
        self.transport = transport
        self.rateLimiter = rateLimiter
    }

    public func updateToken(_ token: String?) { accessToken = token }

    /// Set when a Nextcloud app password is granted or revoked. Without one the
    /// `.nextcloudSession` routes are refused before they leave the device
    /// rather than 401ing at the server.
    public func updateNextcloudAuthorization(_ header: String?) {
        nextcloudAuthorization = header
    }

    public var hasNextcloudAuthorization: Bool { nextcloudAuthorization != nil }

    /// Set after a re-probe finds the administrator has added or removed the
    /// rewrite rules (docs/03 §2).
    public func updateAPIBase(_ base: URL) { apiBase = base.normalisedAsAPIBase }

    /// Headers for an AVFoundation asset hosted by this account's server.
    /// A token is never sent to a federated or otherwise different origin.
    public func mediaRequestHeaders(for url: URL) -> [String: String] {
        // A positive same-origin check, not URL equality: two URLs that both
        // fail to describe an origin must not compare equal and leak the
        // token, and the comparison must survive casing and default ports.
        guard url.isSameOrigin(as: apiBase), let accessToken else { return [:] }
        return ["Authorization": "Bearer \(accessToken)"]
    }

    /// Fetches a file from a post into a temporary one, which the caller
    /// removes. The token goes along only to this account's own server.
    public func downloadMedia(_ url: URL) async throws -> (file: URL, mimeType: String?) {
        var request = URLRequest(url: url)
        for (field, value) in mediaRequestHeaders(for: url) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        let (file, response) = try await transport.download(request) { _ in }
        guard (200..<300).contains(response.statusCode) else {
            try? FileManager.default.removeItem(at: file)
            throw APIError.server(status: response.statusCode, body: nil)
        }
        return (file, response.mimeType)
    }

    // MARK: - Requests

    @discardableResult
    public func send(_ endpoint: Endpoint) async throws -> RawResponse {
        try await perform(endpoint, followingURL: nil)
    }

    public func decode<T: Decodable & Sendable>(
        _ type: T.Type, from endpoint: Endpoint
    ) async throws -> T {
        let response = try await perform(endpoint, followingURL: nil)
        return try decodeBody(type, response.data, context: endpoint.path)
    }

    /// The value and the response it came in, for the routes whose headers
    /// say more than the body (`X-Social-Thread-Filling`).
    public func decodeWithResponse<T: Decodable & Sendable>(
        _ type: T.Type, from endpoint: Endpoint
    ) async throws -> (T, RawResponse) {
        let response = try await perform(endpoint, followingURL: nil)
        return (try decodeBody(type, response.data, context: endpoint.path), response)
    }

    /// A page, with its cursors. `limit` is remembered so `mayHaveMore` can fall
    /// back to the row count on the routes that send no `Link` header.
    public func page<T: Decodable & Sendable>(
        _ type: T.Type, from endpoint: Endpoint, limit: Int
    ) async throws -> Paginated<T> {
        let response = try await perform(endpoint, followingURL: nil)
        let value = try decodeBody(type, response.data, context: endpoint.path)
        return Paginated(
            value: value,
            link: response.link,
            rawCount: response.topLevelArrayCount ?? 0,
            requestedLimit: limit
        )
    }

    /// Follow a `Link` cursor verbatim. Rebuilding it would drop whichever
    /// filters the original request carried (docs/02 §5).
    public func page<T: Decodable & Sendable>(
        _ type: T.Type, following url: URL, limit: Int
    ) async throws -> Paginated<T> {
        let response = try await perform(
            Endpoint(path: "", requiresAuthentication: true), followingURL: url)
        let value = try decodeBody(type, response.data, context: url.path())
        return Paginated(
            value: value,
            link: response.link,
            rawCount: response.topLevelArrayCount ?? 0,
            requestedLimit: limit
        )
    }

    // MARK: - Machinery

    private func perform(_ endpoint: Endpoint, followingURL: URL?) async throws -> RawResponse {
        guard let url = followingURL.map(upgradedCursor) ?? endpoint.url(base: apiBase) else {
            throw APIError.invalidResponse
        }
        if endpoint.requiresAuthentication, followingURL == nil {
            switch endpoint.authentication {
            case .bearer where accessToken == nil,
                .nextcloudSession where nextcloudAuthorization == nil:
                throw APIError.unauthorised(message: nil)
            default:
                break
            }
        }

        // A credential goes to this account's own origin and nowhere else. A
        // `Link` header is the server's to write, and following one to another
        // host with the token attached would hand that host the account; such
        // a cursor is refused rather than followed without it, since a page
        // from somewhere else has no business in this account's timeline.
        guard url.isSameOrigin(as: apiBase) else {
            logger.error("refused a request to another origin than the account's")
            throw APIError.invalidResponse
        }

        let host = url.host() ?? apiBase.host() ?? ""
        try await rateLimiter.acquire(host: host)

        var request = URLRequest(url: url)
        request.httpMethod =
            followingURL == nil ? endpoint.method.rawValue : HTTPMethod.get.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        switch endpoint.authentication {
        case .bearer:
            if let accessToken {
                request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            }
        case .nextcloudSession:
            if let nextcloudAuthorization {
                request.setValue(nextcloudAuthorization, forHTTPHeaderField: "Authorization")
                // Nextcloud refuses a session-authenticated write without it.
                request.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
            }
        }
        if let key = endpoint.idempotencyKey {
            request.setValue(key, forHTTPHeaderField: "Idempotency-Key")
        }
        let bodyFile = try applyBody(endpoint.body, to: &request)
        defer { if let bodyFile { try? FileManager.default.removeItem(at: bodyFile) } }

        // Tokens, codes and verifiers never reach a log. OSLog's default for an
        // interpolation is already private; the point here is that the values
        // are not in the message at all. The path is private too: it carries
        // status, account and conversation ids, and a URL with an id in it
        // says who somebody follows or what they read (docs/12 §7).
        logger.debug(
            "\(endpoint.method.rawValue, privacy: .public) \(endpoint.path, privacy: .private)")

        let (data, http) =
            if let bodyFile {
                try await transport.upload(request, fromFile: bodyFile)
            } else if endpoint.waitsForConnectivity || followingURL != nil {
                try await transport.send(request)
            } else {
                try await transport.sendFailingFast(request)
            }

        if let error = APIError.from(
            status: http.statusCode, data: data, headers: http.allHeaderFields)
        {
            if case .rateLimited(let retryAfter) = error {
                await rateLimiter.noteRateLimited(host: host, retryAfter: retryAfter)
            }
            logger.warning(
                "\(endpoint.method.rawValue, privacy: .public) \(endpoint.path, privacy: .private) failed with \(http.statusCode, privacy: .public)"
            )
            throw error
        }

        return RawResponse(
            data: data,
            statusCode: http.statusCode,
            link: LinkHeader(parsing: http.value(forHTTPHeaderField: "Link")),
            socialHeaders: RawResponse.socialHeaders(of: http)
        )
    }

    /// A server behind a TLS-terminating proxy can write its `Link` cursors
    /// as `http://` on its own https host. That is the same server, so the
    /// cursor is followed over https rather than refused or downgraded.
    private func upgradedCursor(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http", apiBase.scheme?.lowercased() == "https",
            url.host()?.lowercased() == apiBase.host()?.lowercased(),
            url.port == nil || url.port == 80,
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return url }
        components.scheme = "https"
        components.port = apiBase.port
        return components.url ?? url
    }

    /// Sets the body, or for a multipart one writes it to a temporary file
    /// and returns that: an upload is streamed from disk, on a session that
    /// gives it longer than an API call, and the caller removes the file.
    private func applyBody(_ body: Endpoint.Body?, to request: inout URLRequest) throws -> URL? {
        switch body {
        case .none, .empty:
            return nil
        case .form(let items):
            request.httpBody = FormEncoding.body(items)
            request.setValue(FormEncoding.contentType, forHTTPHeaderField: "Content-Type")
            return nil
        case .json(let data):
            request.httpBody = data
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return nil
        case .multipart(let multipart):
            request.setValue(multipart.contentType, forHTTPHeaderField: "Content-Type")
            let file = FileManager.default.temporaryDirectory
                .appending(path: "aloha-upload-\(UUID().uuidString)")
            do {
                try multipart.write(to: file)
            } catch {
                try? FileManager.default.removeItem(at: file)
                logger.error("could not write an upload's body to disk")
                throw APIError.transport(URLError(.cannotCreateFile))
            }
            return file
        }
    }

    private nonisolated func decodeBody<T: Decodable & Sendable>(
        _ type: T.Type, _ data: Data, context: String
    ) throws -> T {
        if T.self == EmptyResponse.self, let empty = EmptyResponse() as? T { return empty }
        do {
            return try AlohaJSON.decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(underlying: error, context: context)
        }
    }
}

public struct RawResponse: Sendable {
    public var data: Data
    public var statusCode: Int
    public var link: LinkHeader
    /// Aloha Social's own `X-Social-*` headers, keyed in lower case: they say
    /// when an answer is still being filled in from elsewhere.
    public var socialHeaders: [String: String]

    public init(
        data: Data, statusCode: Int, link: LinkHeader, socialHeaders: [String: String] = [:]
    ) {
        self.data = data
        self.statusCode = statusCode
        self.link = link
        self.socialHeaders = socialHeaders
    }

    static func socialHeaders(of response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            guard let name = (key as? String)?.lowercased(), name.hasPrefix("x-social-")
            else { continue }
            result[name] = "\(value)"
        }
        return result
    }

    /// How many rows the query returned, for the "shorter than limit is the
    /// last page" fallback. Counted from the raw bytes so it reflects what the
    /// server sent rather than what survived lossy decoding.
    public var topLevelArrayCount: Int? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let array = json as? [Any] { return array.count }
        // Grouped notifications are an object whose groups are the page.
        if let object = json as? [String: Any],
            let groups = object["notification_groups"] as? [Any]
        {
            return groups.count
        }
        return nil
    }
}

/// For the routes that answer `{}` and mean it.
public struct EmptyResponse: Codable, Sendable, Hashable {
    public init() {}
    public init(from decoder: any Decoder) throws {}
    public func encode(to encoder: any Encoder) throws {}
}

extension URL {
    /// The scheme, host and port used to reach a server, without its API path.
    public var originURL: URL? {
        guard let scheme, let host = host() else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        return components.url
    }

    /// Whether this URL is served by the same server as another.
    ///
    /// Hosts compare case-insensitively (RFC 3986), and an explicit port that
    /// equals the scheme's default (443/80) is the same as none: a server that
    /// advertises `https://host:443/oauth/token` against a base of
    /// `https://host/api/` is still same-origin. `URL` equality alone is
    /// byte-exact and would reject both spellings.
    public func isSameOrigin(as other: URL) -> Bool {
        guard let lhs = originURL, let rhs = other.originURL else { return false }
        guard lhs.scheme?.lowercased() == rhs.scheme?.lowercased(),
            lhs.host()?.lowercased() == rhs.host()?.lowercased()
        else { return false }
        return Self.normalisedPort(lhs) == Self.normalisedPort(rhs)
    }

    /// The same origin as `other`, or `other`'s http host on its default port
    /// reached over https on its default port: the same server asking for
    /// TLS. Never the reverse, and never another host.
    public func isSameOriginOrSecureUpgrade(of other: URL) -> Bool {
        if isSameOrigin(as: other) { return true }
        guard scheme?.lowercased() == "https", other.scheme?.lowercased() == "http",
            let host = host()?.lowercased(), !host.isEmpty,
            host == other.host()?.lowercased()
        else { return false }
        return Self.normalisedPort(other) == 80 && Self.normalisedPort(self) == 443
    }

    /// The port to compare: the explicit one, or the scheme default.
    private static func normalisedPort(_ url: URL) -> Int? {
        url.port ?? defaultPort(forScheme: url.scheme)
    }

    private static func defaultPort(forScheme scheme: String?) -> Int? {
        switch scheme?.lowercased() {
        case "https", "wss": return 443
        case "http", "ws": return 80
        default: return nil
        }
    }

    /// The server this URL reaches, as a key: the host in lower case, and
    /// the port when it is not the scheme's default.
    ///
    /// What the app trusts a server by — its client registration, and which
    /// account a sign-in renews. Read from the address actually contacted,
    /// never from what the server says about itself: an instance's `domain`
    /// is the server's own claim, and one that named another server's domain
    /// would otherwise be handed that server's registration and accounts.
    /// The scheme is left out, so http and https on one host share a key,
    /// as they share a server.
    public var serverKey: String? {
        guard let host = host()?.lowercased(), !host.isEmpty else { return nil }
        guard let port, port != Self.defaultPort(forScheme: scheme) else { return host }
        return "\(host):\(port)"
    }

    /// An API base always ends in `/`, so `appending(path:)` composes rather
    /// than replacing the last component.
    public var normalisedAsAPIBase: URL {
        absoluteString.hasSuffix("/") ? self : URL(string: absoluteString + "/") ?? self
    }

    /// The origin as a string, port included when one was given.
    ///
    /// A stored `instanceHost` is only ever a bare host — handles are built
    /// from it — so the scheme and a port survive only in a stored API base.
    /// Anything that re-derives where a server lives (a re-probe, a NodeInfo
    /// fetch, an "open in browser" link) must read them from there instead of
    /// assuming `https`, or a private-network `http` account can no longer be
    /// reached after the first launch.
    public var originString: String {
        var result = "\(scheme ?? "https")://\(host() ?? "")"
        if let port { result += ":\(port)" }
        return result
    }
}
