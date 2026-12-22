// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

/// Which of the person's accounts the post goes out as.
///
/// The composer opened as the window's account, and the only way to post as
/// another was to cancel, switch the whole window and start again — and a
/// share always went out as the active account. Now the account is a quiet
/// chooser above the words whenever more than one is signed in.
///
/// Moving the post rebinds it to the other account's session: its server's
/// limits, defaults, custom emoji and uploads. A reply or a quote is looked
/// up on the other server first, since a post id means nothing elsewhere, and
/// one that cannot be found from there — a followers-only post, a blocked
/// server — keeps the post where it was, with a word. Uploads cannot move
/// between servers: what a share handed over is sent again, and anything
/// picked in the composer has to be removed before the post can move, which
/// is simpler and safer than keeping copies of every picture on the device.
extension ComposerView {
    /// Every signed-in account that can post: one waiting for a fresh sign-in
    /// would only fail.
    var postingAccounts: [AccountSession] {
        environment.sessions.filter { !$0.needsReauthentication || $0.id == model.session.id }
    }

    var showsAccountChooser: Bool { postingAccounts.count > 1 }

    private var accountSwitchBlock: ComposerModel.AccountSwitchBlock? {
        model.accountSwitchBlock(reuploadable: Set(handedOver.keys))
    }

    /// The face and handle of the account writing, as a menu of the others.
    var accountChooser: some View {
        accountMenu { accountChooserLabel }
    }

    /// The accounts to choose from, behind `label`.
    func accountMenu<MenuLabel: View>(
        @ViewBuilder label: () -> MenuLabel
    ) -> some View {
        Menu {
            Section {
                ForEach(postingAccounts, id: \.id) { account in
                    Button {
                        Task { await switchAccount(to: account) }
                    } label: {
                        if account.id == model.session.id {
                            Label {
                                accountMenuTitle(account)
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        } else {
                            accountMenuTitle(account)
                        }
                    }
                    .disabled(account.id != model.session.id && accountSwitchBlock != nil)
                }
            } header: {
                if let block = accountSwitchBlock {
                    Self.blockReason(block)
                } else {
                    Text("Post as", bundle: .module, comment: "Composer account chooser heading")
                }
            }
        } label: {
            label()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isSwitchingAccount)
        .accessibilityLabel(
            Text(
                "Posting as \(model.session.snapshot.qualifiedHandle)", bundle: .module,
                comment: "Composer account chooser. The argument is the account's handle.")
        )
        .accessibilityHint(
            Text(
                "Choose another of your accounts to post from.", bundle: .module,
                comment: "Composer account chooser hint")
        )
        .help(Text("Post as", bundle: .module, comment: "Composer account chooser heading"))
    }

    private var accountChooserLabel: some View {
        HStack(spacing: AlohaMetrics.space2) {
            AvatarView(account: model.session.snapshot.asAccount, size: 22)
            Text(verbatim: model.session.snapshot.qualifiedHandle)
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .lineLimit(1)
            if isSwitchingAccount {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryLabel)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }

    private func accountMenuTitle(_ account: AccountSession) -> some View {
        // A title and a subtitle, the way a menu shows two lines.
        VStack {
            Text(verbatim: account.snapshot.bestDisplayName)
            Text(verbatim: account.snapshot.qualifiedHandle)
        }
    }

    /// Why the other accounts are greyed out.
    static func blockReason(_ block: ComposerModel.AccountSwitchBlock) -> Text {
        switch block {
        case .boundToPost:
            Text(
                "An edit stays with the account that posted it.", bundle: .module,
                comment: "Composer account chooser: editing or redrafting a post")
        case .media:
            Text(
                "Remove the media to post from another account.", bundle: .module,
                comment: "Composer account chooser: uploads belong to this account's server")
        case .busy:
            Text(
                "This post can't move to another account right now.", bundle: .module,
                comment:
                    "Composer account chooser: an upload, the post itself or the rest of a thread is still on its way"
            )
        }
    }

    /// Puts the post in a composer of `target`'s, sends again what a share
    /// handed over, and lets the old composer go with its draft.
    func switchAccount(to target: AccountSession) async {
        let previous = model
        guard target.id != previous.session.id, !isSwitchingAccount,
            previous.accountSwitchBlock(reuploadable: Set(handedOver.keys)) == nil
        else { return }
        isSwitchingAccount = true
        defer { isSwitchingAccount = false }
        accountSwitchError = nil

        let next: ComposerModel
        do {
            next = try await previous.moved(to: target)
        } catch ComposerModel.AccountSwitchError.contextNotFound {
            accountSwitchError = String(
                localized: "This post can't be found from \(target.snapshot.qualifiedHandle).",
                bundle: .module,
                comment:
                    "Moving a reply or quote to another account failed. The argument is the account's handle."
            )
            return
        } catch {
            accountSwitchError =
                LoadFailure.message(for: error)
                ?? String(
                    localized: "Couldn't switch accounts.", bundle: .module,
                    comment: "Moving the post to another account failed")
            return
        }
        // Something was attached, or the post sent, while the other server
        // was asked: the post stays where it is.
        guard model === previous,
            previous.accountSwitchBlock(reuploadable: Set(handedOver.keys)) == nil
        else { return }

        let carried = previous.attachments.compactMap { attachment in
            handedOver[attachment.id].map { (attachment, $0) }
        }
        let focalPoints = previous.focalPoints
        // One stretch of uploading, begun before the new composer is on
        // screen: Post pressed between two files would go out without the
        // ones still to come.
        await next.uploader.whileFetching {
            // A selection is a range in the old text's composer; start afresh.
            selection = nil
            model = next
            handedOver = [:]
            await previous.abandonAfterMove()

            for (old, source) in carried {
                guard let id = await Self.upload(source, with: next.uploader) else { continue }
                handedOver[id] = source
                if let description = old.description, !description.isEmpty {
                    await next.uploader.updateDescription(description, for: id)
                }
                if let point = focalPoints[old.id],
                    let attachment = next.uploader.attachments.first(where: { $0.id == id })
                {
                    await next.setFocalPoint(point, for: attachment)
                }
            }
        }
    }

    /// Sends one handed-over file up, and says which attachment it became —
    /// nil when the upload said why not.
    static func upload(
        _ attachment: PrefilledAttachment, with uploader: ComposerUploader
    ) async -> String? {
        let before = Set(uploader.attachments.map(\.id))
        switch attachment.source {
        case .data(let data):
            await uploader.add(
                data: data, filename: attachment.filename, mimeType: attachment.mimeType)
        case .file(let url):
            await uploader.add(
                fileAt: url, filename: attachment.filename, mimeType: attachment.mimeType)
        }
        return uploader.attachments.first { !before.contains($0.id) }?.id
    }
}
