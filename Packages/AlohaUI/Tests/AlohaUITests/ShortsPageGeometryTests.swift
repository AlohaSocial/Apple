// SPDX-License-Identifier: MIT

import CoreGraphics
import Testing

@testable import AlohaUI

@Suite("Shorts page geometry")
struct ShortsPageGeometryTests {
    @Test("A landscape iPad keeps a vertical video proportional to its height")
    func landscapeUsesAvailableHeight() {
        let frame = ShortsPageGeometry.videoSize(
            in: CGSize(width: 390, height: 586), maxWidth: 460, fullScreen: false)

        #expect(abs(frame.width - 329.625) < 0.1)
        #expect(frame.height == 586)
    }

    @Test("A tall iPad centers a capped 9:16 video inside the full paging page")
    func tallPageKeepsPagingHeight() {
        let frame = ShortsPageGeometry.videoSize(
            in: CGSize(width: 460, height: 1_210), maxWidth: 460, fullScreen: false)

        #expect(frame.width == 460)
        #expect(abs(frame.height - 817.777_777_8) < 0.1)
    }

    @Test("The phone's full-screen short is not letterboxed")
    func phoneRemainsFullScreen() {
        let available = CGSize(width: 390, height: 844)
        #expect(
            ShortsPageGeometry.videoSize(
                in: available, maxWidth: .infinity, fullScreen: true) == available)
    }
}
