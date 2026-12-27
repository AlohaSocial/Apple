// SPDX-License-Identifier: MIT

import SwiftUI

/// A concise error kept beside the field or row that caused it.
public struct AlohaInlineError: View {
    @Environment(\.alohaPalette) private var palette

    private let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var body: some View {
        HStack(alignment: .top, spacing: AlohaMetrics.space2) {
            Image(systemName: AlohaSymbol.warning)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.destructive)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(.footnote)
                .foregroundStyle(palette.label)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space2)
        .background(
            palette.destructive.opacity(0.07),
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}
