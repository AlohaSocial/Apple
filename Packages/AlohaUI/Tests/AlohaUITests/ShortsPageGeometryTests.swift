// SPDX-License-Identifier: MIT

import CoreGraphics
import Testing

@testable import AlohaUI

@Suite("Shorts page geometry")
struct ShortsPageGeometryTests {
    @Test("A landscape iPad keeps a vertical video proportional to its height")
    func landscapeUsesAvailableHeight() {
        let frame = ShortsPageGeometry.videoSize(
            in: CGSize(width: 390, height: 586), fullScreen: false)

        #expect(abs(frame.width - 302.625) < 0.1)
        #expect(abs(frame.height - 538) < 0.1)
    }

    @Test("A tall iPad centers a 9:16 video inside the full paging page")
    func tallPageKeepsPagingHeight() {
        let frame = ShortsPageGeometry.videoSize(
            in: CGSize(width: 553, height: 1_210), fullScreen: false)

        #expect(frame.width == 505)
        #expect(abs(frame.height - 897.777_777_8) < 0.1)
    }

    @Test("Side controls fit only with room on both sides")
    func sideControls() {
        let video = CGSize(width: 360, height: 640)
        #expect(
            ShortsPageGeometry.fitsSideControls(in: CGSize(width: 520, height: 688), video: video))
        #expect(
            !ShortsPageGeometry.fitsSideControls(in: CGSize(width: 519, height: 688), video: video))
        #expect(!ShortsPageGeometry.fitsSideControls(in: video, video: video))
    }

    @Test("The phone's full-screen short is not letterboxed")
    func phoneRemainsFullScreen() {
        let available = CGSize(width: 390, height: 844)
        #expect(
            ShortsPageGeometry.videoSize(in: available, fullScreen: true) == available)
    }
}
