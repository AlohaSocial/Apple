// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import CryptoKit
import Foundation

/// Finds the notification a push from Nextcloud's proxy is about.
///
/// The push carries a sentence and a hash, not the notification's id. Taking
/// the newest notification instead put one person's words under another's
/// name when two things happened at once, and Reply answered the wrong post.
/// So a push is matched on what it does tell, and where that leaves a doubt
/// it stays the bare sentence, which is never wrong.
public enum PushMatch {
    /// How many notifications are looked through.
    public static let candidateCount = 10

    /// How old a notification may be and still be the one a push announces,
    /// where only the sentence speaks for it. A push arrives within seconds.
    static let window: TimeInterval = 120

    /// - Parameter announced: the ids earlier pushes were matched to
    ///   (`NotificationAlert.pushAnnounced`): not news a second time.
    public static func notification(
        for payload: NextcloudPushPayload, among candidates: [MastodonNotification],
        announced: Set<String> = [], now: Date = Date()
    ) -> MastodonNotification? {
        if let id = payload.id?.lowercased(),
            let exact = candidates.first(where: { objectIDs(of: $0).contains(id) })
        {
            return exact
        }
        guard let sentence = payload.subject else { return nil }
        // The sentence is in the person's language, so what it says happened
        // cannot be read from it, only who did it. Somebody who did two
        // things just now leaves it open which one this is.
        let recent = candidates.filter {
            now.timeIntervalSince($0.createdAt) < window && names($0.account, in: sentence)
        }
        guard recent.count == 1, let match = recent.first, !announced.contains(match.id)
        else { return nil }
        return match
    }

    /// What Social files this notification under in Nextcloud: the SHA-1 of
    /// its own name for it (`NotificationService::objectId`), which is made
    /// of the post's `uri` for the kinds that matter most. A mention's also
    /// names who was mentioned, and the push does not say as whom this
    /// account is known, so each person the post mentions is tried.
    static func objectIDs(of notification: MastodonNotification) -> Set<String> {
        guard let status = notification.status, !status.uri.isEmpty else { return [] }
        let names: [String] =
            switch notification.type {
            case .favourite: ["\(status.uri)/notification+like"]
            case .reblog: ["\(status.uri)/notification+boost"]
            case .mention:
                status.mentions.compactMap(\.url).map {
                    "\(status.uri)/notification+mention/"
                        + hex(Insecure.MD5.hash(data: Data($0.absoluteString.utf8)))
                }
            default: []
            }
        return Set(names.map { hex(Insecure.SHA1.hash(data: Data($0.utf8))) })
    }

    private static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the sentence names this person, by the name or the handle
    /// Social would use, and as a word of its own: "Al" is not in "Alice".
    static func names(_ account: Account, in sentence: String) -> Bool {
        [account.displayName, account.acct, account.username].contains { name in
            guard !name.isEmpty else { return false }
            var rest = sentence[...]
            while let range = rest.range(of: name) {
                let before = sentence[..<range.lowerBound].last
                let after = sentence[range.upperBound...].first
                if !continuesName(before), !continuesName(after) { return true }
                rest = sentence[range.upperBound...]
            }
            return false
        }
    }

    private static func continuesName(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || "@_-".contains(character)
    }
}
