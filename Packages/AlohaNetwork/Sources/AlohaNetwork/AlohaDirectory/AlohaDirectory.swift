// SPDX-License-Identifier: MIT

import Foundation
import OSLog

/// Where the last accepted copies of the directory's files are kept, as the
/// signed envelopes they arrived in.
public protocol DirectoryListStorage: Sendable {
    func envelope(of list: DirectoryListName) -> Data?
    /// Keeps `envelope` in place of the previous copy; nil removes it.
    func keep(_ envelope: Data?, of list: DirectoryListName)
}

/// The servers the Aloha Directory recommends to somebody without an account.
///
/// Nothing is fetched until a screen asks (`servers()`), and nothing about the
/// person is sent: filtering and ordering happen on the device.
///
/// The kept copies are the envelopes themselves, and they are verified again
/// on every load. So the serial that has to be beaten, and whether a key that
/// signed the kept list is still trusted, are read from signed bytes rather
/// than from notes beside them: once the key set revokes a key, or its
/// `not_after` passes, the list it signed no longer verifies and is dropped
/// together with its serial, and the next genuine list is accepted whatever
/// its serial.
public actor AlohaDirectory {
    public static let website = URL(string: "https://directory.aloha.social/")!

    /// What the list screen shows.
    public struct Listing: Sendable, Equatable {
        public var servers: [DirectoryServer]
        public var issuedAt: Date
        /// Past its own `expires_at`: still shown, marked as old.
        public var isExpired: Bool
        /// Whether this load reached the directory. False for the kept copy
        /// shown because it did not.
        public var isCurrent: Bool

        public init(
            servers: [DirectoryServer], issuedAt: Date, isExpired: Bool = false,
            isCurrent: Bool = true
        ) {
            self.servers = servers
            self.issuedAt = issuedAt
            self.isExpired = isExpired
            self.isCurrent = isCurrent
        }
    }

    public enum LoadFailure: Error, Sendable, Equatable {
        /// The directory could not be reached, or did not answer properly.
        case unreachable
        /// It answered with something that does not verify.
        case unverified
        /// The newest list there is is too old to recommend anything from.
        case outdated
    }

    /// Whether a server takes new accounts, asked of the server itself.
    public enum Signup: Sendable, Equatable {
        /// It does. `page` is where, when the server names a page of its own.
        case open(page: URL?)
        case closed
        case unreachable
    }

    private static let lists = URL(string: "https://directory.aloha.social/lists/v1/")!
    /// After this long without a fresh list, servers are no longer recommended.
    private static let maximumAge: TimeInterval = 90 * 24 * 60 * 60
    private static let maximumInstanceBytes = 1_000_000

    private let fetcher: any DirectoryFetching
    private let storage: any DirectoryListStorage
    private let rootKeys: [String: String]
    private let now: @Sendable () -> Date
    private let verifier = DirectoryListVerifier()
    private let logger = Logger(subsystem: "social.aloha.app.network", category: "directory")

    /// The accepted envelopes, held here as well so that a disk that cannot
    /// be written to does not lower the serial while the app runs.
    private var envelopes: [DirectoryListName: Data] = [:]
    private var hasReadStorage = false

    /// `rootKeys` is a parameter for the tests, which sign lists of their own.
    public init(
        fetcher: any DirectoryFetching = DirectorySession(),
        storage: any DirectoryListStorage,
        rootKeys: [String: String] = DirectoryRootKeys.aloha,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fetcher = fetcher
        self.storage = storage
        self.rootKeys = rootKeys
        self.now = now
    }

    // MARK: - The list

    /// Fetches and verifies the list, and answers with the newest copy that
    /// can be shown: the fetched one, or the kept one when the fetch failed.
    public func servers() async throws(LoadFailure) -> Listing {
        let failure = await refresh()
        guard let list = keptList() else { throw failure ?? .unverified }
        let now = now()
        guard list.header.issuedAt.addingTimeInterval(Self.maximumAge) >= now else {
            throw failure ?? .outdated
        }
        return Listing(
            servers: list.servers, issuedAt: list.header.issuedAt,
            isExpired: list.header.expiresAt < now, isCurrent: failure == nil)
    }

    /// Nil when the kept copy is now the directory's current one.
    private func refresh() async -> LoadFailure? {
        do {
            do {
                try await fetchLists()
            } catch let failure as DirectoryListVerifier.Failure
                where failure == .signature || failure == .serial
            {
                // A list key may have been replaced between the two files,
                // so both are asked for once more.
                try await fetchLists()
            }
            return nil
        } catch let failure as DirectoryListVerifier.Failure {
            logger.error("a list was refused: \(String(describing: failure), privacy: .public)")
            return .unverified
        } catch {
            logger.notice(
                "the directory did not answer: \(String(describing: error), privacy: .private)")
            return .unreachable
        }
    }

    private func fetchLists() async throws {
        let fetchedKeys = try await fetch(.keys)
        try acceptKeys(fetchedKeys)
        let fetchedServers = try await fetch(.servers)
        try acceptServers(fetchedServers)
    }

    private func acceptKeys(_ envelope: Data) throws {
        let kept = keptKeySet()
        // The payload already accepted, whoever signed it this time, is no
        // replay; a new one has to have a higher serial.
        if let kept,
            let payload = try? verifier.signedPayload(of: envelope, trustedKeys: rootKeys),
            payload == kept.payload
        {
            return
        }
        _ = try verifier.keySet(
            envelope, rootKeys: rootKeys,
            acceptance: .new(after: kept?.header.serial ?? 0, now: now()))
        // Kept even when it leaves no key to trust: that is what makes a
        // revocation count.
        keep(envelope, of: .keys)
    }

    private func acceptServers(_ envelope: Data) throws {
        let listKeys = keptKeySet()?.trustedKeys(at: now()) ?? [:]
        let kept = keptList()
        if let kept,
            let payload = try? verifier.signedPayload(of: envelope, trustedKeys: listKeys),
            payload == kept.payload
        {
            // Its signatures may be new ones, from a key that outlives the
            // one that signed the kept copy.
            keep(envelope, of: .servers)
            return
        }
        _ = try verifier.serverList(
            envelope, listKeys: listKeys,
            acceptance: .new(after: kept?.header.serial ?? 0, now: now()))
        keep(envelope, of: .servers)
    }

    private func fetch(_ list: DirectoryListName) async throws -> Data {
        let url = Self.lists.appending(path: "\(list.rawValue).json")
        do {
            let (data, response) = try await fetcher.get(
                url, limit: DirectoryListVerifier.maximumEnvelopeBytes, followsRedirects: false)
            guard response.statusCode == 200 else { throw DirectoryFetchFailure.invalidResponse }
            return data
        } catch DirectoryFetchFailure.tooLarge {
            throw DirectoryListVerifier.Failure.tooLarge
        }
    }

    // MARK: - The kept copies

    private func keptKeySet() -> DirectoryListVerifier.KeySet? {
        guard let envelope = kept(.keys) else { return nil }
        guard let keys = try? verifier.keySet(envelope, rootKeys: rootKeys, acceptance: .kept)
        else {
            keep(nil, of: .keys)
            return nil
        }
        return keys
    }

    private func keptList() -> DirectoryListVerifier.ServerList? {
        guard let envelope = kept(.servers) else { return nil }
        let listKeys = keptKeySet()?.trustedKeys(at: now()) ?? [:]
        guard
            let list = try? verifier.serverList(envelope, listKeys: listKeys, acceptance: .kept)
        else {
            logger.notice("the kept list is no longer signed by a trusted key and was dropped")
            keep(nil, of: .servers)
            return nil
        }
        return list
    }

    private func kept(_ list: DirectoryListName) -> Data? {
        if !hasReadStorage {
            hasReadStorage = true
            for name in DirectoryListName.allCases { envelopes[name] = storage.envelope(of: name) }
        }
        return envelopes[list]
    }

    private func keep(_ envelope: Data?, of list: DirectoryListName) {
        guard envelopes[list] != envelope else { return }
        envelopes[list] = envelope
        storage.keep(envelope, of: list)
    }

    // MARK: - Joining

    private struct Instance: Decodable {
        var registrations: Registrations

        struct Registrations: Decodable {
            var enabled: Bool
            var url: String?

            enum CodingKeys: String, CodingKey { case enabled, url }

            init(from decoder: any Decoder) throws {
                let content = try decoder.container(keyedBy: CodingKeys.self)
                enabled = try content.decode(Bool.self, forKey: .enabled)
                url = try? content.decodeIfPresent(String.self, forKey: .url)
            }
        }
    }

    /// Asks `server` whether it takes new accounts right now. The list is
    /// hours old at best, and a server fills up in between.
    public func signup(at server: DirectoryServer) async -> Signup {
        // The second address is a Nextcloud without the rewrite rules
        // (`ServerProbe.candidates`).
        for path in ["api/v2/instance", "index.php/apps/social/api/v2/instance"] {
            guard let url = URL(string: "https://\(server.domain)/\(path)"),
                let (data, response) = try? await fetcher.get(
                    url, limit: Self.maximumInstanceBytes, followsRedirects: true)
            else { return .unreachable }
            guard response.statusCode == 200,
                let instance = try? JSONDecoder().decode(Instance.self, from: data)
            else { continue }
            guard instance.registrations.enabled else { return .closed }
            return .open(
                page: instance.registrations.url.flatMap {
                    Self.signupPage($0, on: server.domain)
                })
        }
        return .unreachable
    }

    /// `text` when it is a page on `domain` itself, over https. A server
    /// cannot send somebody who chose it to another one.
    static func signupPage(_ text: String, on domain: String) -> URL? {
        guard let url = DirectoryServer.secureURL(text), url.host()?.lowercased() == domain,
            url.port == nil || url.port == 443
        else { return nil }
        return url
    }
}
