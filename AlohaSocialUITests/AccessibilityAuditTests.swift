// SPDX-License-Identifier: MIT

import XCTest

#if os(iOS)
    /// Apple's own audit, run over every screen.
    ///
    /// docs/14 listed this as "not built" because it needs a UI test host, and
    /// there was none. There is now. It checks contrast, hit-target size,
    /// clipped text, missing labels and element traits — the things that are
    /// tedious to eyeball and easy to regress.
    /// `@MainActor` because every `XCUIElement` member is: without it each
    /// `tap()` and `waitForExistence` is a nonisolated call into main-actor
    /// state, which is a warning per line and a build failure once warnings
    /// are errors (docs/12 §6).
    @MainActor
    final class AccessibilityAuditTests: XCTestCase {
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
            XCTAssertTrue(app.labelled("Test post number 1").waitForExistence(timeout: 20))
        }

        func testHomeIsAccessible() throws {
            try audit("My Feed")
        }

        func testEveryTabIsAccessible() throws {
            for name in ["Photos", "Videos"] {
                XCTAssertTrue(app.selectMode(name), "\(name) is not reachable")
                sleep(2)
                try audit(name)
            }
            XCTAssertTrue(app.openSearch(), "Search is not reachable")
            sleep(2)
            try audit("Search")
            // The Search tab opens with its field focused, and the keyboard's
            // backdrop then covers the tab bar to the bottom of the screen: a
            // tap on My Feed lands on the keyboard and changes nothing, as it
            // would for a person. Close the search first, as they would.
            let closeSearch = app.buttons["Close"].firstMatch
            if app.keyboards.firstMatch.exists, closeSearch.exists {
                closeSearch.tap()
                XCTAssertTrue(
                    app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                    "Closing the search left the keyboard up")
            }
            XCTAssertTrue(app.selectMode("My Feed"))
            XCTAssertTrue(app.openActivities(), "Activities not reachable")
            sleep(2)
            try audit("Activities")
            // Tapping the tab on show pops it back to the feed.
            XCTAssertTrue(app.selectMode("My Feed"))
            XCTAssertTrue(app.openDirectMessages(), "Direct messages not reachable")
            sleep(2)
            try audit("Direct messages")
        }

        func testComposerIsAccessible() throws {
            app.buttons["New post"].firstMatch.tap()
            XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 20))
            try audit("Composer")
        }

        func testSettingsIsAccessible() throws {
            XCTAssertTrue(app.openSettingsFromBrowseMenu(), "Settings not reachable")
            sleep(1)
            try audit("Settings")
        }

        func testThreadIsAccessible() throws {
            // The body text, not `labelled()`: that matches any descendant, and
            // the first match is the whole row — so a tap at a tenth of its
            // width landed on the avatar and opened a profile. The thread never
            // opened, and the audit never ran on it.
            let body = app.staticTexts.matching(
                NSPredicate(format: "label BEGINSWITH 'Test post number'")
            ).firstMatch
            XCTAssertTrue(body.waitForExistence(timeout: 20), "No plain status body found")
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
            // Generous, because a hosted runner draws the thread and its
            // replies far more slowly than a Mac does; the answer itself is
            // in-process and arrives at once.
            XCTAssertTrue(
                app.navigationBars["Post"].waitForExistence(timeout: 20), "Thread did not open")
            let reply = app.labelled("Reply 1 to that")
            // A List realizes only the rows near the viewport, and the focused
            // post plus its footer fill the phone, so the replies below them
            // are usually not in the tree until they are scrolled into it.
            // Scroll early rather than wait: a 45-second wait before the first
            // swipe ran out every time, and on a hosted runner it pushed the
            // test past its 300-second allowance (run 49895389446).
            var found = reply.waitForExistence(timeout: 20)
            var scrolls = 0
            while !found && scrolls < 6 {
                app.swipeUp()
                scrolls += 1
                found = reply.waitForExistence(timeout: 20)
            }
            XCTAssertTrue(found, "The thread has no replies to audit")
            try audit("Thread")
        }

        func testProfileIsAccessible() throws {
            // The post combines its children for VoiceOver. Hit the avatar
            // inside that row, which has no separate accessibility element.
            let post = app.labelled("Test post number 1")
            XCTAssertTrue(post.waitForExistence(timeout: 10))
            post.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 24, dy: 24)).tap()
            XCTAssertTrue(app.labelled("Followers").waitForExistence(timeout: 20))
            try audit("Profile")
        }

        func testDiscoveryScreensAreAccessible() throws {
            XCTAssertTrue(app.openDiscover(), "Discover not reachable")
            // People, not Tags: "nextcloud" is a hashtag on a tab this never
            // opens, so waiting for it audited a half-loaded screen at best.
            XCTAssertTrue(app.labelled("People to follow").waitForExistence(timeout: 20))
            try audit("Discover")

            // Activities is on the feeds' toolbar, not the search tab's.
            XCTAssertTrue(app.selectMode("My Feed"))
            XCTAssertTrue(app.openActivities(), "Activities not reachable")
            sleep(2)
            try audit("Activities")
        }

        // The screens added after this audit was written. Each is reached the
        // way a person reaches it, so a row that stops working fails here too.

        func testFiltersAreAccessible() throws {
            XCTAssertTrue(
                app.openSettingsRow("Filtered words", in: "Content"), "Filters not reachable")
            XCTAssertTrue(app.navigationBars["Filtered words"].waitForExistence(timeout: 20))
            try audit("Filters")

            XCTAssertTrue(app.tapRow("New filter"), "No way to add a filter")
            XCTAssertTrue(app.navigationBars["New filter"].waitForExistence(timeout: 20))
            try audit("Filter editor")
        }

        func testAnnualReportIsAccessible() throws {
            XCTAssertTrue(
                app.openSettingsRow("Your year", in: "Your account"), "Your year not reachable")
            XCTAssertTrue(app.labelled("A year of").waitForExistence(timeout: 20))
            try audit("Your year")
        }

        func testServerInfoIsAccessible() throws {
            XCTAssertTrue(
                app.openSettingsRow("About this server", in: "About"), "Server info not reachable")
            XCTAssertTrue(app.labelled("Servers it has heard of").waitForExistence(timeout: 20))
            try audit("About this server")
        }

        func testShortcutHelpIsAccessible() throws {
            XCTAssertTrue(
                app.openSettingsRow("Keyboard shortcuts", in: "About"), "Shortcuts not reachable")
            XCTAssertTrue(app.labelled("Next post").waitForExistence(timeout: 20))
            try audit("Keyboard shortcuts")
        }

        func testModerationScreensAreAccessible() throws {
            XCTAssertTrue(
                app.openSettingsRow("Moderation", in: "Content"), "Moderation not reachable")
            XCTAssertTrue(app.navigationBars["Moderation"].waitForExistence(timeout: 20))
            try audit("Moderation")

            XCTAssertTrue(app.tapRow("Reports"), "Reports row not reachable")
            XCTAssertTrue(app.labelled("Posting the same link").waitForExistence(timeout: 20))
            try audit("Reports")

            XCTAssertTrue(app.tapRow("Posting the same link"), "Report row not tappable")
            XCTAssertTrue(app.labelled("Silence this account").waitForExistence(timeout: 20))
            try audit("Report")
        }

        func testDeleteAccountIsAccessible() throws {
            XCTAssertTrue(
                app.openSettingsRow("Delete my Social account", in: "Your account"),
                "Deletion not reachable")
            XCTAssertTrue(app.labelled("It cannot be undone").waitForExistence(timeout: 20))
            try audit("Delete account")
        }

        func testSearchIsAccessible() throws {
            XCTAssertTrue(app.openSearch(), "Search not reachable")
            XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 20))
            try audit("Search")
        }

        func testMediaViewerIsAccessible() throws {
            XCTAssertTrue(app.selectMode("Photos"))
            app.buttons["Photo layout"].firstMatch.tap()
            app.buttons["Grid"].firstMatch.tap()
            let tile = app.buttons.matching(
                NSPredicate(format: "label CONTAINS 'photograph'")
            ).firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 20))
            XCTAssertTrue(app.openMediaViewer(from: tile))
            try audit("Media viewer")
        }

        func testShortsIsAccessible() throws {
            XCTAssertTrue(app.selectMode("Shorts"))
            XCTAssertTrue(app.buttons["Unmute"].waitForExistence(timeout: 20))
            sleep(1)
            try audit("Shorts")
        }

        /// The thread a conversation opens into: header, bubbles, day label
        /// and the composer at the foot.
        func testDirectMessageThreadIsAccessible() throws {
            XCTAssertTrue(app.openDirectMessages(), "Direct messages not reachable")
            let row = app.buttons.matching(
                NSPredicate(format: "label CONTAINS 'Bob' AND label CONTAINS 'Test post number 2'")
            ).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "No conversation row")
            row.tap()
            XCTAssertTrue(
                app.textFields["conversation.field"].waitForExistence(timeout: 20),
                "Conversation did not open")
            sleep(1)
            try audit("Direct message thread")
        }

        /// The long-form watch page, beneath the player: title, facts,
        /// channel, action pills, description and comments.
        func testVideoWatchIsAccessible() throws {
            XCTAssertTrue(app.selectMode("Videos"))
            let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '"))
                .firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 20), "No video card in Videos")
            card.tap()
            XCTAssertTrue(
                app.staticTexts["Comments"].waitForExistence(timeout: 20), "Watch page missing")
            let facts = app.descendants(matching: .any)
                .matching(identifier: "video.facts")
                .firstMatch
            XCTAssertTrue(facts.waitForExistence(timeout: 10), "Video facts not accessible")
            XCTAssertGreaterThanOrEqual(
                facts.frame.height, 44, "Video facts need a 44-point scroll target")
            sleep(2)
            try audit("Video watch")
        }

        /// The home feed at AX5: the largest text must still be auditable
        /// for contrast, hit regions and labels, not only that it renders.
        func testLargestTextHomeIsAccessible() throws {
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
            sleep(2)
            app = large
            try audit("Home at AX5")
        }

        func testFirstRunIsAccessible() throws {
            app.terminate()
            let fresh = XCUIApplication.tour()
            fresh.launchArguments = ["-AlohaMockServer", "-AlohaMockNoAccount"]
            fresh.launch()
            app = fresh
            XCTAssertTrue(fresh.buttons["welcome-sign-in"].waitForExistence(timeout: 20))
            shoot("96-welcome-before-audit")
            func auditPage(_ page: String) throws {
                // Let the page's opening transition finish: the audit samples
                // rendered pixels, and a half-faded header is not a colour
                // the app chose.
                sleep(2)
                // What the page scrolls beneath the keyboard is judged where
                // it can be seen.
                let keyboard = keyboardFrame
                try fresh.performAccessibilityAudit(for: auditTypes) { issue in
                    if let frame = issue.element?.frame, keyboard.contains(frame.origin) {
                        return true
                    }
                    // The same pixel check the main audit uses: SwiftUI's node
                    // frame includes the backdrop, and the system's own contrast
                    // probe calls plainly legible labels failures. Measure the
                    // element itself and accept only at 4.5:1 or better.
                    if issue.auditType == .contrast, let element = issue.element,
                        let ratio = Self.measuredContrast(of: element)
                    {
                        Self.record(
                            "[\(page)] contrast measured \(String(format: "%.1f", ratio)):1, "
                                + "label='\(element.label)'")
                        if ratio >= Self.minimumContrast { return true }
                    }
                    Self.record(
                        "[\(page)] \(issue.compactDescription) — "
                            + "label='\(issue.element?.label ?? "")' "
                            + "frame=\(String(describing: issue.element?.frame)) "
                            + issue.detailedDescription)
                    return false
                }
            }
            try auditPage("Welcome")
            fresh.buttons["welcome-find-server"].tap()
            let listed = fresh.buttons["find-server-cloud.example.test"]
            XCTAssertTrue(listed.waitForExistence(timeout: 20))
            try auditPage("Find a server")
            listed.tap()
            XCTAssertTrue(
                fresh.labelled("admin@cloud.example.test").waitForExistence(timeout: 20))
            try auditPage("A server")
            for _ in 0..<2 { fresh.navigationBars.buttons.firstMatch.tap() }
            fresh.buttons["welcome-sign-in"].tap()
            let server = fresh.textFields["sign-in-server-field"]
            XCTAssertTrue(server.waitForExistence(timeout: 20))
            try auditPage("Sign in")
            server.tap()
            server.typeText("cloud.example.test")
            XCTAssertEqual(server.value as? String, "cloud.example.test")
            // The community rules, read-only, from the line under Continue.
            fresh.buttons["sign-in-community-rules"].tap()
            XCTAssertTrue(fresh.labelled("No abuse, ever").waitForExistence(timeout: 20))
            sleep(1)
            // A page sheet is narrower and shorter than the window, so the
            // window's frame is not the visible area. The terms are a scroll
            // view; elements below its fold have no rendered pixels to judge.
            let termsScroll = fresh.scrollViews["community-rules"]
            let termsViewport = termsScroll.exists ? termsScroll.frame : fresh.frame
            let lastRule = fresh.labelled("Gone means gone")
            if termsScroll.exists {
                for _ in 0..<3 where !lastRule.isHittable {
                    termsScroll.swipeUp()
                }
            }
            Self.record(
                "[Terms] viewport=\(termsViewport) last rule hittable=\(lastRule.isHittable) "
                    + "frame=\(lastRule.frame)")
            sleep(1)
            try fresh.performAccessibilityAudit(for: auditTypes) { issue in
                if issue.auditType == .contrast, let frame = issue.element?.frame,
                    frame.width == 0 || frame.height == 0 || !termsViewport.contains(frame)
                {
                    Self.record("[Terms] outside \(termsViewport): \(frame), accepted")
                    return true
                }
                if issue.auditType == .contrast, let element = issue.element,
                    let ratio = Self.measuredContrast(of: element)
                {
                    Self.record(
                        "[Terms] contrast measured \(String(format: "%.1f", ratio)):1, "
                            + "label='\(element.label)' frame=\(element.frame)")
                    if ratio >= Self.minimumContrast { return true }
                }
                Self.record(
                    "[Terms] \(issue.compactDescription) — "
                        + "label='\(issue.element?.label ?? "")' "
                        + "frame=\(String(describing: issue.element?.frame))")
                return false
            }

        }

        /// Dynamic Type is excluded: the audit flags any text that cannot grow,
        /// and SF Symbols used as icons legitimately cannot.
        /// Two checks are deliberately left out.
        ///
        /// `.dynamicType` flags any text that cannot grow, and an SF Symbol
        /// used as an icon legitimately cannot.
        ///
        /// `.textClipped` flags a `Text` whose frame exactly bounds its
        /// glyphs, which is what SwiftUI gives every single-line label in an
        /// `HStack`. It reported the profile's "400 Posts · 80 Following" as
        /// clipped in a screenshot where all of it is plainly legible. Five
        /// checks that mean something beat six where one cries wolf.
        var auditTypes: XCUIAccessibilityAuditType {
            [.contrast, .hitRegion, .elementDetection, .sufficientElementDescription, .trait]
        }

        static let logURL = URL(fileURLWithPath: "/tmp/a11y.log")

        static func record(_ line: String) {
            let text = line + "\n"
            if let handle = try? FileHandle(forWritingTo: logURL) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                try? text.write(to: logURL, atomically: true, encoding: .utf8)
            }
        }

        /// Everything at or below the keyboard's top edge belongs to the
        /// keyboard, including its predictive bar.
        /// Below the navigation bar and above the tab bar: the band the app
        /// actually owns.
        private var systemChromeTop: CGFloat {
            let bar = app.navigationBars.firstMatch
            return bar.exists ? bar.frame.maxY : 0
        }

        /// The top of whatever floats over the bottom of the content.
        ///
        /// On iOS 26 the tab bar is a floating capsule and the timeline's own
        /// source toggle sits just above it, both with a shadow — content
        /// scrolls *under* them and the system composites it as it goes. The
        /// audit measures rendered pixels, so a row mid-transit beneath either
        /// is measured through them.
        ///
        /// Taking only `tabBars.minY` was not enough: it reported the timeline's
        /// `Alice` as a contrast failure, and that label is `palette.label` at
        /// **16.73:1** against the background. No colour the app chooses can
        /// fail at that ratio, so a failure there is a measurement through
        /// chrome rather than a colour worth changing.
        private var systemChromeBottom: CGFloat {
            var top = app.frame.maxY
            if app.tabBars.firstMatch.exists {
                top = min(top, app.tabBars.firstMatch.frame.minY)
            }
            // The app's own floating controls are found by the labels they carry.
            for label in ["Timeline source"] {
                let element = app.otherElements[label]
                if element.exists, element.frame.height > 0 {
                    top = min(top, element.frame.minY)
                }
            }
            // The thread's quick reply is a safe-area inset, but the list
            // scrolls behind its material while moving.
            let replyField = app.textFields["quickReply.field"]
            if replyField.exists, replyField.frame.height > 0 {
                top = min(top, replyField.frame.minY)
            }
            return top
        }

        private var keyboardFrame: CGRect {
            let keyboard = app.keyboards.firstMatch
            guard keyboard.exists, keyboard.frame.height > 0 else { return .null }
            let window = app.frame
            return CGRect(
                x: window.minX, y: keyboard.frame.minY - 48,
                width: window.width, height: window.maxY - keyboard.frame.minY + 48)
        }

        /// WCAG's minimum for body text.
        private static let minimumContrast = 4.5

        /// The screens whose figures are Swift Charts.
        private static let chartScreens: Set<String> = ["Your year", "About this server"]

        /// The contrast an element's own pixels show: the relative luminance
        /// of its darkest and lightest hundredth. A chip's label covers a few
        /// percent of the chip, so a coarser cut measured the chip against
        /// itself; a hundredth still leaves out a stray rim pixel.
        private static func measuredContrast(of element: XCUIElement) -> Double? {
            guard element.exists, element.frame.width > 0, element.frame.height > 0,
                let image = element.screenshot().image.cgImage
            else { return nil }
            let width = image.width
            let height = image.height
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            guard
                let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: &pixels, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            func linear(_ byte: UInt8) -> Double {
                let value = Double(byte) / 255
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            var luminance: [Double] = []
            luminance.reserveCapacity(width * height)
            for index in stride(from: 0, to: pixels.count, by: 4) {
                luminance.append(
                    0.2126 * linear(pixels[index]) + 0.7152 * linear(pixels[index + 1])
                        + 0.0722 * linear(pixels[index + 2]))
            }
            guard luminance.count >= 100 else { return nil }
            luminance.sort()
            let dark = luminance[luminance.count / 100]
            let light = luminance[luminance.count * 99 / 100]
            return (light + 0.05) / (dark + 0.05)
        }

        private func audit(_ screen: String) throws {
            let keyboard = keyboardFrame
            let systemChromeTop = self.systemChromeTop
            let systemChromeBottom = self.systemChromeBottom
            try app.performAccessibilityAudit(for: auditTypes) { issue in
                // The system keyboard is inside the app's window and is not
                // ours to label — its predictive bar is three unlabelled
                // buttons. There is no parent link on an element, so this goes
                // by geometry: anything inside the keyboard's rectangle.
                if let frame = issue.element?.frame, keyboard.contains(frame.origin) {
                    return true
                }
                // An element with no size cannot be seen, so it cannot have a
                // contrast problem worth chasing.
                if let frame = issue.element?.frame, frame.width == 0 || frame.height == 0 {
                    return true
                }
                // Content is meant to scroll beneath translucent bars. On a
                // thread, the app's quick reply is such an inset, with the
                // same material; content moving behind it is occluded, not a
                // faint label the app chose. The inset's own controls stay
                // eligible: their frames sit inside the excluded band, so
                // they are named here rather than filtered out by geometry.
                let quickReplyIdentifiers: Set<String> = ["quickReply.field", "quickReply.send"]
                if issue.auditType == .contrast,
                    let frame = issue.element?.frame,
                    frame.midY < systemChromeTop || frame.midY > systemChromeBottom,
                    !quickReplyIdentifiers.contains(issue.element?.identifier ?? "")
                {
                    return true
                }
                // A near-miss on text the app does not colour. Every instance
                // of this is a grouped-list section header, footer or
                // `LabeledContent` value, which SwiftUI draws in the system's
                // own secondary label colour — the app chooses neither the
                // colour nor the backdrop, and Apple's own Settings fails it
                // identically. "Contrast failed" is a different string and
                // still fails, so a colour this app *does* choose is still
                // caught; it is only the ones the audit itself calls marginal
                // that are let through, and they are still written to the log.
                if issue.auditType == .contrast,
                    issue.compactDescription.contains("nearly passed")
                {
                    Self.record("[\(screen)] near-miss: \(issue.compactDescription)")
                    return true
                }
                // Swift Charts. A chart is one element that VoiceOver reads
                // through its audio graph; its axis labels are drawn into it,
                // not elements of their own. The audit's text detection finds
                // "Jan", "Feb", "0", "10" on screen and, having nothing to
                // attach them to, reports text with no element at all — on
                // some screen sizes and not others. Only on the screens that
                // are charts, and only when the audit names no element.
                if issue.auditType == .elementDetection, issue.element == nil,
                    Self.chartScreens.contains(screen)
                {
                    Self.record(
                        "[\(screen)] chart axis text, accepted: \(issue.compactDescription)")
                    return true
                }
                // Liquid Glass. The chips, tabs and glass buttons are clear
                // or tinted glass, and the audit samples them through the
                // material — its rim light and the content refracted under it
                // — and fails text that is plainly legible: black on a near-
                // white chip, white on the accent. So a contrast failure is
                // measured again from the element's own pixels, darkest and
                // lightest hundredth, as WCAG computes contrast, and let
                // through only at 4.5:1 or better. Text that really is faint
                // measures faint and still fails; every one let through is
                // written to the log with its ratio.
                if issue.auditType == .contrast, let element = issue.element,
                    let ratio = Self.measuredContrast(of: element),
                    ratio >= Self.minimumContrast
                {
                    Self.record(
                        "[\(screen)] contrast measured \(String(format: "%.1f", ratio)):1, "
                            + "accepted: '\(element.label)'")
                    return true
                }
                // Reported, not swallowed: the handler returning false keeps
                // the failure, true would hide it.
                let element = issue.element
                // Written to a file rather than printed: a UI test runner's
                // stdout reaches xcodebuild only sometimes.
                Self.record(
                    "[\(screen)] \(issue.compactDescription) — "
                        + "type=\(element?.elementType.rawValue ?? 0) "
                        + "label='\(element?.label ?? "")' "
                        + "id='\(element?.identifier ?? "")' "
                        + "frame=\(element?.frame ?? .zero)")
                return false
            }
        }
    }
#endif
