// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI
import Testing

@testable import AlohaUI

@Suite("iPad system light palette")
struct IPadPaletteTests {
    @Test("System light uses warm reader grounds and preserves the account accent")
    func systemLightUsesWarmSurfaces() {
        let system = AlohaTheme.system.palette(for: .light)
        let warm = AlohaTheme.warmLight.palette(for: .light)
        let result = IPadPalette.resolve(system, scheme: .light, increaseContrast: false)

        #expect(result.backgroundComponents == warm.backgroundComponents)
        #expect(result.surface == warm.surface)
        #expect(result.surfaceRaised == warm.surfaceRaised)
        #expect(result.separator == warm.separator)
        #expect(result.accent == system.accent)
        #expect(!result.usesSystemGrounds)
    }

    @Test("Dark and explicitly selected themes are not rewritten")
    func darkAndChosenThemesRemainUntouched() {
        let dark = AlohaTheme.system.palette(for: .dark)
        let warm = AlohaTheme.warmLight.palette(for: .light)

        #expect(IPadPalette.resolve(dark, scheme: .dark, increaseContrast: false) == dark)
        #expect(IPadPalette.resolve(warm, scheme: .light, increaseContrast: false) == warm)
    }

    @Test("High contrast keeps its stronger grounds")
    func highContrastKeepsStrongGrounds() {
        let system = AlohaTheme.system.palette(for: .light, increaseContrast: true)
        let contrast = AlohaTheme.highContrastLight.palette(for: .light)
        let result = IPadPalette.resolve(system, scheme: .light, increaseContrast: true)

        #expect(result.separator == contrast.separator)
    }
}
