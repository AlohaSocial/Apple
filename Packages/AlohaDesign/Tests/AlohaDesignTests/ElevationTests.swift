// SPDX-License-Identifier: MIT

import Testing

@testable import AlohaDesign

@Suite("Elevation tokens")
@MainActor
struct ElevationTests {

    /// Depth climbs in order, and flat is flat.
    @Test("Elevation climbs from none to floating")
    func elevationIsOrdered() {
        #expect(AlohaElevation.none < AlohaElevation.card)
        #expect(AlohaElevation.card < AlohaElevation.raised)
        #expect(AlohaElevation.raised < AlohaElevation.floating)
        #expect(AlohaElevation.none.radius == 0)
        #expect(AlohaElevation.none.y == 0)
        #expect(AlohaElevation.none.opacity == 0)
    }

    /// A floating layer is wider, lower and stronger than a card, and no
    /// layer is so dark that it turns into a halo.
    @Test("Shadows stay soft and ordered")
    func shadowsStaySoft() {
        #expect(AlohaElevation.card.radius < AlohaElevation.floating.radius)
        #expect(AlohaElevation.card.y < AlohaElevation.floating.y)
        #expect(AlohaElevation.card.opacity < AlohaElevation.raised.opacity)
        #expect(AlohaElevation.raised.opacity < AlohaElevation.floating.opacity)
        #expect(AlohaElevation.floating.opacity <= 0.25)
    }
}
