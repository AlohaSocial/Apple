// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

#if os(macOS) || os(iOS)
    /// Direct messages where there is room for two columns: the conversations
    /// down the left, the one being read beside them, the way Messages and
    /// Mail are laid out.
    ///
    /// On a phone a conversation is pushed over the list, because there is
    /// room for one of them. A Mac window pushed the same way showed a list a
    /// third of the window wide in the middle of nothing, and then replaced
    /// it; an iPad did the same thing one column further in, and every tap on
    /// a conversation threw the list away. Both views are the ones every
    /// platform uses; only where the conversation opens differs.
    struct ConversationsSplitView: View {
        @Environment(\.alohaPalette) private var palette

        let session: AccountSession
        let onAction: (StatusRowAction) -> Void
        @Binding var selected: Conversation?
        @Binding var drafts: [ConversationDraftKey: String]
        @Binding var sendKeys: [ConversationDraftKey: RetryKey]

        var body: some View {
            HStack(spacing: 0) {
                ConversationsView(session: session, onAction: onAction) { route in
                    if case .conversation(let conversation) = route { selected = conversation }
                }
                .frame(minWidth: 280, idealWidth: 340, maxWidth: 380)

                Divider()
                    .ignoresSafeArea()

                Group {
                    if let selected {
                        let key = ConversationDraftKey(
                            accountID: session.id, conversationID: selected.id)
                        ConversationThreadView(
                            conversation: selected, session: session, onAction: onAction,
                            draft: Binding(
                                get: { drafts[key] ?? "" },
                                set: { drafts[key] = $0 }),
                            sendKey: Binding(
                                get: { sendKeys[key] ?? RetryKey() },
                                set: { sendKeys[key] = $0 })
                        )
                        // A different conversation is a different screen: its
                        // messages are not the last one's, while its draft and
                        // idempotency key are kept by the shell for this
                        // account and conversation.
                        .id(selected.id)
                    } else {
                        ContentUnavailableView {
                            Label {
                                Text(
                                    "No conversation selected",
                                    bundle: .module, comment: "Direct messages placeholder")
                            } icon: {
                                Image(systemName: AlohaSymbol.directMessage)
                            }
                        } description: {
                            Text(
                                "Choose a conversation on the left, or start a new one.",
                                bundle: .module, comment: "Direct messages placeholder detail")
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background)
            }
        }
    }
#endif
