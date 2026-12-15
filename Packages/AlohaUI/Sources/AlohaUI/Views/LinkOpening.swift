// SPDX-License-Identifier: MIT

import AlohaHTML
import Foundation
import SwiftUI

#if canImport(UIKit) && !os(watchOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// Where a link in a post opens.
///
/// A web page opens over the app, in the system's in-app browser, so
/// reading it is a detour rather than leaving the timeline behind; the
/// reader can ask for the browser instead. On the Mac every link opens in
/// the browser, which is what a Mac reader expects.
///
/// Every link that came from somebody else — a post, a card, a profile, the
/// app a post was written with — opens through here, because its address is
/// the sender's to choose (`LinkSafety`): anything that is not a web page is
/// shown in full and asked about before it goes to the system, and the
/// app's own links never open from content.
enum LinkOpening {
    /// Device-wide rather than per account: it is about this reader's
    /// browser, not about any one server.
    static let externalKey = "aloha.opensLinksExternally"

    static func prefersInApp(_ url: URL, externally: Bool) -> Bool {
        guard !externally, let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    /// A link from content, opened through the view's `openURL`.
    @MainActor
    static func open(_ url: URL, with action: OpenURLAction) {
        guarded(url) { url in
            let externally = UserDefaults.standard.bool(forKey: externalKey)
            action(url, prefersInApp: prefersInApp(url, externally: externally))
        }
    }

    /// A link from content, handed to `open` once it passes: at once for a
    /// web page, after a yes for anything else, never for the refused.
    @MainActor
    static func guarded(_ url: URL, open: @escaping @MainActor (URL) -> Void) {
        switch LinkSafety.disposition(for: url) {
        case .open: open(url)
        case .confirm: confirm(url) { open(url) }
        case .refuse: break
        }
    }

    /// Asks with the platform's own alert, from whatever is in front — a
    /// sheet included — so a link anywhere can ask without each screen
    /// carrying a dialog of its own.
    @MainActor
    private static func confirm(_ url: URL, then open: @escaping @MainActor () -> Void) {
        let title = String(
            localized: "Open this link?",
            bundle: .module, comment: "Confirmation before a link opens another app")
        let message = String(
            localized: "This link opens another app:\n\(url.absoluteString)",
            bundle: .module,
            comment: "Confirmation before a link opens another app; the full address follows")
        let confirm = String(
            localized: "Open link", bundle: .module,
            comment: "Confirmation before a link opens another app")
        let cancel = String(
            localized: "Cancel", bundle: .module,
            comment: "Confirmation before a link opens another app")

        #if canImport(UIKit) && !os(watchOS)
            guard
                let window = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive })?
                    .keyWindow,
                var presenter = window.rootViewController
            else { return }
            // The root is busy while it presents a sheet: ask from the top.
            while let presented = presenter.presentedViewController { presenter = presented }
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: cancel, style: .cancel))
            alert.addAction(UIAlertAction(title: confirm, style: .default) { _ in open() })
            presenter.present(alert, animated: true)
        #elseif canImport(AppKit)
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            // Cancel first, so Return does not open what was not read.
            alert.addButton(withTitle: cancel)
            alert.addButton(withTitle: confirm)
            let answer: (NSApplication.ModalResponse) -> Void = { response in
                if response == .alertSecondButtonReturn { open() }
            }
            if let window = NSApplication.shared.keyWindow {
                alert.beginSheetModal(for: window, completionHandler: answer)
            } else {
                answer(alert.runModal())
            }
        #else
            // Nothing to ask with, so the link stays shut.
            _ = (title, message, confirm, cancel, open)
        #endif
    }
}
