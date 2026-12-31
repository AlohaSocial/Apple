// SPDX-License-Identifier: MIT

#if DEBUG
    import CryptoKit
    import Foundation

    /// An Aloha Directory that signs its own list, for the mock server: one
    /// server that answers (the mock itself), one that does not.
    public enum MockDirectory {
        private static let root = Curve25519.Signing.PrivateKey()
        private static let list = Curve25519.Signing.PrivateKey()

        /// What a `ServerDirectory` has to be given to trust this one.
        public static let rootKeys = [
            "mock-root": root.publicKey.rawRepresentation.base64URLEncodedString()
        ]

        static func answer(to url: URL, host: String) -> Data? {
            let issued = Date().addingTimeInterval(-3600).formatted(.iso8601)
            switch url.lastPathComponent {
            case "keys.json":
                return sign(
                    [
                        "list": "keys", "version": 1, "serial": 1, "issued_at": issued,
                        "keys": [
                            [
                                "kid": "mock-list", "alg": "Ed25519", "status": "active",
                                "public_key": list.publicKey.rawRepresentation
                                    .base64URLEncodedString(),
                            ]
                        ],
                    ], with: root, kid: "mock-root")
            case "servers.json":
                return sign(
                    [
                        "list": "servers", "version": 1, "serial": 1, "issued_at": issued,
                        "entries": [
                            entry(
                                host, name: "Example Social", state: "featured",
                                worksWithBluesky: true),
                            entry(
                                "quiet.example", name: "Quiet Corner", state: "listed",
                                worksWithBluesky: false),
                        ],
                    ], with: list, kid: "mock-list")
            default:
                return nil
            }
        }

        private static func entry(
            _ domain: String, name: String, state: String, worksWithBluesky: Bool
        ) -> [String: Any] {
            [
                "domain": domain, "name": name, "state": state, "weight": 1, "balance": 1,
                "description": "A friendly server for people in Hamburg and everybody else.",
                "languages": ["en", "de"],
                "region": ["hosting": "DE", "operator_seat": "NL"],
                "operator": ["name": "Example e.V.", "website": "https://example.org/"],
                "moderation": ["moderators": 4, "response_hours": 24],
                "terms_url": "https://\(domain)/terms",
                "privacy_url": "https://\(domain)/privacy",
                "rules": ["Be kind.", "No spam."], "min_age": 16,
                "signup": [
                    "mode": "approval", "email_required": true, "state": "open",
                    "capacity": "plenty",
                ],
                "account": ["storage_mb": 2048],
                "atproto": ["enabled": worksWithBluesky],
            ]
        }

        private static func sign(
            _ payload: [String: Any], with key: Curve25519.Signing.PrivateKey, kid: String
        ) -> Data? {
            guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
                let signature = try? key.signature(for: bytes)
            else { return nil }
            return try? JSONSerialization.data(withJSONObject: [
                "payload": bytes.base64URLEncodedString(),
                "signatures": [
                    [
                        "kid": kid, "alg": "Ed25519",
                        "sig": signature.base64URLEncodedString(),
                    ]
                ],
            ])
        }
    }
#endif
