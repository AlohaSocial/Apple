// SPDX-License-Identifier: MIT

import AlohaModels
import CryptoKit
import Foundation

/// The signed files of the Aloha Directory this app reads.
public enum DirectoryListName: String, Sendable, CaseIterable {
    case keys, servers
}

/// The keys every other key of the directory is trusted through, pinned in
/// the app: key id to base64url Ed25519 public key.
public enum DirectoryRootKeys {
    public static let aloha = ["aloha-root-2026": "ZO7uwcJAyHOrjodIZ3YkovSB5XbcX4num7El5qkBe0o"]
}

/// Checks the signed lists of the Aloha Directory as its `docs/lists.md`
/// prescribes: the signature covers the exact bytes of the decoded payload,
/// and nothing in the payload is read before one from a trusted key verified.
///
/// Keeps no state. The last accepted serial is passed in; what is kept
/// between loads, and when it is dropped, is `AlohaDirectory`'s part.
struct DirectoryListVerifier: Sendable {
    enum Failure: Error, Equatable {
        case tooLarge
        case malformed
        /// No signature from a trusted key verified.
        case signature
        /// Another list, or a version of the format this app does not know.
        case wrongList
        /// Not newer than the list already accepted: a replay.
        case serial
        case issuedInTheFuture
    }

    static let maximumEnvelopeBytes = 8_000_000
    private static let maximumSignatures = 8
    private static let clockSkew: TimeInterval = 300

    /// What both files say about themselves.
    struct Header: Sendable, Equatable {
        var serial: Int
        var issuedAt: Date
        var expiresAt: Date
    }

    struct KeySet: Sendable {
        var header: Header
        /// The exact signed bytes.
        var payload: Data
        fileprivate var keys: [Key]

        struct Key: Sendable {
            var id: String
            var publicKey: String
            var notAfter: Date?
        }

        /// The keys a list may be signed with at `now`. Empty once every key
        /// has been revoked, which is an answer rather than an error.
        func trustedKeys(at now: Date) -> [String: String] {
            var trusted: [String: String] = [:]
            for key in keys where key.notAfter.map({ $0 > now }) ?? true {
                trusted[key.id] = key.publicKey
            }
            return trusted
        }
    }

    struct ServerList: Sendable {
        var header: Header
        /// The exact signed bytes.
        var payload: Data
        var servers: [DirectoryServer]
    }

    /// Which rules of acceptance apply.
    enum Acceptance: Sendable {
        /// A copy accepted earlier, read back. Its signature is checked like
        /// any other; its serial and its date were judged when it was new.
        case kept
        /// A fetched copy, which has to be newer than `serial`.
        case new(after: Int, now: Date)
    }

    /// `keys.json`, against the pinned root keys.
    func keySet(
        _ envelope: Data, rootKeys: [String: String], acceptance: Acceptance
    ) throws -> KeySet {
        let payload = try signedPayload(of: envelope, trustedKeys: rootKeys)
        let header = try header(of: payload, list: .keys, acceptance: acceptance)
        guard let content = try? JSONDecoder().decode(KeysPayload.self, from: payload) else {
            throw Failure.malformed
        }
        let keys = try content.keys.filter { $0.alg == "Ed25519" && $0.status == "active" }.map {
            guard Self.publicKey($0.publicKey) != nil else { throw Failure.malformed }
            return KeySet.Key(id: $0.kid, publicKey: $0.publicKey, notAfter: $0.notAfter)
        }
        return KeySet(header: header, payload: payload, keys: keys)
    }

    /// `servers.json`, against the list keys of an accepted key set.
    func serverList(
        _ envelope: Data, listKeys: [String: String], acceptance: Acceptance
    ) throws -> ServerList {
        let payload = try signedPayload(of: envelope, trustedKeys: listKeys)
        let header = try header(of: payload, list: .servers, acceptance: acceptance)
        guard let content = try? JSONDecoder().decode(ServersPayload.self, from: payload) else {
            throw Failure.malformed
        }
        // One card per server, whatever the list repeats.
        var seen: Set<String> = []
        let servers = content.entries.elements.filter { seen.insert($0.domain).inserted }
        return ServerList(header: header, payload: payload, servers: servers)
    }

