// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// A short explanation the reader can accept or put away for good.
///
/// TipKit teaches a gesture once, in a popover that covers the thing it is
/// about and cannot be dismissed by the gesture people reach for first —
/// swiping it away. These are inline instead: a quiet card in the flow, a
/// close button, and a swipe in either direction that means the same thing.
/// What is put away stays away, per hint, so nobody is told twice.
struct AlohaHint: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let id: String
    let symbol: String
    let title: Text
    let message: Text
    var actionTitle: Text?
    var action: (() -> Void)?

    @AppStorage private var isDismissed: Bool

    init(
        id: String, symbol: String, title: Text, message: Text,
        actionTitle: Text? = nil, action: (() -> Void)? = nil
    ) {
        self.id = id
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
        _isDismissed = AppStorage(wrappedValue: false, "aloha.hint.\(id)")
    }

    var body: some View {
        if !isDismissed {
            HStack(alignment: .top, spacing: AlohaMetrics.space3) {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .frame(width: 20, height: 20)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    title
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.label)
                    message
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)

                    if let actionTitle, let action {
                        Button(action: action) {
                            actionTitle
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.accent)
                                .padding(.top, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.alohaPressTight)
                    }
                }

                Spacer(minLength: 0)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.secondaryLabel)
                        .frame(width: 24, height: 24)
                        .background(palette.label.opacity(0.07), in: Circle())
                        .frame(
                            width: AlohaMetrics.tapTargetMin, height: AlohaMetrics.tapTargetMin
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.alohaPressTight)
                .padding(.top, -8)
                .padding(.trailing, -8)
                .accessibilityLabel(Text("Dismiss hint", bundle: .module, comment: "Hint action"))
            }
            .padding(.vertical, AlohaMetrics.space3)
            .padding(.leading, AlohaMetrics.space3)
            .padding(.trailing, AlohaMetrics.space2)
            // A quiet wash of the app's own accent instead of a second grey
            // card: the hint is a note in the margin, not a banner.
            .background(
                palette.accent.opacity(0.07),
                in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 16).onEnded { value in
                    if abs(value.translation.width) > 60 { dismiss() }
                }
            )
            .transition(.opacity)
        }
    }

    private func dismiss() {
        withAnimation(reduceMotion ? nil : AlohaMotion.fadeOut) { isDismissed = true }
    }
}
