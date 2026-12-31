// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)
    /// Beyond "does the screen appear": does acting on it do what it says.
    /// `@MainActor` because every `XCUIElement` member is: without it each
    /// `tap()` and `waitForExistence` is a nonisolated call into main-actor
    /// state, which is a warning per line and a build failure once warnings
    /// are errors (docs/12 §6).
    @MainActor
    final class InteractionTourTests: XCTestCase {
        private var app: XCUIApplication!

        private func launch(_ extra: [String] = []) {
            app = XCUIApplication.tour()
            app.terminate()
            app.launchArguments = ["-AlohaMockServer"] + extra
            app.launch()
            app.dismissSystemAlertsIfPresent()
            XCTAssertTrue(
                app.labelled("Test post number 1").waitForExistence(timeout: 20),
                "Home did not render")
        }

        // The `async` overrides, not `setUpWithError`/`tearDown`: XCTest
        // declares those nonisolated, so an override of one stays nonisolated
        // even in a `@MainActor` class, and every line here touches
        // `XCUIApplication`, which is main-actor. The async forms adopt the
        // class's isolation instead.
        override func setUp() async throws {
            continueAfterFailure = true
        }

        func testFavouriteAndBoostChangeState() {
            launch()
            // Bob's content-warned post is first and starts at zero of each.
            let favourite = app.buttons.matching(identifier: "Favorite").element(boundBy: 0)
            XCTAssertTrue(favourite.waitForExistence(timeout: 20))
            favourite.tap()
            sleep(1)
            shoot("30-favourited")
            let boost = app.buttons.matching(identifier: "Boost").element(boundBy: 0)
            boost.tap()
            sleep(1)
            shoot("31-boosted")
            XCTAssertTrue(
                app.staticTexts["1"].firstMatch.waitForExistence(timeout: 3),
                "Neither count moved to 1 after favourite and boost")
        }

        func testComposeAndPost() {
            launch()
            app.buttons["New post"].firstMatch.tap()
            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 20), "No editor")
            editor.tap()
            editor.typeText("Hello from the screen tour #nextcloud")
            sleep(1)
            shoot("32-composer-typed")
            let post = app.buttons["Post"].firstMatch
            XCTAssertTrue(post.isEnabled, "Post button stayed disabled with text")
            post.tap()
            XCTAssertTrue(
                app.labelled("Hello from the screen tour").waitForExistence(timeout: 20),
                "Posted status did not appear at the top of Home")
            XCTAssertFalse(
                app.labelled("in 0s").exists, "A just-posted status claimed to be from the future")
            shoot("33-after-post")
        }

        func testReplyPrefillsContext() {
            launch()
            // Bob's post: the reply must name him and say what it answers.
            let reply = app.buttons.matching(identifier: "Reply").element(boundBy: 0)
            XCTAssertTrue(reply.waitForExistence(timeout: 20))
            reply.tap()
            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 20), "Reply composer missing")
            XCTAssertTrue(
                app.labelled("Replying to @bob").waitForExistence(timeout: 3),
                "Reply context line missing")
            XCTAssertTrue(
                (editor.value as? String)?.hasPrefix("@bob") == true,
                "Reply text not prefilled with @bob, got \(String(describing: editor.value))")
            sleep(1)
            shoot("34-reply-composer")
            app.buttons["Cancel"].firstMatch.tap()
        }

        func testPhotosStartsWithPostFeedAndCanShowGrid() {
            launch(["-AlohaMockResetPhotoLayout"])
            XCTAssertTrue(app.selectMode("Photos"))
            let feed = app.scrollViews["photos.feed"].firstMatch
            XCTAssertTrue(
                feed.waitForExistence(timeout: 20), "Photos did not default to the post feed")
            XCTAssertTrue(app.buttons["Favorite"].firstMatch.exists, "Photo post actions missing")
            XCTAssertTrue(
                app.buttons["More actions"].firstMatch.exists, "Photo post header missing")
            shoot("56-photos-feed")
            app.buttons["Photo layout"].firstMatch.tap()
            app.buttons["Grid"].firstMatch.tap()
            XCTAssertFalse(feed.exists, "Grid switch did not change the layout")
            shoot("57-photos-grid")

            // A tap opens the post the picture belongs to — the detail
            // column on the iPad — not the viewer, which stays a
            // long-press away.
            let tile = app.buttons.matching(
                NSPredicate(format: "label CONTAINS 'photograph'")
            ).firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 20), "No photo tile")
            tile.tap()
            XCTAssertTrue(
                app.navigationBars["Post"].waitForExistence(timeout: 20),
                "The tile did not open its post")
            shoot("57b-photos-grid-post")
            let close = app.buttons["Close"].firstMatch
            if close.exists {
                close.tap()
            } else {
                // No detail column at this width: the thread was pushed, and
                // Back is the navigation bar's own button, not its first.
                app.navigationBars.buttons.matching(
                    NSPredicate(format: "identifier == 'BackButton'")
                ).firstMatch.tap()
            }

            app.buttons["Photo layout"].firstMatch.tap()
            app.buttons["Feed"].firstMatch.tap()
            XCTAssertTrue(feed.waitForExistence(timeout: 20))
        }

        func testMediaViewerOpensFromPhotos() {
            launch()
            XCTAssertTrue(app.selectMode("Photos"))
            app.buttons["Photo layout"].firstMatch.tap()
            app.buttons["Grid"].firstMatch.tap()
            let tile = app.buttons.matching(
                NSPredicate(format: "label CONTAINS 'photograph'")
            ).firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 20), "No photo tile")
            XCTAssertTrue(app.openMediaViewer(from: tile), "Viewer did not open")
            sleep(1)
            shoot("35-media-viewer")
            app.buttons["Close"].tap()
        }

        /// The switcher has to actually switch. The previous version of this
        /// test tapped and took a photograph, which a picker that changed
        /// nothing passed just as happily.
        func testSourceToggleActuallySwitchesTimeline() {
            launch()
            // The sources are the title's menu; the title says which is on.
            XCTAssertTrue(openSourceMenu(titled: "My Feed"), "No source menu on the title")
            for source in ["My Feed", "Local", "Global"] {
                XCTAssertTrue(sourceMenuItem(source).exists, "Menu is missing \(source)")
            }
            sourceMenuItem("Global").tap()
            XCTAssertTrue(
                app.labelled("Global timeline post").waitForExistence(timeout: 20),
                "Choosing Global did not load the global timeline")
            shoot("36-global")

            XCTAssertTrue(openSourceMenu(titled: "Global"), "The title no longer says Global")
            sourceMenuItem("Local").tap()
            XCTAssertTrue(
                app.labelled("Local timeline post").waitForExistence(timeout: 20),
                "Choosing Local did not load the local timeline")
            shoot("37-local")

            XCTAssertTrue(openSourceMenu(titled: "Local"), "The title no longer says Local")
            sourceMenuItem("My Feed").tap()
            sleep(2)
            shoot("38-back-to-my-feed")
            XCTAssertTrue(
                app.labelled("Test post number").waitForExistence(timeout: 20),
                "Choosing My Feed did not come back to the home timeline")
        }

        /// The navigation title is a menu button ("My Feed, Actions Menu");
        /// open, its items are the sources.
        private func openSourceMenu(titled title: String) -> Bool {
            let button = app.navigationBars.firstMatch.buttons.matching(
                NSPredicate(format: "label BEGINSWITH %@", title)
            ).firstMatch
            guard button.waitForExistence(timeout: 8) else { return false }
            button.tap()
            return sourceMenuItem("Local").waitForExistence(timeout: 20)
        }

        /// A source in the open menu — not the "My Feed" tab, which shares
        /// the name, nor the title button. The menu hangs above the tab bar.
        private func sourceMenuItem(_ name: String) -> XCUIElement {
            let candidates = app.buttons.matching(NSPredicate(format: "label == %@", name))
            let tabBar = app.tabBars.firstMatch
            guard tabBar.exists else { return candidates.firstMatch }
            let barTop = tabBar.frame.minY
            for index in 0..<candidates.count {
                let item = candidates.element(boundBy: index)
                if item.frame.maxY < barTop { return item }
            }
            return candidates.firstMatch
        }

        func testDiscoverAndListsAreReachable() {
            launch()
            XCTAssertTrue(app.openDiscover(), "Discover missing from the search tab")
            // A section that only exists once the server has answered. This
            // used to wait for "nextcloud", which is a trending *hashtag* on
            // the Tags tab — Discover opens on People, so the wait could only
            // ever time out.
            XCTAssertTrue(
                app.labelled("People to follow").waitForExistence(timeout: 20),
                "Discover did not load")
            sleep(1)
            shoot("37-explore")
            // The account menu is on the feeds, not on the search tab.
            XCTAssertTrue(app.selectMode("My Feed"))
            if app.tabBars.buttons["Search"].exists {
                XCTAssertTrue(
                    app.openFromAccountMenu("Your lists"),
                    "Your lists missing from the account menu")
            } else {
                XCTAssertTrue(app.selectMode("Your lists"), "Your lists missing from the sidebar")
            }
            XCTAssertTrue(app.navigationTitle("Your lists").waitForExistence(timeout: 10))
            XCTAssertTrue(app.labelled("Colleagues").waitForExistence(timeout: 20), "Lists empty")
            shoot("38-lists")
        }

        func testSwitchingAccounts() {
            launch()
            // The switcher lives top-left on the phone.
            let switcher = app.buttons.matching(
                NSPredicate(format: "label CONTAINS 'account menu'")
            ).firstMatch
            XCTAssertTrue(switcher.waitForExistence(timeout: 20), "No account switcher")
            switcher.tap()
            // The accounts are rows in this menu now: no "Switch account"
            // submenu stands between the reader and the account they want.
            shoot("99-phone-account-options")
            print("PHONE ACCOUNT OPTIONS:\n\(app.debugDescription)")
            let other = app.buttons.matching(
                NSPredicate(format: "label == %@ OR label CONTAINS %@", "Bob", "@bob@")
            ).firstMatch
            XCTAssertTrue(other.waitForExistence(timeout: 20), "Second account not offered")
            other.tap()
            sleep(3)
            XCTAssertTrue(
                app.labelled("Test post number 1").waitForExistence(timeout: 20),
                "Timeline did not come back after switching account")
            XCTAssertTrue(
                app.buttons.matching(
                    NSPredicate(format: "label CONTAINS %@", "Bob, account menu")
                ).firstMatch.waitForExistence(timeout: 20))
            shoot("51-switched-account")
        }

        func testErrorStateIsVisible() {
            app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockFailing"]
            app.launch()
            app.dismissSystemAlertsIfPresent()
            // A server that refuses everything: the strip has to say so rather
            // than leaving an empty screen.
            let strip = app.descendants(matching: .any).matching(
                NSPredicate(
                    format: "label CONTAINS[c] 'asking for a moment'"
                        + " OR label CONTAINS[c] 'retry' OR label CONTAINS[c] 'offline'")
            ).firstMatch
            XCTAssertTrue(strip.waitForExistence(timeout: 20), "No error was shown at all")
            shoot("52-error-state")
        }

        func testConversationsShowChatRows() {
            launch()
            XCTAssertTrue(app.openDirectMessages(), "Direct messages button missing")
            XCTAssertTrue(
                app.labelled("Bob").firstMatch.waitForExistence(timeout: 20),
                "No conversation row rendered")
            XCTAssertFalse(
                app.labelled("Test post number 1 with").exists,
                "Conversations is showing the home timeline")
            shoot("46-conversations")
        }

        func testPollAndCardAndBoostRender() {
            launch()
            // The poll post mentions Bob; its thread shows poll, mention and card.
            let pollRow = app.labelled("which one do you use")
            for _ in 0..<6 where !pollRow.exists { app.swipeUp() }
            XCTAssertTrue(pollRow.exists, "Poll row never appeared")
            shoot("39-poll-card")
            pollRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(
                app.labelled("Nextcloud Social").waitForExistence(timeout: 20),
                "Poll options did not render")
            XCTAssertTrue(app.labelled("12 votes").exists, "Poll tally missing")
            shoot("39b-poll-thread")
            app.navigationBars.buttons.firstMatch.tap()

            let boosted = app.labelled("The post Bob boosted")
            for _ in 0..<4 where !boosted.exists { app.swipeUp() }
            XCTAssertTrue(boosted.exists, "Boost row never appeared")
            XCTAssertTrue(app.labelled("Boosted by Bob").exists, "Boost context line missing")
            shoot("40-boost-reply")
        }

        func testTimelineTwoPhotoComposition() {
            launch()
            let post = app.descendants(matching: .any)
                .matching(identifier: "status.990")
                .firstMatch
            for _ in 0..<18 where !post.isHittable { app.swipeUp() }
            XCTAssertTrue(post.isHittable, "Two-photo post never became visible")
            XCTAssertTrue(post.label.contains("2 attachments"), "Post is not multi-photo")
            shoot("65-timeline-two-photo")
        }

        func testTimelineQuoteCard() {
            launch()
            let post = app.descendants(matching: .any)
                .matching(identifier: "status.989")
                .firstMatch
            for _ in 0..<18 where !post.isHittable { app.swipeUp() }
            XCTAssertTrue(post.isHittable, "Quote post never became visible")
            let quote = app.buttons["quotedStatus.998"]
            XCTAssertTrue(quote.waitForExistence(timeout: 20), "Quoted status did not load")
            XCTAssertTrue(quote.isHittable, "Quoted status is not visible in its row")
            shoot("66-timeline-quote")
        }

        func testTimelineLongFederatedIdentity() {
            launch()
            let post = app.descendants(matching: .any)
                .matching(identifier: "status.988")
                .firstMatch
            for _ in 0..<18 where !post.isHittable { app.swipeUp() }
            XCTAssertTrue(post.isHittable, "Remote author post never became visible")
            XCTAssertTrue(post.label.contains("Field Notes from the Northern Coast"))
            shoot("67-timeline-long-federated-handle")
        }

        func testLargeText() {
            launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"])
            sleep(1)
            shoot("41-large-text-home")
            app.openDirectMessages()
            sleep(1)
            shoot("42-large-text-messages")
        }

        /// This test used to be called `testDarkModeAndLargeText` and only ever
        /// changed the text size. Nothing had looked at the app in the dark.
        func testDarkMode() {
            XCUIDevice.shared.appearance = .dark
            defer { XCUIDevice.shared.appearance = .light }
            launch()
            sleep(1)
            shoot("47-dark-home")
            XCTAssertTrue(app.selectMode("Photos"))
            sleep(2)
            shoot("48-dark-photos")
            app.openDirectMessages()
            sleep(1)
            shoot("49-dark-messages")
            if app.openSettingsFromBrowseMenu() {
                sleep(1)
                shoot("50-dark-settings")
            }
        }

        /// A conversation opens as a chat, and a message typed at its foot
        /// lands in it as your own bubble.
        func testConversationThreadSendsMessage() {
            launch()
            app.openDirectMessages()
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unread. Bob'"))
                .firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "No conversation row")
            row.tap()
            XCTAssertTrue(
                app.labelled("Private conversation").waitForExistence(timeout: 20),
                "Thread header missing")
            XCTAssertTrue(
                app.labelled("Test post number 2 with").waitForExistence(timeout: 20),
                "Last message not shown as a bubble")
            shoot("53-conversation-thread")

            let field = app.descendants(matching: .any)
                .matching(identifier: "conversation.field").firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 20), "Message field missing")
            field.tap()
            field.typeText("Hello from the thread")
            app.buttons["Send"].firstMatch.tap()
            XCTAssertTrue(
                app.labelled("Hello from the thread").waitForExistence(timeout: 20),
                "Sent message did not appear")
            shoot("54-conversation-sent")

            // And one behind a warning, written above the message.
            app.buttons["conversation.warningToggle"].firstMatch.tap()
            let warning = app.descendants(matching: .any)
                .matching(identifier: "conversation.warning").firstMatch
            XCTAssertTrue(
                warning.waitForExistence(timeout: 20), "No field for the content warning")
            shoot("54b-conversation-warning-field")
            warning.tap()
            warning.typeText("Lunch plans")
            field.tap()
            field.typeText("Soup of the day")
            shoot("54c-conversation-warning-written")
            app.buttons["Send"].firstMatch.tap()
            let bubble = app.descendants(matching: .any).matching(
                NSPredicate(format: "label BEGINSWITH 'You,' AND label CONTAINS 'Lunch plans'")
            ).firstMatch
            XCTAssertTrue(
                bubble.waitForExistence(timeout: 20),
                "The warned message did not appear behind its warning")
            XCTAssertTrue(
                app.labelled("Soup of the day").waitForNonExistence(timeout: 20),
                "The warned message is shown at once")
            shoot("54d-conversation-warned")
        }

        /// A video card opens the watch page rather than the thread: player,
        /// title, follow button, action pills and comments.
        func testVideoWatchPageOpens() {
            launch()
            XCTAssertTrue(app.selectMode("Videos"))
            let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '"))
                .firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 20), "No video card")
            card.tap()
            XCTAssertTrue(
                app.staticTexts["Comments"].waitForExistence(timeout: 20), "Watch page missing")
            // The mock's video is the signed-in account's own, so there is no
            // Follow button to look for; the action pills are the check.
            XCTAssertTrue(app.buttons["Reply"].firstMatch.exists, "Action pills missing")
            XCTAssertTrue(
                app.labelled("Reply 1 to that").waitForExistence(timeout: 20),
                "Comments did not load")
            shoot("55-video-watch")
        }

        /// Signed out, the app is one screen: the logo, one line, the field and
        /// Continue — and Continue goes straight on to the server's own web
        /// login, with nothing in between.
        func testSignInIsOneScreen() {
            app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockNoAccount"]
            app.launch()
            let field = app.textFields["sign-in-server-field"]
            XCTAssertTrue(field.waitForExistence(timeout: 20), "Sign-in screen missing")
            XCTAssertTrue(app.labelled("A calmer client").exists, "Tagline missing")
            let next = app.buttons["sign-in-continue"]
            XCTAssertTrue(next.exists)
            // With nothing typed, Continue goes to the field rather than on.
            next.tap()
            let error = app.identified("sign-in-error")
            XCTAssertFalse(
                error.exists, "An empty field is not an error")
            for gone in ["Skip", "Not now", "I'll choose a server later", "Agree and continue"] {
                XCTAssertFalse(app.buttons[gone].exists, "\(gone) is back on the first screen")
            }
            shoot("sign-in-idle")

            // The rules are one tap away, to read — nothing to accept there.
            openCommunityRules()
            XCTAssertTrue(
                app.navigationBars["Community rules"].waitForExistence(timeout: 20),
                "The community rules did not open")
            XCTAssertTrue(app.labelled("No abuse, ever").exists)
            XCTAssertFalse(app.buttons["Agree and continue"].exists)
            shoot("sign-in-rules")
            app.navigationBars["Community rules"].buttons["Done"].tap()

            // What a server is, without leaving the screen.
            app.buttons["sign-in-what-is-a-server"].tap()
            XCTAssertTrue(
                app.labelled("Accounts are created on the server").waitForExistence(timeout: 20),
                "The server explanation did not open")
            shoot("sign-in-what-is-a-server")
            let dismissRegion = app.otherElements["PopoverDismissRegion"]
            if dismissRegion.exists {
                dismissRegion.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
            }

            // Somebody with no account anywhere is told where to get one: the
            // Aloha Directory first, a Mastodon server second.
            app.buttons["sign-in-no-account"].tap()
            XCTAssertTrue(
                app.navigationBars["Get an account"].waitForExistence(timeout: 20),
                "Where to get an account did not open")
            XCTAssertTrue(
                app.descendants(matching: .any)["sign-in-find-aloha-server"].exists,
                "No Aloha Directory link")
            XCTAssertTrue(
                app.descendants(matching: .any)["sign-in-find-mastodon-server"].exists,
                "No Mastodon link")
            shoot("sign-in-no-account")
            app.navigationBars["Get an account"].buttons["Done"].tap()

            // A server that does not answer: one line under the field, the
            // field kept, and the escape hatches tucked under it.
            field.tap()
            field.typeText("nothing.example.test")
            next.tap()
            XCTAssertTrue(error.waitForExistence(timeout: 20), "No inline error")
            shoot("sign-in-invalid-server-error")
            XCTAssertEqual(field.value as? String, "nothing.example.test")
            XCTAssertTrue(app.buttons["Copy setup instructions for the admin"].exists)
            XCTAssertTrue(app.buttons["Advanced"].exists || app.labelled("Advanced").exists)
            XCTAssertFalse(app.buttons["Try again"].exists, "Continue already tries again")
            shoot("sign-in-error")

            // Editing clears the line; Return continues; the web login comes
            // straight after, with Continue saying it is working meanwhile.
            field.tap()
            field.typeText(
                String(repeating: XCUIKeyboardKey.delete.rawValue, count: 24) + "cloud.example.test"
            )
            XCTAssertFalse(error.exists, "A stale error stayed under a new address")
            field.typeText("\n")
            let prompt = webLoginPrompt()
            XCTAssertTrue(
                prompt.waitForExistence(timeout: 20), "Continue did not go on to the web login")
            XCTAssertTrue(
                app.buttons["sign-in-continue"].label.contains("Connecting"),
                "Continue did not show it was working")
            shoot("sign-in-connecting")

            // Closing the web login is a change of mind, not a failure.
            prompt.buttons["Cancel"].firstMatch.tap()
            expectation(
                for: NSPredicate(format: "label == 'Continue'"),
                evaluatedWith: app.buttons["sign-in-continue"])
            waitForExpectations(timeout: 10)
            XCTAssertFalse(error.exists, "Cancelling the web login showed an error")
            XCTAssertEqual(field.value as? String, "cloud.example.test")
        }

        /// Signed out, at the list of servers of the Aloha Directory.
        private func openDirectory(_ arguments: [String] = []) {
            app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockNoAccount"] + arguments
            app.launch()
            let help = app.buttons["sign-in-no-account"]
            XCTAssertTrue(help.waitForExistence(timeout: 20), "Sign-in screen missing")
            for _ in 0..<4 where !help.isHittable { app.scrollViews.firstMatch.swipeUp() }
            help.tap()
            let entry = app.identified("sign-in-find-aloha-server")
            XCTAssertTrue(entry.waitForExistence(timeout: 20), "No way to the directory")
            entry.tap()
        }

        /// The servers of the Aloha Directory inside the app: what each one
        /// offers in words, the Bluesky filter, one that has filled up since,
        /// and one to sign in at.
        func testFindAServerInTheDirectory() {
            openDirectory()
            let atelier = app.buttons["directory-server-atelier.example.com"]
            XCTAssertTrue(atelier.waitForExistence(timeout: 20), "No servers in the list")
            for words in ["Works with Bluesky", "Open sign-up", "A few places left", "France"] {
                XCTAssertTrue(atelier.label.contains(words), "\(words) not in \(atelier.label)")
            }
            sleep(1)
            shoot("directory-list")

            let reef = app.buttons["directory-server-reef.example.net"]
            for _ in 0..<4 where !reef.isHittable { app.swipeUp() }
            XCTAssertTrue(reef.label.contains("No Bluesky"))
            reef.tap()
            XCTAssertTrue(
                app.labelled("The Reef takes no new accounts right now")
                    .waitForExistence(timeout: 20), "A full server did not say so")
            sleep(1)
            XCTAssertTrue(
                app.identified("directory-refusal").isHittable,
                "What the server said is outside the screen")
            shoot("directory-filled-up")

            let filter = app.switches["directory-only-bluesky"]
            for _ in 0..<4 where !filter.isHittable { app.swipeDown() }
            filter.switches.firstMatch.tap()
            expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: reef)
            waitForExpectations(timeout: 10)
            shoot("directory-bluesky-only")

            atelier.tap()
            XCTAssertTrue(
                app.buttons["directory-create-account"].waitForExistence(timeout: 20),
                "The server did not open")
            sleep(1)
            shoot("directory-server")
            app.buttons["directory-sign-in"].tap()
            let field = app.textFields["sign-in-server-field"]
            expectation(
                for: NSPredicate(format: "value == 'atelier.example.com'"), evaluatedWith: field)
            waitForExpectations(timeout: 20)
            // The mock server answers for one address only, so an error here
            // is the sign-in having gone on with this one.
            XCTAssertTrue(
                app.identified("sign-in-error").waitForExistence(timeout: 20),
                "The sign-in did not continue")
        }

        /// Without servers to show, the website and the address field are
        /// still offered.
        func testDirectoryWithoutServers() {
            for (argument, state) in [
                ("-AlohaMockDirectoryEmpty", "No servers are listed yet"),
                ("-AlohaMockDirectoryFailing", "couldn't be loaded"),
            ] {
                openDirectory([argument])
                XCTAssertTrue(
                    app.labelled(state).waitForExistence(timeout: 20), "\(state) not shown")
                XCTAssertTrue(app.identified("directory-website").exists, "No link to the website")
                sleep(1)
                shoot(
                    argument == "-AlohaMockDirectoryEmpty" ? "directory-empty" : "directory-failed")
                app.buttons["directory-enter-address"].tap()
                XCTAssertTrue(
                    app.textFields["sign-in-server-field"].waitForExistence(timeout: 20))
                app.terminate()
            }
        }

        /// At the largest text size a server's facts wrap rather than end in
        /// an ellipsis, and the two ways on stay reachable.
        func testDirectoryAtAccessibilityTextSize() {
            openDirectory([
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ])
            let atelier = app.buttons["directory-server-atelier.example.com"]
            XCTAssertTrue(atelier.waitForExistence(timeout: 20), "No servers in the list")
            sleep(1)
            shoot("directory-large-text")
            for _ in 0..<6 where !atelier.isHittable { app.swipeUp() }
            atelier.tap()
            let signIn = app.buttons["directory-sign-in"]
            XCTAssertTrue(signIn.waitForExistence(timeout: 20))
            for _ in 0..<6 where !signIn.isHittable { app.swipeUp() }
            XCTAssertTrue(signIn.isHittable, "Signing in unreachable with large text")
            shoot("directory-server-large-text")
        }

        /// The largest text size still reaches the field and Continue.
        func testSignInAtAccessibilityTextSize() {
            app = XCUIApplication.tour()
            app.launchArguments = [
                "-AlohaMockServer", "-AlohaMockNoAccount",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
            ]
            app.launch()
            let field = app.textFields["sign-in-server-field"]
            XCTAssertTrue(field.waitForExistence(timeout: 20))
            for _ in 0..<3 where !field.isHittable { app.scrollViews.firstMatch.swipeUp() }
            XCTAssertTrue(field.isHittable, "Server field unreachable with large text")
            field.tap()
            field.typeText("cloud.example.test")
            let next = app.buttons["sign-in-continue"]
            for _ in 0..<3 where !next.isHittable { app.scrollViews.firstMatch.swipeUp() }
            XCTAssertTrue(next.isHittable, "Continue unreachable above keyboard")
            shoot("sign-in-large-text")
        }

        /// "Add account" is the same screen as a sheet, with Cancel.
        func testAddAccountIsTheSameScreen() {
            launch()
            XCTAssertTrue(app.openFromAccountMenu("Add account…"), "No Add account in the menu")
            XCTAssertTrue(
                app.navigationBars["Add account"].waitForExistence(timeout: 20),
                "Add account did not open")
            XCTAssertTrue(app.textFields["sign-in-server-field"].exists)
            XCTAssertTrue(app.buttons["sign-in-continue"].exists)
            shoot("sign-in-add-account")
            app.navigationBars["Add account"].buttons["Cancel"].tap()
            XCTAssertTrue(app.labelled("Test post number 1").waitForExistence(timeout: 20))
        }

        /// The line "By continuing you agree to the community rules.", which
        /// is a button as a whole.
        private func openCommunityRules() {
            app.buttons["sign-in-community-rules"].tap()
        }

        /// The system's "wants to use … to sign in" prompt that opens the web
        /// login. Springboard shows it on some releases, the app on others.
        private func webLoginPrompt() -> XCUIElement {
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let predicate = NSPredicate(format: "label CONTAINS[c] 'Sign In'")
            for _ in 0..<20 {
                let inApp = app.alerts.matching(predicate).firstMatch
                if inApp.exists { return inApp }
                let system = springboard.alerts.matching(predicate).firstMatch
                if system.exists { return system }
                sleep(1)
            }
            return springboard.alerts.matching(predicate).firstMatch
        }
    }
#endif