    // MARK: - The envelope

    private struct Envelope: Decodable {
        var payload: String
        var signatures: [Signature]

        struct Signature: Decodable {
            var kid: String
            var alg: String?
            var sig: String
        }
    }

    /// The payload's bytes, once a signature from one of `trustedKeys` covers
    /// them.
    func signedPayload(of envelope: Data, trustedKeys: [String: String]) throws -> Data {
        guard envelope.count <= Self.maximumEnvelopeBytes else { throw Failure.tooLarge }
        guard let signed = try? JSONDecoder().decode(Envelope.self, from: envelope),
            (1...Self.maximumSignatures).contains(signed.signatures.count),
            let payload = Self.base64URL(signed.payload)
        else { throw Failure.malformed }

        let isSigned = signed.signatures.contains { signature in
            guard signature.alg == "Ed25519",
                let key = trustedKeys[signature.kid].flatMap(Self.publicKey),
                let bytes = Self.base64URL(signature.sig)
            else { return false }
            return key.isValidSignature(bytes, for: payload)
        }
        guard isSigned else { throw Failure.signature }
        return payload
    }

    private static func publicKey(_ encoded: String) -> Curve25519.Signing.PublicKey? {
        base64URL(encoded).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
    }

    /// Strictly base64url without padding, in its one canonical spelling.
    private static func base64URL(_ text: String) -> Data? {
        guard
            !text.utf8.contains(where: {
                $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "=")
            }),
            let data = Data(base64URLEncoded: text),
            data.base64URLEncodedString() == text
        else { return nil }
        return data
    }

    // MARK: - The payload

    private struct HeaderPayload: Decodable {
        var list: String
        var version: Int
        var serial: Int
        var issuedAt: String
        var expiresAt: String

        enum CodingKeys: String, CodingKey {
            case list, version, serial
            case issuedAt = "issued_at"
            case expiresAt = "expires_at"
        }
    }

    private struct KeysPayload: Decodable {
        var keys: [Key]

        struct Key: Decodable {
            var kid: String
            var alg: String?
            var status: String?
            var publicKey: String
            var notAfter: Date?

            enum CodingKeys: String, CodingKey {
                case kid, alg, status
                case publicKey = "public_key"
                case notAfter = "not_after"
            }

            init(from decoder: any Decoder) throws {
                let key = try decoder.container(keyedBy: CodingKeys.self)
                kid = try key.decode(String.self, forKey: .kid)
                alg = try? key.decodeIfPresent(String.self, forKey: .alg)
                status = try? key.decodeIfPresent(String.self, forKey: .status)
                publicKey = try key.decode(String.self, forKey: .publicKey)
                if key.contains(.notAfter), try !key.decodeNil(forKey: .notAfter) {
                    // An end that cannot be read is not an end in the future.
                    notAfter =
                        (try? key.decode(String.self, forKey: .notAfter))
                        .flatMap(DateParsing.parse) ?? .distantPast
                }
            }
        }
    }

    private struct ServersPayload: Decodable {
        var entries: LossyArray<DirectoryServer>
    }

    private func header(
        of payload: Data, list: DirectoryListName, acceptance: Acceptance
    ) throws -> Header {
        guard let content = try? JSONDecoder().decode(HeaderPayload.self, from: payload) else {
            throw Failure.malformed
        }
        guard content.list == list.rawValue, content.version == 1 else { throw Failure.wrongList }
        guard content.serial >= 1, let issuedAt = DateParsing.parse(content.issuedAt),
            let expiresAt = DateParsing.parse(content.expiresAt)
        else { throw Failure.malformed }
        if case .new(let serial, let now) = acceptance {
            guard content.serial > serial else { throw Failure.serial }
            guard issuedAt <= now.addingTimeInterval(Self.clockSkew) else {
                throw Failure.issuedInTheFuture
            }
        }
        return Header(serial: content.serial, issuedAt: issuedAt, expiresAt: expiresAt)
    }
}
