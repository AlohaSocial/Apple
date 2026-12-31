// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// The Guideline 1.2 agreement (docs/11 §1.5): the button above it is the
/// agreement, and the rules are one tap away, read-only. The whole line is
/// the button — a link inside running text is too small a target to tap.
struct CommunityRulesLine: View {
    @Environment(\.alohaPalette) private var palette
    @State private var isShowingRules = false

    var body: some View {
        Button {
            isShowingRules = true
        } label: {
            Text(
                "By continuing you agree to the \(rulesLink).",
                bundle: .module,
                comment: "Sign-in footnote; the argument is “community rules”, a link"
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryLabel)
            .multilineTextAlignment(.center)
            // The target is the label's frame, so the room goes inside it.
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("sign-in-community-rules")
        .sheet(isPresented: $isShowingRules) {
            NavigationStack {
                CommunityRulesView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button {
                                isShowingRules = false
                            } label: {
                                Text("Done", bundle: .module, comment: "Sheet action")
                            }
                        }
                    }
            }
            #if os(macOS)
                .frame(minWidth: 420, idealWidth: 480, minHeight: 440, idealHeight: 560)
            #endif
        }
    }

    private var rulesLink: Text {
        Text(
            "community rules", bundle: .module,
            comment: "Sign-in footnote link to the community rules"
        )
        .foregroundStyle(palette.accent)
    }
}
