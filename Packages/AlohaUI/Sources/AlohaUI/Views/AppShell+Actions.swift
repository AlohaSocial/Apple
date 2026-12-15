// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// What the shell does with a post row's actions, and with a link that
/// opens the app.
extension ThemedAppShell {
    // MARK: - Actions

    func handle(_ action: StatusRowAction, session: AccountSession) {
        switch action {
        case .open(let status):
            push(.thread(statusID: status.displayed.id))
        case .peek(let status):
            peeked = PeekedRoute(route: .thread(statusID: status.displayed.id))
        case .watch(let status):
            push(.video(statusID: status.displayed.id))
        case .openProfile(let account):
            push(.profile(accountID: account.id))
        case .openMedia(let status, let index):
            mediaPresentation = MediaPresentation(
                statusID: status.id, attachments: status.mediaAttachments, index: index)
        case .reply(let status, let draft):
            composing = ComposerPresentation(replyTo: status.displayed, draftText: draft)
        case .followLink(let link):
            switch link {
            case .mention(let accountID, let acct, _):
                push(accountID.map { Route.profile(accountID: $0) } ?? .handle(acct))
            case .hashtag(let name, _):
                push(.hashtag(name))
            case .web(let url):
                openLink(url, session: session)
            }
        case .openCard(let card):
            if let url = card.url {
                openLink(url, session: session)
            }
        case .report(let status):
            reportTarget = ReportTarget(
                account: status.displayed.account,
                status: status.id.isEmpty ? nil : status)
        case .share(let status):
            share(status)

        case .translate(let status):
            Task { await translator.translate(status, session: session) }

        case .edit(let status):
            Task {
                if let source = await StatusActions.source(of: status, session: session) {
                    editing = EditRequest(status: status.displayed, source: source)
                }
            }

        case .delete(let status):
            deleting = status.displayed

        case .redraft(let status):
            Task {
                if let source = await StatusActions.source(of: status, session: session) {
                    composing = ComposerPresentation(
                        redraft: .init(status: status.displayed, source: source))
                }
            }

        case .block(let account):
            confirming = ModerationRequest(account: account, kind: .block)

        case .mute(let account):
            confirming = ModerationRequest(account: account, kind: .mute)

        case .quote(let status):
            composing = ComposerPresentation(quoting: status.displayed)
        case .showDelivery(let status):
            sheet = .delivery(status.displayed)
        case .showEditHistory(let status):
            sheet = .editHistory(status.displayed)
        case .quoteControls(let status):
            sheet = .quoteControls(status.displayed)
        case .tagPeople(let status):
            sheet = .tagPeople(status.displayed)
        case .addToCollection(let status):
            sheet = .addToCollection(status.displayed)
        case .addToList(let account):
            sheet = .addToList(account)
        case .shareImage(let status):
            sheet = .shareImage(status)
        case .read(let status):
            sheet = .reader(status)

        default:
            Task { await StatusActions.perform(action, session: session) }
        }
    }

    /// The fallback for a `.share` that did not come from a `ShareLink`.
    /// Every button the app draws is a `ShareLink` now (`StatusShareLink`);
    /// this stays correct for anything that still sends the action.
    private func share(_ status: Status) {
        guard let url = status.displayed.url else { return }
        #if canImport(UIKit)
            let activity = UIActivityViewController(
                activityItems: [url], applicationActivities: nil)
            // This shell's own window: in Split View or Stage Manager every
            // window is in the foreground, and the first of them need not
            // be the one that asked.
            guard let window = hostWindow.window, var presenter = window.rootViewController
            else { return }
            // The root is busy while it presents a sheet, and a second
            // presentation from it fails without a word: present from the
            // top of the stack instead.
            while let presented = presenter.presentedViewController { presenter = presented }
            // On iPad the controller is a popover and UIKit raises without an
            // anchor. A centred, arrowless one is honest about having none.
            if let popover = activity.popoverPresentationController {
                popover.sourceView = window
                popover.sourceRect = CGRect(
                    x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            presenter.present(activity, animated: true)
        #elseif canImport(AppKit)
            let picker = NSSharingServicePicker(items: [url])
            guard let window = hostWindow.window, let view = window.contentView else { return }
            // Where the pointer is — over the menu item or button that asked —
            // rather than the content view's corner, where `.zero` put it.
            let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let anchor =
                view.bounds.contains(pointer)
                ? NSRect(origin: pointer, size: NSSize(width: 1, height: 1))
                : NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            picker.show(relativeTo: anchor, of: view, preferredEdge: .minY)
        #endif
    }

    /// A link in a post or a card: a fediverse post or profile opens here,
    /// looked up through the reading account's server; anything else, or
    /// anything that server cannot find in time, goes to the browser
    /// (docs/09 §10).
    func openLink(_ url: URL, session: AccountSession) {
        let client = session.client
        linkResolver.open(
            url, accountID: session.id,
            search: { link in
                try await client.decode(
                    SearchResults.self,
                    from: Endpoint.search.search(link.absoluteString, resolve: true, limit: 5))
            },
            onRoute: { route in
                // Looked up for one account; switched away from meanwhile,
                // the id names somebody else's post on the next server.
                guard environment.activeSession?.id == session.id else { return }
                push(route)
            },
            fallback: { openURL($0) })
    }

    /// Links that are not the fediverse's open in the browser on every
    /// platform. Without the AppKit branch a tap on a link did nothing on
    /// the Mac: the UIKit-only `open` compiled away and the action fell
    /// through silently, so no web content was reachable from a timeline there.
    /// A post's link can name any scheme, so `LinkOpening` asks before
    /// anything but a web page leaves the app.
    func openURL(_ url: URL) {
        LinkOpening.open(url, with: openURLAction)
    }

    func handle(_ url: URL) {
        // The browser fallback for sign-in comes back this way, and it is not
        // a navigation destination.
        if WebAuthenticator.shared.deliver(url) { return }

        // The composers are presented, not pushed (docs/09 §8): a link asking
        // for one is a request to open the sheet, which is what the
        // quick-compose widget and the Control Center controls do. The
        // system chose this window for the link, so this window answers it;
        // posted to every window, each one opened a composer.
        if let presentation = RouteResolver.presentation(for: url) {
            shellRequestAction(ShellRequest(presentation))
            return
        }

        guard let destination = RouteResolver.destination(for: url) else { return }
        // A Spotlight result or a widget row names its account; the post id
        // in it means nothing under another one.
        if let accountID = destination.accountID { switchAccount(to: accountID) }
        // The same decisions a route from anywhere else gets: a timeline
        // selects its tab, a root destination its tab or row.
        open(destination.route)
    }
}
