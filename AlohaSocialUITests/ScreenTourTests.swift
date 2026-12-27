// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)

    /// Drives the app against the mock server and photographs every screen.
    ///
    /// This exists because reading code found fourteen bugs and missed the four
    /// that were visible in the first screenshot. Each test asserts the elements a
    /// screen must have, and attaches a screenshot to the result bundle so a
    /// person can look at it.
    /// `@MainActor` because every `XCUIElement` member is: without it each
    /// `tap()` and `waitForExistence` is a nonisolated call into main-actor
    /// state, which is a warning per line and a build failure once warnings
    /// are errors (docs/12 §6).
    @MainActor
    final class ScreenTourTests: XCTestCase {
        private var app: XCUIApplication!

        // The `async` overrides, not `setUpWithError`/`tearDown`: XCTest
        // declares those nonisolated, so an override of one stays nonisolated
        // even in a `@MainActor` class, and every line here touches
        // `XCUIApplication`, which is main-actor. The async forms adopt the
        // class's isolation instead.
        override func setUp() async throws {
            continueAfterFailure = true
            app = XCUIApplication.tour()
            app.terminate()
            app.launchArguments = ["-AlohaMockServer"]
            app.launch()
            app.dismissSystemAlertsIfPresent()
        }

        // MARK: - Screens

        func testHomeTimelineRenders() {
            XCTAssertTrue(
                app.navigationTitle("My Feed").waitForExistence(timeout: 20),
                "My Feed title missing")
            XCTAssertTrue(
                app.staticTexts["Alice"].firstMatch.waitForExistence(timeout: 20),
                "No status row rendered — the timeline did not load from the mock")
            shoot("10-home")
        }

        func testEveryTabOpens() {
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
            for name in ["Photos", "Videos", "Shorts", "Search"] {
                if name == "Search" {
                    XCTAssertTrue(app.openSearch(), "Search is not reachable")
                } else {
                    XCTAssertTrue(app.selectMode(name), "\(name) mode missing")
                }
                sleep(2)
                shoot("11-tab-\(name.lowercased())")
            }
        }

        func testThreadOpensFromRow() {
            XCTAssertTrue(app.staticTexts["Alice"].firstMatch.waitForExistence(timeout: 20))
            // Tap the body of the second row, which has no content warning.
            let body = app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH 'Test post number'")
            ).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 20), "No plain status body found")
            // Left edge of the text, well away from the trailing link.
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
            XCTAssertTrue(
                app.navigationBars["Post"].waitForExistence(timeout: 20), "Thread did not open")
            shoot("12-thread")
        }

        func testComposerOpens() {
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
            let compose = app.buttons["New post"].firstMatch
            XCTAssertTrue(compose.waitForExistence(timeout: 20), "Compose button missing")
            compose.tap()
            XCTAssertTrue(
                app.navigationBars["New post"].waitForExistence(timeout: 20),
                "Composer did not open"
            )
            XCTAssertTrue(app.buttons["Add media"].exists)
            XCTAssertTrue(app.buttons["Who can see this"].exists)
            let more = app.buttons["More options"].firstMatch
            XCTAssertTrue(more.exists, "Additional composer tools are not reachable")
            shoot("13-composer")
            // The content warning is one of the tools always in the row.
            let warning = app.buttons["Add content warning"].firstMatch
            XCTAssertTrue(warning.waitForExistence(timeout: 20))
            warning.tap()
            XCTAssertTrue(app.textFields["Content warning"].waitForExistence(timeout: 20))
            app.buttons["Cancel"].firstMatch.tap()
        }

        func testSettingsOpens() {
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
            XCTAssertTrue(app.openSettingsFromBrowseMenu(), "Settings not reachable from Browse")
            XCTAssertTrue(
                app.navigationBars["Settings"].waitForExistence(timeout: 20),
                "Settings did not open"
            )
            shoot("14-settings")
        }

        func testNotificationsListRenders() {
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
            XCTAssertTrue(app.openActivities(), "Activities button missing")
            XCTAssertTrue(
                app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Bob '")).firstMatch
                    .waitForExistence(timeout: 20),
                "No notification rendered from the mock")
            shoot("17-notifications")
        }

        func testShortsRendersOverlay() {
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
            XCTAssertTrue(app.selectMode("Shorts"))
            XCTAssertTrue(
                app.buttons["Unmute"].waitForExistence(timeout: 20), "Shorts overlay missing")
            sleep(1)
            shoot("18-shorts")
        }

        func testSearchOpens() {
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
            XCTAssertTrue(app.openSearch(), "No search tab")
            XCTAssertTrue(
                app.searchFields.firstMatch.waitForExistence(timeout: 20), "No search field")
            sleep(1)
            shoot("19-search")
        }

        func testContentWarningExpands() {
            let warning = app.staticTexts["Testing"].firstMatch
            XCTAssertTrue(warning.waitForExistence(timeout: 20), "Content warning row missing")
            warning.tap()
            sleep(1)
            shoot("15-cw-expanded")
        }

        func testProfileOpensFromAvatar() {
            XCTAssertTrue(app.staticTexts["Alice"].firstMatch.waitForExistence(timeout: 20))
            app.staticTexts["Alice"].firstMatch.tap()
            // Your own profile has no Follow button, so the stats line is the tell.
            let stats = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS 'Followers'")
            ).firstMatch
            XCTAssertTrue(stats.waitForExistence(timeout: 20), "Profile did not open")
            sleep(2)
            shoot("16-profile")
        }

    }
#endif
