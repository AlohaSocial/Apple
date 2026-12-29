// SPDX-License-Identifier: MIT
import XCTest

#if os(iOS)
    import UIKit
    @MainActor
    final class NativeSidebarTests: XCTestCase {
        override func tearDown() async throws {
            XCUIDevice.shared.orientation = .portrait
            XCUIDevice.shared.appearance = .light
        }

        func testListAndHashtagShortcuts() throws {
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
            continueAfterFailure = false
            XCUIDevice.shared.orientation = .landscapeLeft
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockResetContextColumn"]
            app.launch()
            XCTAssertTrue(app.labelled("Test post number").waitForExistence(timeout: 20))
            let list = app.sidebarRow("Colleagues")
            XCTAssertTrue(list.waitForExistence(timeout: 10))
            list.tap()
            XCTAssertTrue(app.navigationBars["Colleagues"].waitForExistence(timeout: 10))
            // The hashtag is below the fold on the 11-inch iPad. Scroll
            // the sidebar itself and query the newly materialised cells.
            let sidebar = app.collectionViews["Sidebar"].firstMatch
            for _ in 0..<2 {
                let tag = app.sidebarRow("nextcloud")
                if tag.exists && tag.isHittable { break }
                sidebar.swipeUp()
            }
            let tag = app.sidebarRow("nextcloud")
            XCTAssertTrue(tag.waitForExistence(timeout: 10))
            tag.tap()
            XCTAssertTrue(app.navigationBars["#nextcloud"].waitForExistence(timeout: 10))
            shoot("98-ipad-hashtag")
        }

        func testProfileFromSidebar() throws {
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
            continueAfterFailure = false
            XCUIDevice.shared.orientation = .landscapeLeft
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockResetContextColumn"]
            app.launch()
            XCTAssertTrue(app.labelled("Test post number").waitForExistence(timeout: 20))
            _ = app.sidebarRow("My Feed")
            XCTAssertTrue(app.openFromAccountMenu("My profile"))
            XCTAssertTrue(app.labelled("Edit profile").waitForExistence(timeout: 15))
            let edit = app.labelled("Edit profile")
            let column = app.navigationBars["Alice"].firstMatch
            XCTAssertTrue(column.waitForExistence(timeout: 10))
            XCTAssertLessThan(column.frame.maxX - edit.frame.maxX, 48)
            shoot("98-ipad-profile")
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(edit.waitForExistence(timeout: 10))
            XCTAssertLessThan(column.frame.maxX - edit.frame.maxX, 48)
            shoot("98-ipad-profile-portrait")
        }

        func testNativeSidebarAndAccountMenu() throws {
            try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "iPad only")
            continueAfterFailure = false
            let app = XCUIApplication.tour()
            app.launchArguments = ["-AlohaMockServer", "-AlohaMockResetPhotoLayout"]
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            let deadline = Date().addingTimeInterval(10)
            while app.windows.firstMatch.frame.width < 1_000 && Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            XCTAssertGreaterThan(app.windows.firstMatch.frame.width, 1_000)
            XCTAssertTrue(app.labelled("Test post number 1").waitForExistence(timeout: 20))
            shoot("98-native-ipad-initial")
            let sidebar = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'sidebar'"))
                .firstMatch
            XCTAssertTrue(sidebar.waitForExistence(timeout: 20), "No system sidebar toggle")
            let homeRow = app.collectionViews.cells.containing(
                NSPredicate(format: "label == \"My Feed\"")
            ).firstMatch
            if !homeRow.exists || !homeRow.isHittable { sidebar.tap() }
            XCTAssertTrue(homeRow.waitForExistence(timeout: 20))
            shoot("98-native-ipad-expanded")
            app.buttons["Hide Sidebar"].firstMatch.tapOrClick()
            shoot("98-native-ipad-toggled")
            XCTAssertTrue(app.labelled("Test post number 1").waitForExistence(timeout: 10))
            app.buttons["Show Sidebar"].firstMatch.tapOrClick()
            app.sidebarRow("Photos").tapOrClick()
            XCTAssertTrue(app.scrollViews["photos.feed"].waitForExistence(timeout: 20))
            shoot("98-native-ipad-top-photos")
            let discover = app.sidebarRow("Discover")
            XCTAssertTrue(discover.waitForExistence(timeout: 20))
            discover.tap()
            XCTAssertTrue(app.labelled("People to follow").waitForExistence(timeout: 20))
            XCTAssertTrue(app.segmentedControls.firstMatch.exists)
            shoot("98-native-ipad-discover")
            _ = app.sidebarRow("Discover")
            let menu = app.buttons.matching(
                NSPredicate(format: "label CONTAINS 'account menu'")
            ).firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 10), "No account menu in the sidebar")
            XCTAssertLessThan(menu.frame.minY, app.frame.height * 0.5)
            menu.tap()
            shoot("98-native-ipad-account-picker")
            let bob = app.buttons.matching(
                NSPredicate(
                    format: "label == %@ OR label CONTAINS %@", "Bob", "@bob@cloud.example.test")
            ).firstMatch
            XCTAssertTrue(bob.waitForExistence(timeout: 20))
            bob.tap()
            XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(
                app.buttons.matching(NSPredicate(format: "label CONTAINS 'Bob, account menu'"))
                    .firstMatch.waitForExistence(timeout: 20))
        }
    }
#endif
