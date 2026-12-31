// SPDX-License-Identifier: MIT

import AlohaModels
import CryptoKit
import Foundation

/// Reading the directory's signed files (`docs/lists.md` of the
/// aloha-directory repository).
///
/// What is trusted is the signature, never where a file came from: a root key
/// pinned in the app signs `keys.json`, and a key named there signs
/// `servers.json`. The signature covers the payload's exact bytes, so it is
/// checked before anything in them is read.
enum SignedList {
    /// Key id to public key.
    typealias Keys = [String: Curve25519.Signing.PublicKey]

    struct KeySet: Sendable {
        var serial: Int
        var keys: Keys
    }

    enum Failure: Error {
        case unsigned
        case unknownFormat
        case fromTheFuture
    }

    /// How far ahead of this device's clock a list may have been issued.
    private static let clockSkew: TimeInterval = 5 * 60

    private struct Envelope: Decodable {
        var payload: String
        var signatures: [Signature]

        struct Signature: Decodable {
            var kid: String
            var alg: String
            var sig: String
        }
    }

    private struct Header: Decodable {
        var list: String
        var version: Int
        var serial: Int
        var issuedAt: Date

        enum CodingKeys: String, CodingKey {
            case list, version, serial
            case issuedAt = "issued_at"
        }
    }

    private struct KeysPayload: Decodable {
        var keys: [Key]

        struct Key: Decodable {
            var kid: String
            var alg: String
            var publicKey: String
            var status: String
            var notAfter: Date?

            enum CodingKeys: String, CodingKey {
                case kid, alg, status
                case publicKey = "public_key"
                case notAfter = "not_after"
            }
        }
    }

    private struct ServersPayload: Decodable {
        /// One entry this version cannot read must not hide the others.
        var entries: LossyArray<DirectoryServer>
    }

    /// The active keys of a key set signed by one of `roots`.
    ///
    /// `isKept` is for a file accepted before. Its date was judged then: a
    /// clock set back since must not drop it, and with it the serial that
    /// keeps older files out.
    static func keys(
        in file: Data, signedBy roots: Keys, now: Date, isKept: Bool = false
    ) throws -> KeySet {
        let (header, payload) = try open(
            file, list: "keys", signedBy: roots, now: now, isKept: isKept)
        var keys: Keys = [:]
        for key in try AlohaJSON.decoder.decode(KeysPayload.self, from: payload).keys
        where key.alg == "Ed25519" && key.status == "active" {
            if let notAfter = key.notAfter, notAfter <= now { continue }
            keys[key.kid] = publicKey(key.publicKey)
        }
        return KeySet(serial: header.serial, keys: keys)
    }

    /// The servers of a list signed by one of `keys`; `isKept` as above.
    static func servers(
        in file: Data, signedBy keys: Keys, now: Date, isKept: Bool = false
    ) throws -> ServerList {
        let (header, payload) = try open(
            file, list: "servers", signedBy: keys, now: now, isKept: isKept)
        let entries = try AlohaJSON.decoder.decode(ServersPayload.self, from: payload).entries
        return ServerList(
            serial: header.serial, issuedAt: header.issuedAt, servers: entries.elements)
    }

    static func publicKey(_ base64URL: String) -> Curve25519.Signing.PublicKey? {
        guard let raw = Data(base64URLEncoded: base64URL) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    private static func open(
        _ file: Data, list: String, signedBy keys: Keys, now: Date, isKept: Bool
    ) throws -> (Header, Data) {
        let envelope = try AlohaJSON.decoder.decode(Envelope.self, from: file)
        guard let payload = Data(base64URLEncoded: envelope.payload),
            envelope.signatures.contains(where: { signature in
                guard signature.alg == "Ed25519", let key = keys[signature.kid],
                    let bytes = Data(base64URLEncoded: signature.sig)
                else { return false }
                return key.isValidSignature(bytes, for: payload)
            })
        else { throw Failure.unsigned }

        let header = try AlohaJSON.decoder.decode(Header.self, from: payload)
        guard header.list == list, header.version == 1 else { throw Failure.unknownFormat }
        guard isKept || header.issuedAt <= now.addingTimeInterval(clockSkew) else {
            throw Failure.fromTheFuture
        }
        return (header, payload)
    }
}
