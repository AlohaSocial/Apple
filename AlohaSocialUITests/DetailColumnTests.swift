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
            XCUIDevice.shared.orientation = .landscapeLeft
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer"]
            app.launch()
            app.dismissSystemAlertsIfPresent()

            let body = app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH 'Test post number'")
            ).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 20), "No plain status body found")
            let bodyFrame = body.frame
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()

            // The thread is in a column of its own, and the timeline is still
            // on screen beside it.
            let close = app.buttons["Close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 20), "No detail column opened")
            XCTAssertTrue(app.navigationBars["Post"].waitForExistence(timeout: 20))
            XCTAssertTrue(body.isHittable, "The timeline was pushed away")
            XCTAssertGreaterThan(
                close.frame.minX, bodyFrame.minX, "The detail column is not to the trailing side")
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
            XCUIDevice.shared.orientation = .landscapeLeft
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer"]
            app.launch()
            app.dismissSystemAlertsIfPresent()

            let body = app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH 'Test post number'")
            ).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 20), "No feed body found")

            // Earlier tests in this class leave the reader's preferences as a
            // person would; put this one back where the default is.
            if app.buttons["Show Sidebar"].firstMatch.waitForExistence(timeout: 1) {
                app.buttons["Show Sidebar"].firstMatch.tap()
            }
            if app.buttons["Hide Highlights"].firstMatch.waitForExistence(timeout: 1) {
                app.buttons["Hide Highlights"].firstMatch.tap()
                XCTAssertTrue(
                    app.staticTexts["Highlights"].waitForNonExistence(timeout: 5),
                    "The third column stayed open")
            }

            XCTAssertFalse(
                app.staticTexts["Highlights"].exists,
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
