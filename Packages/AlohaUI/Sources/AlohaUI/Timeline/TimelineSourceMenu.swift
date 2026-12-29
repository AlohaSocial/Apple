// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI
import TipKit

struct TimelineSourceMenu: ViewModifier {
    @Binding var source: TimelineSource
    /// For you is Nextcloud Social's; other servers have no such ranking.
    var offersForYou = false

    func body(content: Content) -> some View {
        #if os(tvOS) || os(watchOS)
            content
        #else
            content.toolbar {
                ToolbarItem(placement: .principal) {
                    TimelineScopeControl(selection: $source, offersForYou: offersForYou)
                }
                #if os(iOS) || os(macOS)
                    .sharedBackgroundVisibility(.hidden)
                #endif
            }
            .onChange(of: source) {
                TimelineSourceTip().invalidate(reason: .actionPerformed)
            }
        #endif
    }

    static func options(
        offersForYou: Bool
    ) -> [(source: TimelineSource, title: LocalizedStringResource)] {
        var options: [(source: TimelineSource, title: LocalizedStringResource)] = [
            (.home, LocalizedStringResource("My Feed", bundle: .module, comment: "Timeline source"))
        ]
        // Second, where the web app puts it.
        if offersForYou {
            options.append(
                (
                    .interests,
                    LocalizedStringResource("For you", bundle: .module, comment: "Timeline source")
                ))
        }
        options += [
            (.local, LocalizedStringResource("Local", bundle: .module, comment: "Timeline source")),
            (
                .federated,
                LocalizedStringResource("Global", bundle: .module, comment: "Timeline source")
            ),
        ]
        return options
    }
}
