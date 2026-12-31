// SPDX-License-Identifier: MIT

import UIKit
import XCTest

#if os(iOS)
    /// Screens and conditions of the premium pass: direct messages, shorts, the
    /// video watch page, and all of them again at the largest text size.
    ///
    /// Every shot is attached to the result bundle, so a reviewer can look at
    /// the actual pixels rather than trust a green check.
    /// `@MainActor` like the other tours: `XCUIElement` is main-actor.
    @MainActor
    final class ExperienceTourTests: XCTestCase {
        private var app: XCUIApplication!

        override func tearDown() async throws {
            XCUIDevice.shared.orientation = .portrait
            XCUIDevice.shared.appearance = .light
        }

        override func setUp() async throws {
            continueAfterFailure = true
            app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockMedia"]
            app.launch()
            app.dismissSystemAlertsIfPresent()
            XCTAssertTrue(
                app.labelled("Test post number 1").waitForExistence(timeout: 20),
                "Home did not render")
        }

        func testGallery() throws {
            try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
            XCUIDevice.shared.orientation = .landscapeLeft
            waitForLandscapeWindow()
            for name in [
                "Home", "Photos", "Videos", "Discover", "Activities", "Direct messages", "Shorts",
            ] {
                if name != "Home" {
                    let row = app.sidebarRow(name)
                    guard row.exists, row.isHittable else {
                        XCTFail("Gallery destination unavailable: \(name)")
                        return
                    }
                    row.tap()
                }
                sleep(2)
                for (style, suffix) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
                    XCUIDevice.shared.appearance = style
                    sleep(1)
                    shoot(
                        "gallery-\(name.lowercased().replacingOccurrences(of: " ", with: "-"))-\(suffix)"
                    )
                }
            }
        }

        // MARK: - Direct messages

        /// The conversation row is a whole row: unread, name, preview, time.
        private var bobConversation: XCUIElement {
            app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS 'Bob' AND label CONTAINS 'Test post number 2'")
            )
            .firstMatch
        }

        /// Opens the one mock conversation and waits for its field.
        @discardableResult
        private func openBobConversation() -> Bool {
            guard app.openDirectMessages() else { return false }
            let row = bobConversation
            guard row.waitForExistence(timeout: 20) else { return false }
            row.tap()
            return app.textFields["conversation.field"].waitForExistence(timeout: 20)
        }

        func testDirectMessageListAndThread() {
            XCTAssertTrue(app.openDirectMessages(), "Direct messages not reachable")
            XCTAssertTrue(bobConversation.waitForExistence(timeout: 20), "No conversation row")
            sleep(1)
            shoot("20-dm-list")

            bobConversation.tap()
            let field = app.textFields["conversation.field"]
            XCTAssertTrue(field.waitForExistence(timeout: 20), "Conversation did not open")
            sleep(1)
            shoot("21-dm-thread")

            // Writing: the field grows, the send button becomes usable, and
            // the keyboard must not cover the field.
            field.tap()
            field.typeText("Aloha from the tour")
            XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 10), "No send button")
            sleep(1)
            shoot("22-dm-typing")
            XCTAssertTrue(field.isHittable, "The keyboard covers the message field")
            XCTAssertGreaterThan(field.frame.height, 0)
        }

        func testFeedDislikesAreReadOnlyMetadata() {
            let metric = app.labelled("dislike elsewhere")
            XCTAssertTrue(metric.waitForExistence(timeout: 10), "No PeerTube dislike count")
            XCTAssertFalse(app.buttons["Dislike"].exists, "The feed count is not an action")
            shoot("31-feed-metadata")
        }

        // MARK: - Shorts

        private func selectMode(_ name: String) {
            XCTAssertTrue(app.selectMode(name), "\(name) mode missing")
        }

        private func selectShorts() { selectMode("Shorts") }

        private func openShorts() {
            selectShorts()
            XCTAssertTrue(app.buttons["Unmute"].waitForExistence(timeout: 20), "Shorts missing")
            sleep(1)
        }

        private func waitForLandscapeWindow() {
            let window = app.windows.firstMatch
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                let frame = window.frame
                if frame.width > frame.height { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
            XCTFail("The iPad app window did not rotate to landscape")
        }

        func testShortsFeedMenu() {
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCUIDevice.shared.orientation = .landscapeLeft
                waitForLandscapeWindow()
            }
            XCUIDevice.shared.appearance = .dark
            openShorts()
            let feed = app.buttons["shorts.feed"].firstMatch
            guard feed.waitForExistence(timeout: 10) else {
                XCTFail("Missing Shorts feed menu")
                return
            }
            shoot("90-shorts-dark")
            feed.tap()
            let local = app.buttons["Local"].firstMatch
            guard local.waitForExistence(timeout: 5) else {
                XCTFail("Local missing from the feed menu")
                return
            }
            XCTAssertTrue(app.buttons["Global"].firstMatch.exists)
            shoot("91-shorts-menu")
            local.tap()
            XCTAssertTrue(feed.wait(for: \.label, toEqual: "Local", timeout: 5))
        }

        func testShortsActionsStayPinned() {
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCUIDevice.shared.orientation = .landscapeLeft
                waitForLandscapeWindow()
            }
            openShorts()
            let buttons = app.buttons.matching(identifier: "shorts.like")
            let like = buttons.firstMatch
            guard like.waitForExistence(timeout: 10), let initialCount = like.value as? String
            else {
                XCTFail("Missing like count on the current short")
                return
            }
            XCTAssertEqual(buttons.count, 1)
            let origin = like.frame
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.82))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.16))
            start.press(
                forDuration: 0.03, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value != nil AND value != %@", initialCount),
                object: like)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed)
            XCTAssertEqual(buttons.count, 1)
            XCTAssertEqual(like.frame.midX, origin.midX, accuracy: 1)
            XCTAssertEqual(like.frame.midY, origin.midY, accuracy: 1)
            shoot("92-shorts-scrolled")
            like.tap()
            XCTAssertTrue(like.wait(for: \.label, toEqual: "Remove from favorites", timeout: 5))
            end.press(
                forDuration: 0.03, thenDragTo: start, withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(like.wait(for: \.label, toEqual: "Favorite", timeout: 5))
            XCTAssertEqual(like.value as? String, initialCount)
        }

        func testShortsChrome() {
            if UIDevice.current.userInterfaceIdiom == .pad {
                XCUIDevice.shared.orientation = .landscapeLeft
                waitForLandscapeWindow()
            } else {
                XCUIDevice.shared.orientation = .portrait
            }
            XCUIDevice.shared.appearance = .light
            openShorts()
            shoot("23-shorts-ipad-landscape")

            // The rail's own actions are labelled and hittable over the video.
            for name in ["Favorite", "Boost", "Reply", "Bookmark", "Share", "More actions"] {
                let button = app.buttons.matching(
                    NSPredicate(format: "label BEGINSWITH %@ OR label == %@", name, name)
                ).firstMatch
                XCTAssertTrue(button.waitForExistence(timeout: 10), "Shorts is missing \(name)")
                XCTAssertTrue(button.isHittable, "Shorts \(name) is not hittable")
            }
            XCTAssertTrue(
                app.buttons["Search"].firstMatch.isHittable,
                "Shorts search not reachable")

            // Accept the system or in-player sidebar toggle, whichever the
            // current split-view layout exposes.
            let systemToggle = app.navigationBars.buttons["Hide Sidebar"]
            let reopen = app.buttons.matching(
                NSPredicate(
                    format: "identifier == %@ OR label == %@", "sidebar.left", "Show Sidebar")
            ).firstMatch
            if systemToggle.waitForExistence(timeout: 5) {
                systemToggle.tap()
                XCTAssertTrue(reopen.waitForExistence(timeout: 5), "No way to reopen")
                reopen.tap()
                XCTAssertTrue(systemToggle.waitForExistence(timeout: 5))
            }

            // Pausing shows the play badge; the same tap resumes.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
            sleep(1)
            shoot("24-shorts-paused-ipad-landscape")
        }

        // MARK: - Videos

        func testVideoWatchPage() {
            selectMode("Videos")
            let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '"))
                .firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 20), "No video card in Videos")
            sleep(1)
            shoot("25-videos-list")
            card.tap()
            XCTAssertTrue(
                app.staticTexts["Comments"].waitForExistence(timeout: 20), "Watch page missing")
            XCTAssertFalse(
                app.buttons["Dislike"].exists,
                "The server has no dislike action route")
            sleep(1)
            shoot("26-video-watch")
        }

        // MARK: - Largest text

        /// The same screens at AX5, where a row can only hold a few words a
        /// line. Nothing may be cut off in a way that makes it unusable.
        func testLargestTextScreens() {
            app.terminate()
            let large = XCUIApplication.tour()
            large.launchArguments = [
                "-AlohaMockServer",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ]
            large.launch()
            large.dismissSystemAlertsIfPresent()
            XCTAssertTrue(
                large.labelled("Test post").waitForExistence(timeout: 20), "AX5 home did not load")
            sleep(1)
            shoot("27-ax5-home")
            app = large

            XCTAssertTrue(app.openDirectMessages(), "AX5: direct messages not reachable")
            XCTAssertTrue(bobConversation.waitForExistence(timeout: 20), "AX5: no conversation row")
            sleep(1)
            shoot("28-ax5-dm-list")

            bobConversation.tap()
            let field = app.textFields["conversation.field"]
            XCTAssertTrue(field.waitForExistence(timeout: 20), "AX5: conversation did not open")
            sleep(1)
            shoot("29-ax5-dm-thread")
            XCTAssertTrue(field.isHittable, "AX5: the message field is not reachable")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.openDirectMessages() || app.tabBars.buttons["Shorts"].exists)

            selectShorts()
            XCTAssertTrue(
                app.buttons["Unmute"].waitForExistence(timeout: 20), "AX5: shorts missing")
            sleep(2)
            shoot("30-ax5-shorts")
        }
    }
#endif
