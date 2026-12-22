// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)

    /// The screens added after the first tour was written: your own profile's
    /// Saved and Drafts tabs, keyword filters,
    /// "Your year", about-this-server, the moderator's three, the follow
    /// constellation, the composer's card row and the shortcut sheet.
    ///
    /// A screen nobody drives is a screen the accessibility audit never sees
    /// and the screenshots never show, which is how the first pass shipped a
    /// route pointing at a view that did not exist.
    /// `@MainActor` because every `XCUIElement` member is: without it each
    /// `tap()` and `waitForExistence` is a nonisolated call into main-actor
    /// state, which is a warning per line and a build failure once warnings
    /// are errors (docs/12 §6).
    @MainActor
    final class AddedScreensTourTests: XCTestCase {
        private var app: XCUIApplication!

        // The `async` overrides, not `setUpWithError`/`tearDown`: XCTest
        // declares those nonisolated, so an override of one stays nonisolated
        // even in a `@MainActor` class, and every line here touches
        // `XCUIApplication`, which is main-actor. The async forms adopt the
        // class's isolation instead.
        override func setUp() async throws {
            continueAfterFailure = true
            app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer"]
            app.launch()
            app.dismissSystemAlertsIfPresent()
            XCTAssertTrue(app.navigationTitle("My Feed").waitForExistence(timeout: 20))
        }

        // MARK: - Your own profile

        /// Saved, Drafts and Statistics are tabs of your own profile, as on
        /// the web, and no longer rows of the account menu or Settings.
        func testOwnProfileHasSavedAndDrafts() {
            XCTAssertTrue(app.openFromAccountMenu("My profile"), "My profile not reachable")
            for tab in ["Saved", "Drafts"] {
                XCTAssertTrue(
                    profileTab(tab).waitForExistence(timeout: 20),
                    "\(tab) tab missing from your own profile")
            }
            // The own-profile tabs come after the public ones and start off
            // an iPhone's screen, so the strip is scrolled to them first.
            reveal(profileTab("Saved")).tap()
            XCTAssertTrue(
                app.buttons["Favorites"].firstMatch.waitForExistence(timeout: 20),
                "Saved has no Favorites switch")
            XCTAssertTrue(
                app.buttons["Bookmarks"].firstMatch.exists, "Saved has no Bookmarks switch")
            shoot("32-profile-saved")

            reveal(profileTab("Drafts")).tap()
            XCTAssertTrue(
                app.labelled("Scheduled posts").waitForExistence(timeout: 20),
                "Drafts has no Scheduled posts section")
            shoot("33-profile-drafts")
        }

        private var profileTabs: XCUIElement { app.scrollViews["profile-tabs"].firstMatch }

        /// A tab of the profile's strip, looked up inside the strip so a
        /// button of the same name elsewhere on the profile cannot answer.
        private func profileTab(_ label: String) -> XCUIElement {
            profileTabs.buttons[label].firstMatch
        }

        /// Swipes the profile's tab strip until `tab` lies wholly inside it.
        /// Frames, not `isHittable`: asking an off-screen tab whether it is
        /// hittable fails the test outright ("Activation point invalid")
        /// instead of answering no, so the strip was never swiped.
        private func reveal(_ tab: XCUIElement) -> XCUIElement {
            let strip = profileTabs
            for _ in 0..<4 where !strip.frame.contains(tab.frame) { strip.swipeLeft() }
            XCTAssertTrue(strip.frame.contains(tab.frame), "\(tab.label) tab cannot be reached")
            return tab
        }

        // MARK: - Settings surfaces

        func testFiltersOpenAndEdit() {
            XCTAssertTrue(
                app.openSettingsRow("Filtered words", in: "Content"),
                "Filters not reachable from Settings")
            XCTAssertTrue(
                app.navigationBars["Filtered words"].waitForExistence(timeout: 20),
                "Filters screen did not open")
            shoot("30-filters")

            let add = app.labelled("New filter")
            XCTAssertTrue(add.waitForExistence(timeout: 20), "No way to add a filter")
            add.tap()
            XCTAssertTrue(
                app.navigationBars["New filter"].waitForExistence(timeout: 20),
                "Filter editor did not open")
            shoot("31-filter-editor")
            app.buttons["Cancel"].firstMatch.tap()
        }

        func testAnnualReportOpens() {
            XCTAssertTrue(
                app.openSettingsRow("Your year", in: "Your account"), "Your year not reachable")
            // The year plays full screen once the report has loaded, so the
            // navigation bar is only there while it loads and is no proof of
            // anything. The mock always serves last year's report, and the
            // archetype line on the opening card is the tell that it opened
            // and decoded rather than fell back to the empty state. Cards do
            // not advance on their own in mock mode, so the opening card is
            // still the one showing.
            XCTAssertTrue(
                app.labelled("A year of").waitForExistence(timeout: 20),
                "No archetype line — the report did not open or did not decode")
            shoot("32-your-year")
        }

        func testServerInfoOpens() {
            XCTAssertTrue(
                app.openSettingsRow("About this server", in: "About"), "Server info not reachable")
            XCTAssertTrue(
                app.navigationBars["About this server"].waitForExistence(timeout: 20),
                "Server info did not open")
            XCTAssertTrue(
                app.labelled("Servers it has heard of").waitForExistence(timeout: 20),
                "Peer count missing")
            shoot("33-server-info")
        }

        func testShortcutHelpOpens() {
            XCTAssertTrue(
                app.openSettingsRow("Keyboard shortcuts", in: "About"), "Shortcuts not reachable")
            XCTAssertTrue(
                app.navigationBars["Keyboard shortcuts"].waitForExistence(timeout: 20),
                "Shortcut sheet did not open")
            XCTAssertTrue(
                app.labelled("Next post").waitForExistence(timeout: 20),
                "The shortcut list is empty")
            shoot("34-shortcuts")
            app.buttons["Done"].firstMatch.tap()
        }

        func testDeleteAccountScreenWarnsBeforeItOffers() {
            XCTAssertTrue(
                app.openSettingsRow("Delete my Social account", in: "Your account"),
                "Deletion not reachable")
            XCTAssertTrue(
                app.navigationBars["Delete account"].waitForExistence(timeout: 20),
                "Delete account screen did not open")
            XCTAssertTrue(
                app.labelled("It cannot be undone").waitForExistence(timeout: 20),
                "The screen offers deletion without saying it is permanent")
            shoot("35-delete-account")
        }

        // MARK: - Moderation

        func testModerationScreens() {
            XCTAssertTrue(
                app.openSettingsRow("Moderation", in: "Content"), "Moderation not reachable")
            XCTAssertTrue(
                app.navigationBars["Moderation"].waitForExistence(timeout: 20),
                "Moderation hub did not open")
            shoot("36-moderation")

            XCTAssertTrue(app.tapRow("Reports"), "Reports row not reachable")
            XCTAssertTrue(
                app.navigationBars["Reports"].waitForExistence(timeout: 20),
                "Reports queue did not open")
            XCTAssertTrue(
                app.labelled("Posting the same link").waitForExistence(timeout: 20),
                "No report rendered from the mock")
            shoot("37-reports")

            XCTAssertTrue(
                app.tapRow("Posting the same link"), "The report row is not tappable")
            XCTAssertTrue(
                app.navigationBars["Report"].waitForExistence(timeout: 20),
                "One report did not open")
            XCTAssertTrue(
                app.labelled("Silence this account").waitForExistence(timeout: 20),
                "No decision offered on a report")
            shoot("38-report")
        }

        func testModerationAccountsAndTrends() {
            XCTAssertTrue(
                app.openSettingsRow("Moderation", in: "Content"), "Moderation not reachable")
            XCTAssertTrue(app.navigationBars["Moderation"].waitForExistence(timeout: 20))

            XCTAssertTrue(app.tapRow("Accounts"), "Accounts row not reachable")
            XCTAssertTrue(
                app.navigationBars["Accounts"].waitForExistence(timeout: 20),
                "Moderation accounts did not open")
            XCTAssertTrue(
                app.labelled("Suspended").waitForExistence(timeout: 20),
                "No standing badge — the admin accounts did not decode")
            shoot("39-moderation-accounts")

            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.tapRow("What may trend"), "Trends row not reachable")
            XCTAssertTrue(
                app.navigationBars["What may trend"].waitForExistence(timeout: 20),
                "Trend review did not open")
            XCTAssertTrue(
                app.labelled("Keep it out").waitForExistence(timeout: 20),
                "No trend decision offered")
            shoot("40-trends")
        }

        // MARK: - Discover and the composer

        func testConstellationDraws() {
            XCTAssertTrue(app.openDiscover(), "Discover not reachable")
            let toggle = app.switches.containing(
                NSPredicate(format: "label CONTAINS 'constellation'")
            ).firstMatch
            guard app.scrollTo(toggle, in: app.collectionViews.firstMatch) || toggle.exists else {
                // The graph only appears where the server answered with
                // suggestions; without them there is nothing to draw and no
                // switch, which is correct rather than a failure.
                shoot("41-discover-no-graph")
                return
            }
            toggle.tap()
            sleep(1)
            shoot("42-constellation")
        }

        func testComposerOffersACardForAShortPost() {
            let compose = app.buttons["New post"].firstMatch
            XCTAssertTrue(compose.waitForExistence(timeout: 20), "Compose button missing")
            compose.tap()
            XCTAssertTrue(app.navigationBars["New post"].waitForExistence(timeout: 20))

            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 20), "No composer text view")
            editor.tap()
            editor.typeText("Short enough to be a card")

            app.buttons["More options"].firstMatch.tap()
            XCTAssertTrue(
                app.labelled("Post it as a card").waitForExistence(timeout: 20),
                "A short post was not offered as a card")
            shoot("43-composer-card")
            app.buttons["Cancel"].firstMatch.tap()
        }

        func testComposerHintsAtAGame() {
            app.buttons["New post"].firstMatch.tap()
            XCTAssertTrue(app.navigationBars["New post"].waitForExistence(timeout: 20))
            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 20))
            editor.tap()
            editor.typeText("pizza or pasta /dice")

            XCTAssertTrue(
                app.labelled("Rolled when this goes out").waitForExistence(timeout: 20),
                "No hint that the post has a game to play")
            shoot("44-composer-game")
            app.buttons["Cancel"].firstMatch.tap()
        }
    }
#endif
