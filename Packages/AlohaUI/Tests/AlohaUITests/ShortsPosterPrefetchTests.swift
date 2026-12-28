// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import Testing

@testable import AlohaUI

@Suite("Shorts poster prefetch")
struct ShortsPosterPrefetchTests {
    @Test("Only posters outside the current account and size window are cancelled")
    func cancelsOnlyPostersOutsideTheWindow() {
        let accountID = UUID()
        let leaving = URL(fileURLWithPath: "/poster-leaving")
        let staying = URL(fileURLWithPath: "/poster-staying")
        let arriving = URL(fileURLWithPath: "/poster-arriving")
        let previous = ShortsPosterPrefetchPlan(
            urls: [leaving, staying], targetSize: CGSize(width: 300, height: 500),
            scale: 2, accountID: accountID)
        let next = ShortsPosterPrefetchPlan(
            urls: [staying, arriving], targetSize: CGSize(width: 300, height: 500),
            scale: 2, accountID: accountID)

        #expect(previous.urlsToCancel(comparedTo: next) == [leaving])
    }

    @Test("An account or size change cancels the complete previous window")
    func accountAndSizeChangesCancelEverything() {
        let accountID = UUID()
        let urls: Set<URL> = [URL(fileURLWithPath: "/poster")]
        let previous = ShortsPosterPrefetchPlan(
            urls: urls, targetSize: CGSize(width: 300, height: 500), scale: 2,
            accountID: accountID)
        let anotherAccount = ShortsPosterPrefetchPlan(
            urls: urls, targetSize: previous.targetSize, scale: 2, accountID: UUID())
        let anotherSize = ShortsPosterPrefetchPlan(
            urls: urls, targetSize: CGSize(width: 400, height: 600), scale: 2,
            accountID: accountID)

        #expect(previous.urlsToCancel(comparedTo: anotherAccount) == urls)
        #expect(previous.urlsToCancel(comparedTo: anotherSize) == urls)
        #expect(previous.urlsToCancel(comparedTo: nil) == urls)
    }
}
