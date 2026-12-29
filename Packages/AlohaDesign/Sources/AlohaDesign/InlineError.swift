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
        HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space2) {
            Image(systemName: "exclamationmark.circle.fill")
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
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}
