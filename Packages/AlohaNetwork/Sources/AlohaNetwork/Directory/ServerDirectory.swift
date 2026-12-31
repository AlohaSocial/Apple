// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import OSLog

/// The Aloha Directory's list of servers, for somebody who has no account yet
/// (docs/03 §8).
///
/// Asked only when somebody looks for a server. The request carries nothing
/// about them.
public actor ServerDirectory {
    /// Where the same servers can be browsed.
    public static let website = URL(string: "https://directory.aloha.social/")!

    /// The directory's offline keys.
    public static let rootKeys = [
        "aloha-root-2026": "ZO7uwcJAyHOrjodIZ3YkovSB5XbcX4num7El5qkBe0o"
    ]

    public enum Failure: Error, Sendable {
        case unavailable
    }

    /// The largest file the directory asks its clients to take.
    private static let maximumSize = 8_000_000
    /// A list older than this is no longer good enough to recommend servers from.
    private static let maximumAge: TimeInterval = 90 * 24 * 60 * 60

    /// The files as they were signed. They are checked again on every use, so
    /// a list whose key has been revoked since is dropped.
    private struct Kept: Codable {
        var keys: Data?
        var keysTag: String?
        var servers: Data?
        var serversTag: String?
    }

    private let transport: any HTTPTransport
    private let roots: SignedList.Keys
    private let file: URL?
    private let now: @Sendable () -> Date
    private var kept: Kept?
    private let logger = Logger(subsystem: "social.aloha.app", category: "directory")

    /// `file` keeps the signed lists between launches; nil keeps nothing.
    public init(
        transport: any HTTPTransport, roots: [String: String] = ServerDirectory.rootKeys,
        file: URL? = ServerDirectory.defaultFile, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.roots = roots.compactMapValues(SignedList.publicKey)
        self.file = file
        self.now = now
    }

    public static var defaultFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "server-directory.json")
    }

    /// The newest list that can be trusted. When the directory cannot be
    /// reached, the kept one serves until it is too old.
    public func servers() async throws -> ServerList {
        var kept = kept ?? read()
        let list = await refresh(&kept)
        self.kept = kept
        write(kept)
        guard let list, now().timeIntervalSince(list.issuedAt) <= Self.maximumAge else {
            throw Failure.unavailable
        }
        return list
    }

    private func refresh(_ kept: inout Kept) async -> ServerList? {
        var keys = kept.keys.flatMap {
            try? SignedList.keys(in: $0, signedBy: roots, now: now(), isKept: true)
        }
        if keys == nil { (kept.keys, kept.keysTag) = (nil, nil) }
        if let (data, tag) = await fetch("keys.json", unless: kept.keysTag) {
            do {
                let fresh = try SignedList.keys(in: data, signedBy: roots, now: now())
                if keys.map({ fresh.serial > $0.serial }) ?? true {
                    keys = fresh
                    (kept.keys, kept.keysTag) = (data, tag)
                }
            } catch {
                logger.error("refused keys.json: \(String(describing: error), privacy: .public)")
            }
        }
        guard let keys else { return nil }

        var list = kept.servers.flatMap {
            try? SignedList.servers(in: $0, signedBy: keys.keys, now: now(), isKept: true)
        }
        if list == nil { (kept.servers, kept.serversTag) = (nil, nil) }
        if let (data, tag) = await fetch("servers.json", unless: kept.serversTag) {
            do {
                let fresh = try SignedList.servers(in: data, signedBy: keys.keys, now: now())
                // An older list than the kept one is a replay.
                if list.map({ fresh.serial > $0.serial }) ?? true {
                    list = fresh
                    (kept.servers, kept.serversTag) = (data, tag)
                }
            } catch {
                logger.error("refused servers.json: \(String(describing: error), privacy: .public)")
            }
        }
        return list
    }

    /// The file and its tag, or nil when it has not changed since `tag` or
    /// could not be fetched.
    private func fetch(_ name: String, unless tag: String?) async -> (Data, String?)? {
        var request = URLRequest(url: Self.website.appending(path: "lists/v1/\(name)"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Named, or URLSession fills in the person's own languages.
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 20
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        guard let (data, response) = try? await transport.sendFailingFast(request),
            response.statusCode == 200, data.count <= Self.maximumSize
        else { return nil }
        return (data, response.value(forHTTPHeaderField: "ETag"))
    }

    private func read() -> Kept {
        guard let file, let data = try? Data(contentsOf: file),
            let kept = try? JSONDecoder().decode(Kept.self, from: data)
        else { return Kept() }
        return kept
    }

    /// Best effort: without the file the list is fetched again next time.
    private func write(_ kept: Kept) {
        guard let file, let data = try? JSONEncoder().encode(kept) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
