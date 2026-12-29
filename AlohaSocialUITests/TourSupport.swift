// SPDX-License-Identifier: MIT

import XCTest

#if canImport(UIKit)
    import UIKit
#endif

#if os(iOS)
    extension XCTestCase {
        /// The mean luminance of a region of the screen, 0 (black) to 1 (white),
        /// where the region is given in fractions of the screen so it does not
        /// have to be restated per device.
        ///
        /// Everything else in these tours asks whether an element exists and is
        /// labelled. Nothing asked what colour it was drawn in, which is how a
        /// composer that had lost the app's theme — cream, in an app running
        /// Black — passed a forty-screen tour and an accessibility audit
        /// without a single failure.
        ///
        /// A region rather than a pixel: the caret, antialiasing and a sheet's
        /// shadow all move individual pixels, and the question is about the
        /// surface. Averaging is done by drawing the crop into a 1×1 context.
        @MainActor
        func meanLuminance(
            of region: CGRect, in screenshot: XCUIScreenshot
        ) -> Double? {
            guard let image = screenshot.image.cgImage else { return nil }
            let size = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
            let crop = CGRect(
                x: region.minX * size.width, y: region.minY * size.height,
                width: region.width * size.width, height: region.height * size.height
            ).integral
            guard crop.width >= 1, crop.height >= 1,
                let sample = image.cropping(to: crop)
            else { return nil }

            var pixel: [UInt8] = [0, 0, 0, 0]
            guard
                let context = CGContext(
                    data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.interpolationQuality = .medium
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))

            // Rec. 709, the weighting `ServerAccent.luminance` uses, so a
            // failure here reads in the same units as the design tokens.
            return 0.2126 * (Double(pixel[0]) / 255) + 0.7152 * (Double(pixel[1]) / 255)
                + 0.0722 * (Double(pixel[2]) / 255)
        }
    }
#endif

/// Shared plumbing for the screen tours.
extension XCTestCase {
    /// Attaches every screenshot to the result bundle. A local PNG copy is
    /// written only when `ALOHA_UI_SHOTS_DIR` is configured explicitly.
    /// `@MainActor` because `XCUIScreen` and `XCTAttachment` are: every caller
    /// is a main-actor test class, so saying so costs nothing and clears three
    /// isolation warnings that `ui` now treats as errors.
    @MainActor
    func shoot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)

        guard let outputPath = ProcessInfo.processInfo.environment["ALOHA_UI_SHOTS_DIR"] else {
            return
        }
        let directory = URL(fileURLWithPath: outputPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? screenshot.pngRepresentation.write(to: directory.appending(path: "\(name).png"))
    }
}

extension XCUIApplication {
    /// The app with its system log kept off the console.
    ///
    /// Xcode copies the log there for a test run. On a small runner nothing
    /// reads it fast enough, and the app stood still for minutes writing it
    /// until a query timed out.
    static func tour() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        return app
    }

    /// Any element whose label, title or value contains the text. Rows combine
    /// their children for VoiceOver, so exact static-text matches miss.
    /// The screen's title in the navigation bar. A feed's title is the
    /// timeline source menu, so it is a button ("My Feed, Actions Menu")
    /// rather than text; this finds it either way.
    func navigationTitle(_ title: String) -> XCUIElement {
        let predicate = NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", title, title + ",")
        // In a split view the first bar belongs to the sidebar. Match the
        // title only in navigation bars, including the content column's.
        let inNavigationBar = navigationBars.descendants(matching: .any)
            .matching(predicate)
            .firstMatch
        if inNavigationBar.exists { return inNavigationBar }
        #if os(macOS)
            // The Mac draws a navigation title in the window's toolbar rather
            // than in a navigation bar. Search only that chrome, so a sidebar
            // row or tab with the same words is not mistaken for the title.
            let inToolbar = toolbars.firstMatch.descendants(matching: .any)
                .matching(predicate)
                .firstMatch
            if inToolbar.exists { return inToolbar }
        #endif
        return inNavigationBar
    }

    func labelled(_ text: String) -> XCUIElement {
        descendants(matching: .any).matching(
            NSPredicate(
                format: "label CONTAINS %@ OR title CONTAINS %@ OR value CONTAINS %@",
                text, text, text)
        ).firstMatch
    }

    func identified(_ identifier: String) -> XCUIElement {
        descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@", identifier)
        ).firstMatch
    }

    /// A sidebar row on iPad (collection view) or Mac (outline).
    func sidebarRow(_ title: String) -> XCUIElement {
        let label = NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", title, title + ",")
        #if os(macOS)
            return outlines.cells.containing(label).firstMatch
        #else
            // Settings also has cells named Photos/My Feed. Only query the
            // narrow system sidebar, never a matching switch in the detail.
            func sidebarContainer() -> XCUIElement? {
                collectionViews.allElementsBoundByIndex.first {
                    $0.frame.width < 400 && $0.isHittable
                }
            }
            if UIDevice.current.userInterfaceIdiom == .pad && sidebarContainer() == nil {
                // Only a "Show Sidebar" button opens it. A toggle that is
                // currently labelled "Hide Sidebar" would close a sidebar
                // that is already there.
                let toggle = buttons.matching(
                    NSPredicate(format: "label CONTAINS[c] %@", "show sidebar")
                )
                .firstMatch
                if toggle.exists && toggle.isHittable { toggle.tap() }
            }
            return (sidebarContainer() ?? collectionViews.firstMatch).cells.containing(label)
                .firstMatch
        #endif
    }

    #if os(iOS)
        /// Opens the iPad sidebar's "More" section, where the account and
        /// library places are folded, if it is closed.
        func expandSidebarMore() {
            guard !sidebarRow("Your lists").exists else { return }
            let header = sidebarRow("More")
            if header.waitForExistence(timeout: 3) {
                header.tap()
            } else {
                collectionViews.buttons["More"].firstMatch.tap()
            }
        }

        /// Springboard owns the permission and "Open in" dialogs.
        func dismissSystemAlertsIfPresent() {
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for label in ["Don’t Allow", "Don't Allow", "Cancel", "Allow"] {
                // The system's photos alert nests the same button twice, so the
                // query has to name one of them rather than all of them.
                let button = springboard.buttons[label].firstMatch
                if button.waitForExistence(timeout: 2) {
                    button.tap()
                    break
                }
            }
        }
    #endif
}

