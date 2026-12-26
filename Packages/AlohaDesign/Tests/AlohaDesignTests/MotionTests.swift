// SPDX-License-Identifier: MIT

import Testing

@testable import AlohaDesign

@Suite("Motion tokens")
@MainActor
struct MotionTests {

    /// The ordering is the design: a press answers faster than a fade, a fade
    /// faster than a page turning, and nothing ordinary outlasts a blink.
    @Test("Durations climb from press to page")
    func durationsAreOrdered() {
        #expect(AlohaMotion.instant < AlohaMotion.quick)
        #expect(AlohaMotion.quick < AlohaMotion.standard)
        #expect(AlohaMotion.standard < AlohaMotion.slow)
        #expect(AlohaMotion.slow <= 0.5)
    }

    /// A pressed control draws in but never disappears or flips past centre.
    @Test("Press feedback stays inside a believable range")
    func pressFeedbackIsSubtle() {
        #expect(AlohaMotion.pressScale > 0.9 && AlohaMotion.pressScale < 1)
        #expect(AlohaMotion.pressOpacity > 0.4 && AlohaMotion.pressOpacity < 1)
    }

}
