// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)
    /// The conditions a timeline is most likely to break under: the largest
    /// text, a right-to-left layout, and a long scroll.
    /// `@MainActor` because every `XCUIElement` member is: without it each
    /// `tap()` and `waitForExistence` is a nonisolated call into main-actor
    /// state, which is a warning per line and a build failure once warnings
    /// are errors (docs/12 §6).
    @MainActor
    final class StressTourTests: XCTestCase {
        private func launch(_ extra: [String]) -> XCUIApplication {
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer"] + extra
            app.launch()
            app.dismissSystemAlertsIfPresent()
            return app
        }

        /// AX5 is the largest size anybody can choose. Rows must still be
        /// readable rather than a column of single words.
        func testLargestTextSize() {
            let app = launch([
                "-UIPreferredContentSizeCategoryName",
                "UICTContentSizeCategoryAccessibilityXXXL",
            ])
            XCTAssertTrue(app.labelled("Test post").waitForExistence(timeout: 20))
            shoot("63-ax5-home")
            app.openDirectMessages()
            sleep(1)
            shoot("64-ax5-messages")
        }

        /// A fediverse client sees Arabic and Hebrew. The layout has to mirror,
        /// and the Latin text inside it must not.
        func testRightToLeftLayout() {
            let app = launch([
                "-AppleTextDirection", "YES",
                "-NSForceRightToLeftWritingDirection", "YES",
                "-AppleLanguages", "(ar)",
            ])
            XCTAssertTrue(app.labelled("Test post").waitForExistence(timeout: 20))
            shoot("65-rtl-home")
            app.tabBars.buttons.element(boundBy: 1).tap()
            sleep(2)
            shoot("66-rtl-photos")
        }

        /// Scrolling a long way, measured. Nothing here asserts a number — the
        /// point is a baseline that a later change can be compared against.
        func testScrollingPerformance() {
            let app = launch([])
            XCTAssertTrue(app.labelled("Test post number 1").waitForExistence(timeout: 20))
            let metrics: [XCTMetric] = [
                XCTOSSignpostMetric.scrollDecelerationMetric,
                XCTCPUMetric(application: app),
                XCTMemoryMetric(application: app),
            ]
            measure(metrics: metrics, options: XCTMeasureOptions.default) {
                app.swipeUp(velocity: .fast)
                app.swipeUp(velocity: .fast)
                app.swipeDown(velocity: .fast)
            }
        }

        /// The measurement above has no pass mark. This one does: a long, fast
        /// scroll has to reach the second page — which means prefetching older
        /// posts kept up — within a bounded number of swipes and a bounded
        /// time. A timeline that stalls, hitches into a hang or stops paging
        /// fails here rather than in somebody's hand.
        func testLongScrollReachesTheSecondPage() {
            let app = launch([])
            XCTAssertTrue(app.labelled("Test post number 1").waitForExistence(timeout: 20))

            // The mock serves forty posts, twenty to a page: numbers 21 to 40
            // only exist once the second page has been fetched and drawn. Any
            // of them will do — a fast swipe can carry one particular post past
            // between two looks, and the list lets go of rows off screen.
            let deep = app.descendants(matching: .any).matching(
                NSPredicate(
                    format: "label MATCHES %@",
                    ".*Test post number (2[1-9]|3[0-9]|40)\\b.*")
            ).firstMatch
            let start = Date()
            var swipes = 0
            while !deep.exists && swipes < 30 {
                app.swipeUp(velocity: .fast)
                swipes += 1
            }
            let elapsed = Date().timeIntervalSince(start)

            XCTAssertTrue(deep.waitForExistence(timeout: 20), "The older page never arrived")
            XCTAssertLessThan(swipes, 30, "Thirty swipes did not reach the second page")
            XCTAssertLessThan(elapsed, 60, "Scrolling two pages took \(Int(elapsed)) s")
            shoot("67-long-scroll")
        }
    }
#endif
