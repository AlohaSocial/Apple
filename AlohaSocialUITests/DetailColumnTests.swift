// SPDX-License-Identifier: MIT
import XCTest

#if os(iOS)
    import UIKit

    /// The iPad's detail column: in a wide window a post opens beside the
    /// timeline rather than over it, and turning a smaller iPad upright shows
    /// the same post pushed instead.
    @MainActor
    final class DetailColumnTests: XCTestCase {
        override func tearDown() async throws {
            XCUIDevice.shared.orientation = .portrait
        }

        func testPostOpensBesideTheTimeline() throws {
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
            continueAfterFailure = false
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer"]
            app.launch()
            app.dismissSystemAlertsIfPresent()
            XCUIDevice.shared.orientation = .landscapeLeft
            let deadline = Date().addingTimeInterval(10)
            while app.windows.firstMatch.frame.width < 1_000 && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            XCTAssertGreaterThan(
                app.windows.firstMatch.frame.width, 1_000,
                "The UI runner did not rotate the iPad into a wide window")
            shoot("97-detail-column-before-post")

            let post = app.buttons["status.999"]
            XCTAssertTrue(post.waitForExistence(timeout: 20), "No mock status row found")
            // The preview scales with the viewport. Tap the trailing space
            // on the text line, clear of the author, link and video controls.
            post.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.14)).tap()
            shoot("97-detail-column-after-post-tap")

            // The thread is in a column of its own, and the timeline is still
            // on screen beside it.
            let close = app.buttons["Close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 20), "No detail column opened")
            let feedNavigation = app.navigationBars["My Feed"]
            let postNavigation = app.navigationBars["Post"]
            XCTAssertTrue(feedNavigation.waitForExistence(timeout: 20))
            XCTAssertTrue(postNavigation.waitForExistence(timeout: 20))
            XCTAssertLessThan(
                feedNavigation.frame.width, app.windows.firstMatch.frame.width,
                "The feed did not make room for the opened post")
            XCTAssertGreaterThan(
                postNavigation.frame.minX, feedNavigation.frame.minX,
                "The post did not open in the trailing native column")
            shoot("97-detail-column-thread")

            // Upright, an iPad under 1000 points wide is too narrow for two
            // columns: the same post is shown pushed, with Back to the
            // timeline. A 13-inch upright (1032) keeps the column.
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 20))
            if app.windows.firstMatch.frame.width < 1000 {
                XCTAssertFalse(app.buttons["Close"].exists, "A detail column in a narrow window")
            } else {
                XCTAssertTrue(
                    app.buttons["Close"].firstMatch.waitForExistence(timeout: 20),
                    "No detail column on a 13-inch iPad upright")
            }
            shoot("97-detail-column-portrait")

            // Nothing was changed while upright, so turning back finds the
            // post in its column again.
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 20))
            app.buttons["Close"].firstMatch.tap()
            XCTAssertFalse(app.navigationBars["Post"].waitForExistence(timeout: 2))
        }

        /// What the shell looks like before anything is opened: the sidebar
        /// and the feed, no third column. The highlights rail is a choice the
        /// reader makes, and the toolbar is where they make it.
        func testFeedComesFirstAndHighlightsAreOptional() throws {
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
            continueAfterFailure = false
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockResetContextColumn"]
            app.launch()
            app.dismissSystemAlertsIfPresent()

            XCUIDevice.shared.orientation = .landscapeLeft
            let body = app.labelled("Test post number")
            XCTAssertTrue(body.waitForExistence(timeout: 20), "No feed body found")

            // Earlier tests in this class leave the reader's preferences as a
            // person would; put the sidebar back and clear the highlights
            // preference so this test starts from the default, not from a
            // previous run's choice.
            if app.buttons["Show Sidebar"].firstMatch.waitForExistence(timeout: 1) {
                app.buttons["Show Sidebar"].firstMatch.tap()
            }
            XCTAssertFalse(
                app.staticTexts["Highlights"].waitForExistence(timeout: 2),
                "The feed did not get the window on its own")
            shoot("98-ipad-feed-first")

            let highlights = app.buttons["Show Highlights"].firstMatch
            XCTAssertTrue(highlights.waitForExistence(timeout: 10), "No highlights toggle")
            highlights.tap()
            XCTAssertTrue(
                app.staticTexts["Highlights"].waitForExistence(timeout: 10),
                "The highlights column did not open")
            XCTAssertTrue(body.isHittable, "The feed was pushed away by the highlights")
            shoot("98-ipad-highlights")

            app.buttons["Hide Highlights"].firstMatch.tap()
            XCTAssertTrue(
                app.staticTexts["Highlights"].waitForNonExistence(timeout: 5),
                "The highlights column did not close again")
        }
    }
#endif
