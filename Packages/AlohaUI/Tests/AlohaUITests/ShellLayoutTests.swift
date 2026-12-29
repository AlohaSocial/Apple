// SPDX-License-Identifier: MIT

import AlohaModels
import SwiftUI
import Testing

@testable import AlohaUI

/// An iPhone Duo is a phone: folded it gets the tab bar, unfolded the iPad's
/// sidebar shell, and the place a person was in survives the change.
@Suite("Shell layout")
struct ShellLayoutTests {
    #if os(iOS)
        @Test("The sidebar shell is for iPad and an unfolded phone, not a phone turned sideways")
        func whichShell() {
            #expect(ShellLayout.usesSidebar(idiom: .pad, horizontal: .compact, vertical: .regular))
            // iPhone Duo, unfolded: regular both ways.
            #expect(
                ShellLayout.usesSidebar(idiom: .phone, horizontal: .regular, vertical: .regular))
            // Folded, or any iPhone upright.
            #expect(
                !ShellLayout.usesSidebar(idiom: .phone, horizontal: .compact, vertical: .regular))
            // A Pro Max on its side: wide, but short.
            #expect(
                !ShellLayout.usesSidebar(idiom: .phone, horizontal: .regular, vertical: .compact))
        }
    #endif

    @Test("Unfolding keeps the tab and every tab's stack")
    func unfolding() {
        let state = ShellLayout.sidebarState(
            tab: .search,
            tabPaths: [
                .mode(.home): [.thread(statusID: "1")],
                .search: [.hashtag("swift")],
            ])
        #expect(state.item == .route(.search(query: nil)))
        #expect(state.paths[.mode(.home)] == [.thread(statusID: "1")])
        #expect(state.paths[.route(.search(query: nil))] == [.hashtag("swift")])
    }

    @Test("Folding keeps a feed or Search where it was")
    func foldingOntoATab() {
        let state = ShellLayout.tabState(
            item: .mode(.photos),
            sidebarPaths: [
                .mode(.photos): [.profile(accountID: "7")],
                .route(.search(query: nil)): [.hashtag("swift")],
            ],
            feed: .home)
        #expect(state.tab == .mode(.photos))
        #expect(state.paths[.mode(.photos)] == [.profile(accountID: "7")])
        #expect(state.paths[.search] == [.hashtag("swift")])
    }

    @Test("Folding on a place with no tab pushes it onto the feed, above what was there")
    func foldingOntoAPush() {
        let state = ShellLayout.tabState(
            item: .route(.conversations),
            sidebarPaths: [
                .mode(.home): [.thread(statusID: "1")],
                .route(.conversations): [.hashtag("swift")],
                .route(.explore): [.hashtag("photos")],
            ],
            feed: .home)
        #expect(state.tab == .mode(.home))
        #expect(
            state.paths[.mode(.home)] == [
                .thread(statusID: "1"), .conversations, .hashtag("swift"),
            ])
        // Only the place on show comes along; a row that was not selected
        // has no tab to keep its stack in.
        #expect(state.paths.count == 1)
    }

    @Test("Unfolding takes the sidebar suffix off the feed and keeps its prefix")
    func carryingASidebarPlace() {
        let carried = ShellLayout.carriedSidebarPlace(
            in: [.thread(statusID: "1"), .conversations, .hashtag("swift")])
        #expect(carried?.root == .conversations)
        #expect(carried?.path == [.hashtag("swift")])
        #expect(carried?.feedPrefix == [.thread(statusID: "1")])
        // A feed with no carried place is left alone.
        #expect(ShellLayout.carriedSidebarPlace(in: [.thread(statusID: "1")]) == nil)
    }

    // MARK: - The iPad's detail column

    @Test("Posts and profiles open in the detail column; places of their own do not")
    func whatOpensInTheDetailColumn() {
        #expect(ShellLayout.opensInDetailColumn(.thread(statusID: "1")))
        #expect(ShellLayout.opensInDetailColumn(.profile(accountID: "7")))
        #expect(ShellLayout.opensInDetailColumn(.handle("@a@example.com")))
        #expect(!ShellLayout.opensInDetailColumn(.hashtag("swift")))
        #expect(!ShellLayout.opensInDetailColumn(.settings))
    }

    @Test("With the column, a post replaces what it showed and the list stays put")
    func pushWithDetailColumn() {
        let next = ShellLayout.push(
            .thread(statusID: "2"), primary: [.hashtag("swift")],
            detail: [.thread(statusID: "1"), .profile(accountID: "7")],
            showsDetailColumn: true)
        #expect(next.primary == [.hashtag("swift")])
        #expect(next.detail == [.thread(statusID: "2")])

        let place = ShellLayout.push(
            .hashtag("photos"), primary: [], detail: [.thread(statusID: "1")],
            showsDetailColumn: true)
        #expect(place.primary == [.hashtag("photos")])
        #expect(place.detail == [.thread(statusID: "1")])
    }

    @Test("Without the column, everything is pushed above what the column had open")
    func pushWithoutDetailColumn() {
        let next = ShellLayout.push(
            .profile(accountID: "9"), primary: [.hashtag("swift")],
            detail: [.thread(statusID: "1")], showsDetailColumn: false)
        #expect(
            next.primary == [
                .hashtag("swift"), .thread(statusID: "1"), .profile(accountID: "9"),
            ])
        #expect(next.detail.isEmpty)
    }

    @Test("The detail column stays readable and never takes most of the window")
    func detailColumnWidth() {
        #expect(ShellLayout.detailColumnWidth(forWindowWidth: 1100) == 440)
        #expect(ShellLayout.detailColumnWidth(forWindowWidth: 800) == 420)
        #expect(ShellLayout.detailColumnWidth(forWindowWidth: 2000) == 600)
    }

    @Test("The 13-inch iPad upright gets the detail column, with a list wider than a phone")
    func detailColumnOnLargeIPadPortrait() {
        // iPad Pro 13-inch, portrait and landscape, in points.
        #expect(ShellLayout.showsDetailColumn(forWindowWidth: 1032))
        #expect(ShellLayout.listWidth(forWindowWidth: 1032) >= ShellLayout.minimumListWidth)
        #expect(ShellLayout.showsDetailColumn(forWindowWidth: 1376))
        // At the threshold itself the list still has its room.
        let threshold = ShellLayout.detailColumnMinimumWidth
        #expect(ShellLayout.listWidth(forWindowWidth: threshold) >= ShellLayout.minimumListWidth)
    }

    @Test("The detail column gives the sidebar's room back to the list")
    func detailColumnWithSidebar() {
        // A 13-inch iPad in landscape: sidebar, a list of 420 or more, and
        // the detail at its minimum all fit.
        #expect(
            ShellLayout.showsDetailColumn(forWindowWidth: 1210, sidebarWidth: 281))
        // Upright the same iPad has no room for all three with the sidebar
        // showing, but has it when the sidebar is put away.
        #expect(
            !ShellLayout.showsDetailColumn(forWindowWidth: 1032, sidebarWidth: 281))
        #expect(
            ShellLayout.showsDetailColumn(forWindowWidth: 1032, sidebarWidth: 0))
        // A window too narrow for a detail column stays too narrow, sidebar
        // or no sidebar.
        #expect(
            !ShellLayout.showsDetailColumn(forWindowWidth: 951, sidebarWidth: 0))
        #expect(
            !ShellLayout.showsDetailColumn(forWindowWidth: 951, sidebarWidth: 281))
    }

    @Test("Narrower windows push: 11-inch upright, an unfolded iPhone Duo, half a 13-inch")
    func noDetailColumnWhenNarrow() {
        #expect(!ShellLayout.showsDetailColumn(forWindowWidth: 834))
        // iPhone Duo's inner screen: 2007 × 2853 pixels at 3x, so 669 points
        // upright and 951 on its side.
        #expect(!ShellLayout.showsDetailColumn(forWindowWidth: 669))
        #expect(!ShellLayout.showsDetailColumn(forWindowWidth: 951))
        #expect(!ShellLayout.showsDetailColumn(forWindowWidth: 688))
    }

    @Test("The optional iPad rail preserves minimum widths for the feed and rail")
    func contextRailFitsTheAvailableWindow() {
        #expect(!ShellLayout.showsContextColumn(forWindowWidth: 960, sidebarWidth: 281))
        #expect(ShellLayout.showsContextColumn(forWindowWidth: 961, sidebarWidth: 281))
        #expect(!ShellLayout.showsContextColumn(forWindowWidth: 999, sidebarWidth: 320))
        #expect(ShellLayout.showsContextColumn(forWindowWidth: 1_000, sidebarWidth: 320))
        #expect(!ShellLayout.showsContextColumn(forWindowWidth: 679, sidebarWidth: 0))
        #expect(ShellLayout.showsContextColumn(forWindowWidth: 680, sidebarWidth: 0))
    }

    @Test("A resized sidebar leaves the detail column readable")
    func expandedSidebarKeepsDetailColumnReadable() {
        #expect(!ShellLayout.showsDetailColumn(forWindowWidth: 1_159, sidebarWidth: 320))
        #expect(ShellLayout.showsDetailColumn(forWindowWidth: 1_160, sidebarWidth: 320))
    }

    @Test("The reading column is a readable measure, centred, on any wide list")
    func readingMeasure() {
        #expect(ReadingMeasure.width == 680)
        // 13-inch landscape: (1376 - 680) / 2 either side.
        #expect(ReadingMeasure.inset(forListWidth: 1376) == CGFloat(348))
        // Narrower than the column: the minimum gutter, not a negative one.
        #expect(ReadingMeasure.inset(forListWidth: 600) == 24)
    }

    @Test("Highlights distinguishes accounts, hashtags and lists sharing one server ID")
    func distinctHighlights() {
        let person = Suggestion(account: Account(id: "2", username: "bob", acct: "bob"))
        let tag = Tag(name: "2")
        let list = AccountList(id: "2", title: "Photographers")
        let routes: Set<Route> = [person.highlightRoute, tag.highlightRoute, list.highlightRoute]
        #expect(routes.count == 3)
    }

    @Test("The Mac reserves a divider and two readable columns after sidebar resizing")
    func macColumns() {
        #expect(!ShellLayout.macDetailFits(contentWidth: 840, deck: false))
        #expect(ShellLayout.macDetailFits(contentWidth: 841, deck: false))
        #expect(!ShellLayout.macDetailFits(contentWidth: 1500, deck: true))
        #expect(ShellLayout.macHighlightsWidth(contentWidth: 680) == nil)
        #expect(ShellLayout.macHighlightsWidth(contentWidth: 681) == 260)
        #expect(ShellLayout.macHighlightsWidth(contentWidth: 1600) == 340)
    }

    @Test("The preview scales with the reading window and preserves phone sizing")
    func previewSize() {
        #expect(MediaGrid.previewHeight(viewport: 800, usesSidebar: true) == 480)
        #expect(MediaGrid.previewHeight(viewport: 400, usesSidebar: true) == 300)
        #expect(MediaGrid.previewHeight(viewport: 1300, usesSidebar: true) == 700)
        #expect(MediaGrid.previewHeight(viewport: 800, usesSidebar: false) == 700)
    }
}
