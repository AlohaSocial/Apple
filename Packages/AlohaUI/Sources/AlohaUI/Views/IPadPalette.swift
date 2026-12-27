// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

nonisolated enum IPadPalette {
    static func resolve(
        _ palette: AlohaPalette, scheme: ColorScheme, increaseContrast: Bool
    ) -> AlohaPalette {
        guard scheme == .light, palette.usesSystemGrounds else { return palette }

        let surfaces = (increaseContrast ? AlohaTheme.highContrastLight : .warmLight)
            .palette(for: .light, increaseContrast: increaseContrast)
        var result = palette
        result.background = surfaces.background
        result.backgroundComponents = surfaces.backgroundComponents
        result.surface = surfaces.surface
        result.surfaceRaised = surfaces.surfaceRaised
        result.separator = surfaces.separator
        result.label = surfaces.label
        result.secondaryLabel = surfaces.secondaryLabel
        result.tertiaryLabel = surfaces.tertiaryLabel
        result.usesSystemGrounds = false
        return result
    }
}