extension XCUIElement {
    func tapOrClick() {
        #if os(macOS)
            click()
        #else
            tap()
        #endif
    }
}

extension XCUIApplication {
    /// A photo tile's way into the media viewer: a tap on the Mac's masonry,
    /// where a click on the wall of pictures means "show me this one"; the
    /// tile's context menu where a tap opens the post instead.
    @discardableResult
    func openMediaViewer(from tile: XCUIElement) -> Bool {
        #if os(macOS)
            tile.tapOrClick()
            return buttons["Close"].waitForExistence(timeout: 20)
        #else
            // A synthesized long press can read as a tap and open the post
            // instead of the menu; come back to the grid and try once more.
            for _ in 0..<2 {
                tile.press(forDuration: 1.3)
                let item = buttons["Open media"].firstMatch
                if item.waitForExistence(timeout: 6) {
                    item.tap()
                    return buttons["Close"].waitForExistence(timeout: 20)
                }
                if navigationBars["Post"].waitForExistence(timeout: 2) {
                    let close = buttons["Close"].firstMatch
                    if close.exists {
                        close.tap()
                    } else {
                        navigationBars.buttons.matching(
                            NSPredicate(format: "identifier == 'BackButton'")
                        ).firstMatch.tap()
                    }
                    _ = tile.waitForExistence(timeout: 10)
                }
            }
            return false
        #endif
    }
}

extension XCUICoordinate {
    func tapOrClick() {
        #if os(macOS)
            click()
        #else
            tap()
        #endif
    }
}

