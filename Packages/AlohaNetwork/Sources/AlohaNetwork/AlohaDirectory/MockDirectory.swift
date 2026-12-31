// SPDX-License-Identifier: MIT

// Debug builds only, like `MockAPIServer`.
#if DEBUG
    import CryptoKit
    import Foundation
    import Synchronization

    /// Keeps the lists for as long as the process runs.
    public final class MemoryDirectoryListStorage: DirectoryListStorage {
        private let envelopes: Mutex<[DirectoryListName: Data]>

        public init(_ envelopes: [DirectoryListName: Data] = [:]) {
            self.envelopes = Mutex(envelopes)
        }

        public func envelope(of list: DirectoryListName) -> Data? {
            envelopes.withLock { $0[list] }
        }

        public func keep(_ envelope: Data?, of list: DirectoryListName) {
            envelopes.withLock { $0[list] = envelope }
        }
    }

    /// An Aloha Directory without a network, for the screen tours. It signs its
    /// lists with keys made up at launch, so the app verifies them exactly as
    /// it does the real ones, and no list signed with a test key ships.
    public struct MockDirectory: DirectoryFetching {
        public enum Scenario: Sendable, Hashable {
            case listed
            case empty
            case unreachable
        }

        private let scenario: Scenario
        private let root = Curve25519.Signing.PrivateKey()
        private let listKey = Curve25519.Signing.PrivateKey()

        public init(_ scenario: Scenario = .listed) {
            self.scenario = scenario
        }

        public func makeDirectory() -> AlohaDirectory {
            AlohaDirectory(
                fetcher: self, storage: MemoryDirectoryListStorage(),
                rootKeys: ["mock-root": root.publicKey.rawRepresentation.base64URLEncodedString()])
        }

        public func get(
            _ url: URL, limit: Int, followsRedirects: Bool
        ) async throws -> (Data, HTTPURLResponse) {
            if scenario == .unreachable { throw URLError(.notConnectedToInternet) }
            let body: Data? =
                switch (url.host(), url.lastPathComponent) {
                case (AlohaDirectory.website.host(), "keys.json"): try keys()
                case (AlohaDirectory.website.host(), "servers.json"): try servers()
                case (let host?, "instance"): try instance(host)
                default: nil
                }
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"])
            else { throw DirectoryFetchFailure.invalidResponse }
            return (body ?? Data(), response)
        }

        // MARK: - The files

        private func keys() throws -> Data {
            try signed(
                [
                    "list": "keys",
                    "keys": [
                        [
                            "alg": "Ed25519", "kid": "mock-list", "status": "active",
                            "public_key": listKey.publicKey.rawRepresentation
                                .base64URLEncodedString(),
                        ]
                    ],
                ], by: root, id: "mock-root")
        }

        private func servers() throws -> Data {
            try signed(
                ["list": "servers", "entries": scenario == .empty ? [] : Self.entries],
                by: listKey, id: "mock-list")
        }

        private func signed(
            _ content: [String: Any], by key: Curve25519.Signing.PrivateKey, id: String
        ) throws -> Data {
            let now = Date()
            var payload = content
            payload["version"] = 1
            payload["serial"] = 1
            payload["issued_at"] = now.formatted(.iso8601)
            payload["expires_at"] = now.addingTimeInterval(30 * 24 * 60 * 60).formatted(.iso8601)
            let bytes = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
            let signature = try key.signature(for: bytes)
            return try JSONSerialization.data(withJSONObject: [
                "payload": bytes.base64URLEncodedString(),
                "signatures": [
                    ["kid": id, "alg": "Ed25519", "sig": signature.base64URLEncodedString()]
                ],
            ])
        }

        /// `reef.example.net` has filled up since the list was made.
        private func instance(_ host: String) throws -> Data {
            let isOpen = host != "reef.example.net"
            return try JSONSerialization.data(withJSONObject: [
                "domain": host,
                "registrations": [
                    "enabled": isOpen,
                    "url": isOpen ? "https://\(host)/apps/social/signup" : NSNull(),
                ] as [String: Any],
            ])
        }

        private static var entries: [[String: Any]] {
            [
                entry(
                    "atelier.example.com", "Atelier",
                    "For people who draw, paint, print and build, and like to talk about it.",
                    languages: ["fr", "en"], country: "FR", capacity: "few", bluesky: true),
                entry(
                    "full.example.org", "Full House",
                    "A small server for a small town.", languages: ["en"], country: "US",
                    capacity: "full", state: "full", signup: "closed", bluesky: false),
                entry(
                    "hallo.example.org", "Hallo Hamburg",
                    "A friendly general-purpose server for people in Hamburg and around it.",
                    languages: ["de", "en"], country: "DE", mode: "approval", capacity: "plenty",
                    state: "featured", bluesky: true),
                entry(
                    "reef.example.net", "The Reef",
                    "Divers, sailors and everybody else who would rather be at sea.",
                    languages: ["en"], country: "NL", capacity: "some", bluesky: false),
            ]
        }

        private static func entry(
            _ domain: String, _ name: String, _ description: String, languages: [String],
            country: String, mode: String = "open", capacity: String, state: String = "listed",
            signup: String = "open", bluesky: Bool
        ) -> [String: Any] {
            [
                "domain": domain, "name": name, "description": description,
                "long_description": "We are a small association.\nEveryone is welcome.",
                "languages": languages, "region": ["hosting": country],
                "operator": ["name": "Example e.V."], "min_age": 16,
                "terms_url": "https://\(domain)/terms", "privacy_url": "https://\(domain)/privacy",
                "signup": ["mode": mode, "state": signup, "capacity": capacity],
                "atproto": ["enabled": bluesky], "state": state, "weight": 1, "balance": 1,
            ]
        }
    }
#endif
