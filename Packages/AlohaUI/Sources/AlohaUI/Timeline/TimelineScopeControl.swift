// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

struct TimelineScopeControl: View {
    @Binding var selection: TimelineSource
    let offersForYou: Bool

    private var options: [(source: TimelineSource, title: LocalizedStringResource)] {
        TimelineSourceMenu.options(offersForYou: offersForYou)
    }

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(options, id: \.source) { option in
                    Text(option.title).tag(option.source)
                }
            } label: {
                Text("Timeline source", bundle: .module, comment: "Accessibility label")
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: AlohaMetrics.space2) {
                Text(title(for: selection))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, AlohaMetrics.space4)
            .frame(minHeight: 44)
            .contentShape(Capsule())
            .alohaGlassEffect(.regular.interactive())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    private func title(for source: TimelineSource) -> LocalizedStringResource {
        options.first(where: { $0.source == source })?.title
            ?? LocalizedStringResource("My Feed", bundle: .module, comment: "Timeline source")
    }
}
