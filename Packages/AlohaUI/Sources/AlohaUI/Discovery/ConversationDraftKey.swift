// SPDX-License-Identifier: MIT

import Foundation

/// One account's unsent draft and retry key for one direct-message thread.
///
/// A conversation id is only meaningful on the server it came from. Scoping
/// the key to the account keeps two accounts' threads with the same id apart,
/// and lets a send that finishes after an account switch write only to the
/// account it was sent from.
struct ConversationDraftKey: Hashable {
    let accountID: UUID
    let conversationID: String
}
