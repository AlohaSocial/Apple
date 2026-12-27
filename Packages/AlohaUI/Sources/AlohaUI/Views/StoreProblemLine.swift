// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaStore
import SwiftUI

/// One quiet line under a window whose accounts could not be read.
///
/// The app then runs on an empty store, and shows the sign-in screen: without
/// this it looks as though everything had been deleted.
struct StoreProblemLine: ViewModifier {
    @Environment(\.alohaPalette) private var palette

    let problem: StoreContainer.Fallback?

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if let problem {
                AlohaErrorStrip(
                    message: Self.message(for: problem),
                    title: String(
                        localized: "Your accounts and drafts are still here.",
                        bundle: .module, comment: "Store recovery banner title"),
                    tone: .attention
                )
                .padding(.horizontal, AlohaMetrics.space3)
                .padding(.vertical, AlohaMetrics.space2)
                .background(palette.background)
            }
        }
    }

    /// What happened, that nothing is lost, and what helps.
    static func message(for problem: StoreContainer.Fallback) -> String {
        switch problem {
        case .outOfSpace:
            String(
                localized:
                    "This device is almost full, so your accounts and drafts couldn't be opened. They are still here. Free up some space, then open Aloha Social again.",
                bundle: .module, comment: "Line under the window when the app's data can't be read")
        case .newerVersion:
            String(
                localized:
                    "Your accounts and drafts were saved by a newer version of Aloha Social. Update the app to see them.",
                bundle: .module, comment: "Line under the window when the app's data can't be read")
        case .noStoreYet, .unreadable, .unopenable:
            String(
                localized:
                    "Your accounts and drafts couldn't be opened. They are still on this device. Close Aloha Social and open it again.",
                bundle: .module, comment: "Line under the window when the app's data can't be read")
        }
    }
}
