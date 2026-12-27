// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)
    /// The design pass's own tour: photographs the feed at several scroll
    /// depths, an opened post, a profile and the composer, so each visual
    /// change can be judged from pixels rather than from a green check.
    /// Every shot is attached to the result bundle under `va-…`.
    @MainActor
    final class FeedVisualTourTests: XCTestCase {
        private var app: XCUIApplication!

        override func setUp() async throws {
            continueAfterFailure = true
            app = XCUIApplication.tour()
            app.terminate()
            app.launchArguments = ["-AlohaMockServer"]
            app.launch()
            app.dismissSystemAlertsIfPresent()
            XCTAssertTrue(
                app.labelled("Test post number 1").waitForExistence(timeout: 25),
                "Timeline never arrived from the mock")
        }

        /// Down the feed, one screen at a time: text, video, photo, poll,
        /// link card, boost and quote each get a frame.
        func testFeedAtSeveralDepths() {
            sleep(1)
            shoot("va-01-feed-top")
            for step in 2...6 {
                app.swipeUp(velocity: .slow)
                sleep(1)
                shoot(String(format: "va-%02d-feed", step))
            }
        }

        /// The same feed in the warm dark theme, to judge the depth of the
        /// dark palette against the light one.
        func testFeedInDarkTheme() {
            XCTAssertTrue(app.openSettingsFromBrowseMenu(), "Settings not reachable")
            XCTAssertTrue(app.tapRow("Appearance"), "No Appearance row")
            XCTAssertTrue(
                app.navigationBars["Appearance"].waitForExistence(timeout: 20),
                "Appearance did not open")
            let picker = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Theme'")
            ).firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 20), "No theme picker")
            picker.tap()
            let dark = app.buttons["Warm Dark"].firstMatch
            XCTAssertTrue(dark.waitForExistence(timeout: 10), "Warm Dark not offered")
            let chosen = app.buttons["Theme, Warm Dark"].firstMatch
            for _ in 0..<3 where !chosen.exists {
                let option = app.buttons["Warm Dark"].firstMatch
                if !option.exists { picker.tap() }
                XCTAssertTrue(option.waitForExistence(timeout: 10), "Warm Dark not offered")
                sleep(1)
                option.tap()
                _ = chosen.waitForExistence(timeout: 3)
            }
            XCTAssertTrue(chosen.exists, "The theme picker did not take the choice")
            // Stay in the same launch: the mock environment always starts on
            // the system theme, so a relaunch would drop the choice this test
            // just made and photograph the light feed again.
            app.navigationBars["Appearance"].buttons.firstMatch.tap()
            let settings = app.navigationBars["Settings"]
            if settings.waitForExistence(timeout: 5) {
                settings.buttons.firstMatch.tap()
            }
            XCTAssertTrue(
                app.labelled("Test post number 1").waitForExistence(timeout: 25),
                "Timeline never arrived in the dark theme")
            sleep(1)
            shoot("va-11-dark-top")
            app.swipeUp(velocity: .slow)
            sleep(1)
            shoot("va-12-dark-feed")
        }

        /// An opened post and a profile: the same components one level down.
        func testThreadAndProfile() {
            let body = app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH 'Test post number'")
            ).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 20), "No post body found")
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
            XCTAssertTrue(
                app.navigationBars["Post"].waitForExistence(timeout: 20), "Thread did not open")
            sleep(1)
            shoot("va-21-thread")
            app.navigationBars["Post"].buttons.firstMatch.tap()
            sleep(1)

            // Reach a profile through the browse menu: the name inside a row
            // and the avatar in the bar can share a label, and tapping the
            // avatar opens the menu rather than the profile.
            if app.openFromAccountMenu("My profile") {
                sleep(2)
                shoot("va-22-profile")
            }
        }
    }
#endif