#if os(iOS)
    extension XCUIApplication {
        /// Everywhere that is not a timeline hangs off the account menu on the
        /// phone, exactly as it hangs off the account drawer on a Mac.
        @discardableResult
        func openFromAccountMenu(_ title: String) -> Bool {
            // SwiftUI exposes Menu as a button or a pop-up button depending
            // on the OS. Wait for the visible toolbar item after restoration.
            let menu = descendants(matching: .any).matching(
                NSPredicate(format: "label ENDSWITH ', account menu'")
            ).firstMatch
            guard menu.waitForExistence(timeout: 8),
                menu.wait(for: \.isHittable, toEqual: true, timeout: 5)
            else { return false }
            menu.tap()
            let item = buttons[title].firstMatch
            guard item.waitForExistence(timeout: 5) else { return false }
            item.tap()
            return true
        }

        func openSettingsFromBrowseMenu() -> Bool { openFromAccountMenu("Settings") }

        /// Direct messages are a toolbar button on feeds. In compact layouts
        /// where it overflows, the account menu provides the same destination.
        @discardableResult
        func openDirectMessages() -> Bool {
            let button = buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Direct messages'")
            ).firstMatch
            if button.waitForExistence(timeout: 2) {
                button.tap()
                return true
            }
            return openFromAccountMenu("Direct messages")
        }

        /// Activities is a toolbar button on the feeds, beside Direct
        /// messages; its label carries the unread count ("Activities, 2
        /// unread"). On the iPad sidebar shell it is a sidebar row instead.
        @discardableResult
        func openActivities() -> Bool {
            let button = buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Activities'")
            ).firstMatch
            if button.waitForExistence(timeout: 8) {
                button.tap()
                return true
            }
            let row = sidebarRow("Activities")
            guard row.waitForExistence(timeout: 10), row.isHittable else { return false }
            row.tapOrClick()
            return true
        }

        /// Selects a mode through the phone's tab bar or the iPad's native
        /// sidebar, so the same tour exercises both shells.
        @discardableResult
        func selectMode(_ name: String) -> Bool {
            let tab = tabBars.buttons[name].firstMatch
            if tab.waitForExistence(timeout: 1), tab.isHittable {
                tab.tapOrClick()
                if waitForSelection(tab) { return true }
            }
            let row = sidebarRow(name)
            if !row.isHittable {
                let showSidebar = buttons["Show Sidebar"].firstMatch
                if showSidebar.waitForExistence(timeout: 5) { showSidebar.tapOrClick() }
            }
            guard row.waitForExistence(timeout: 10), row.isHittable else { return false }
            row.tapOrClick()
            return waitForSelection(row)
        }

        private func waitForSelection(_ element: XCUIElement) -> Bool {
            let expectation = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "selected == true"), object: element)
            return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
        }

        /// Opens Search from the phone's tab bar or submits a query through
        /// the native iPad sidebar search field.
        @discardableResult
        func openSearch() -> Bool {
            let tab = tabBars.buttons["Search"].firstMatch
            if tab.exists {
                tab.tapOrClick()
                return true
            }
            let field = searchFields.firstMatch
            if !field.isHittable {
                let showSidebar = buttons["Show Sidebar"].firstMatch
                if showSidebar.waitForExistence(timeout: 5) { showSidebar.tapOrClick() }
            }
            guard field.waitForExistence(timeout: 10) else { return false }
            field.tapOrClick()
            field.typeText("alice\n")
            return true
        }

        /// Discover shares the search tab, chosen at the top of it.
        @discardableResult
        func openDiscover() -> Bool {
            if !tabBars.buttons["Search"].exists { return selectMode("Discover") }
            guard openSearch() else { return false }
            let scope = segmentedControls.buttons["Discover"].firstMatch
            guard scope.waitForExistence(timeout: 5) else { return false }
            scope.tap()
            return true
        }

        /// Scrolls a long list until an element is hittable. Settings is taller
        /// than any simulator, so every row below the fold needs this before it
        /// can be tapped.
        ///
        /// The scroller is found rather than assumed: a `Form` on iOS is a
        /// collection view, a `List` may be a table, and only some screens are
        /// a plain scroll view. Looking only for `scrollViews` found nothing on
        /// Settings, and every row below the fold went untapped.
        func scrollTo(
            _ element: XCUIElement, in scroller: XCUIElement? = nil, swipes: Int = 15
        ) -> Bool {
            let view = scroller ?? firstScroller
            for _ in 0..<swipes {
                if element.exists, element.isHittable { return true }
                view.swipeUp()
            }
            return element.exists && element.isHittable
        }

        /// Whichever container this screen actually scrolls, or the window.
        var firstScroller: XCUIElement {
            let candidates = [
                collectionViews.firstMatch,
                tables.firstMatch,
                scrollViews.firstMatch,
            ]
            for candidate in candidates where candidate.exists {
                return candidate
            }
            return self
        }

        /// Opens Settings, then the group a row is on, and taps the row by
        /// title.
        ///
        /// Settings opens with the accounts and a short list of groups, the
        /// Mac's panes; every other row is a page further in. `group` is the
        /// group row's title ("Your account", "Content", "About", …).
        ///
        /// A **button**, not any element with the label: the Moderation section
        /// header reads "Moderation" too, and tapping a header does nothing —
        /// which looked exactly like a broken row.
        @discardableResult
        func openSettingsRow(_ title: String, in group: String) -> Bool {
            guard openSettingsFromBrowseMenu() else { return false }
            guard navigationBars["Settings"].waitForExistence(timeout: 20) else { return false }
            guard tapRow(group), navigationBars[group].waitForExistence(timeout: 20) else {
                return false
            }
            return tapRow(title)
        }

        /// Taps the tappable thing carrying this label, scrolling to it first.
        @discardableResult
        func tapRow(_ title: String) -> Bool {
            let predicate = NSPredicate(
                format: "label CONTAINS %@ OR title CONTAINS %@", title, title)
            for query in [buttons, popUpButtons, cells, otherElements, staticTexts] {
                let row = query.matching(predicate).firstMatch
                guard scrollTo(row) else { continue }
                row.tapOrClick()
                return true
            }
            return false
        }
    }
#endif
