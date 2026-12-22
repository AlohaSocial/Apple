// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaStore

private typealias Slot = TimelineMerge.Slot

private func slots(_ ids: [String]) -> [Slot] {
    ids.enumerated().map { Slot(statusID: $1, position: Int64(1000 - $0 * 10)) }
}

@Suite("Timeline merge")
struct TimelineMergeTests {

    @Test("A cold load takes the page as the whole timeline")
    func coldLoad() {
        let plan = TimelineMerge.plan(
            existing: [], page: ["5", "4", "3"], direction: .cold, pageWasFull: false)

        #expect(plan.slots.map(\.statusID) == ["5", "4", "3"])
        #expect(plan.insertedStatusIDs == ["5", "4", "3"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    /// A server listing a post twice in one page placed it twice, and the
    /// list then had two rows with one identity.
    @Test(
        "A post the page lists twice is placed once, in every direction",
        arguments: [
            TimelineMerge.Direction.cold, .newer, .older, .fillingGap(id: "gap:3"),
            .fillingGapFromBelow(id: "gap:3"),
        ])
    func duplicatesInPageArePlacedOnce(direction: TimelineMerge.Direction) {
        let existing = [
            Slot(statusID: "3", position: 3000),
            Slot.gap(below: "3", position: 2000),
            Slot(statusID: "1", position: 1000),
        ]
        let page = ["9", "8", "9", "2", "8", "2", "3"]
        let plan = TimelineMerge.plan(
            existing: existing, page: page, direction: direction, pageWasFull: false)

        let ids = plan.slots.map(\.statusID)
        #expect(Set(ids).count == ids.count)
        #expect(Set(plan.insertedStatusIDs).count == plan.insertedStatusIDs.count)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("Repeats are left out, the first listing kept in place")
    func uniquedKeepsOrder() {
        #expect(TimelineMerge.uniqued(["3", "1", "3", "2", "1"]) == ["3", "1", "2"])
    }

    @Test("A short refresh joins directly, with no gap")
    func shortRefreshJoins() {
        let existing = slots(["3", "2", "1"])
        let plan = TimelineMerge.plan(
            existing: existing, page: ["5", "4"], direction: .newer, pageWasFull: false)

        #expect(plan.slots.map(\.statusID) == ["5", "4", "3", "2", "1"])
        #expect(plan.openedGapIDs.isEmpty)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    /// The bug this rule exists to prevent: joining two ranges that may not
    /// touch produces a timeline with invisible holes.
    @Test("A FULL refresh inserts a gap rather than joining two ranges")
    func fullRefreshInsertsGap() {
        let existing = slots(["3", "2", "1"])
        let plan = TimelineMerge.plan(
            existing: existing, page: ["9", "8", "7"], direction: .newer, pageWasFull: true)

        let ids = plan.slots.map(\.statusID)
        #expect(ids.prefix(3) == ["9", "8", "7"])
        #expect(plan.slots[3].isGapMarker)
        #expect(ids.suffix(3) == ["3", "2", "1"])
        #expect(plan.openedGapIDs.count == 1)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    /// A refresh fetches the head, so a busy hour fills the page while the
    /// page still reaches back into the cache. Touching ranges need no gap.
    @Test("A full refresh that reaches the cache joins it, with no gap")
    func fullOverlappingRefreshJoins() {
        let existing = slots(["3", "2", "1"])
        let plan = TimelineMerge.plan(
            existing: existing, page: ["5", "4", "3", "2"], direction: .newer,
            pageWasFull: true)

        #expect(plan.slots.map(\.statusID) == ["5", "4", "3", "2", "1"])
        #expect(plan.openedGapIDs.isEmpty)
        #expect(plan.insertedStatusIDs == ["5", "4"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
        // The cached rows keep their places; only the new ones are written.
        #expect(Array(plan.slots.suffix(3)) == existing)
    }

    @Test("A row the cache lacks below the overlap goes under its neighbour")
    func lateRowBelowOverlap() {
        let existing = slots(["5", "3", "1"])
        let plan = TimelineMerge.plan(
            existing: existing, page: ["6", "5", "4", "3"], direction: .newer,
            pageWasFull: true)

        #expect(plan.slots.map(\.statusID) == ["6", "5", "4", "3", "1"])
        #expect(plan.openedGapIDs.isEmpty)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("Late rows renumber rather than collide where neighbours touch")
    func lateRowsBetweenAdjacentPositions() {
        let existing = [
            Slot(statusID: "5", position: 10), Slot(statusID: "3", position: 9),
        ]
        let plan = TimelineMerge.plan(
            existing: existing, page: ["5", "4", "3"], direction: .newer, pageWasFull: false)

        #expect(plan.slots.map(\.statusID) == ["5", "4", "3"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("A refresh whose page spans a gap closes it")
    func refreshClosesSpannedGap() {
        var existing = slots(["9", "8"])
        existing.append(Slot.gap(below: "8", position: 970))
        existing.append(contentsOf: [
            Slot(statusID: "3", position: 960), Slot(statusID: "2", position: 950),
        ])

        let plan = TimelineMerge.plan(
            existing: existing, page: ["10", "9", "8", "7", "3"], direction: .newer,
            pageWasFull: true)

        #expect(plan.slots.map(\.statusID) == ["10", "9", "8", "7", "3", "2"])
        #expect(plan.closedGapIDs == ["gap:8"])
        #expect(plan.openedGapIDs.isEmpty)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("A gap below everything the page lists stays open")
    func refreshKeepsGapBelowPage() {
        var existing = slots(["9", "8"])
        existing.append(Slot.gap(below: "8", position: 970))
        existing.append(Slot(statusID: "3", position: 960))

        let plan = TimelineMerge.plan(
            existing: existing, page: ["11", "10", "9"], direction: .newer, pageWasFull: true)

        #expect(plan.slots.map(\.statusID) == ["11", "10", "9", "8", "gap:8", "3"])
        #expect(plan.closedGapIDs.isEmpty)
        #expect(plan.openedGapIDs.isEmpty)
    }

    @Test("A refresh into an empty timeline never opens a gap")
    func fullRefreshOnEmptyTimeline() {
        let plan = TimelineMerge.plan(
            existing: [], page: ["3", "2", "1"], direction: .newer, pageWasFull: true)
        #expect(plan.openedGapIDs.isEmpty)
        #expect(plan.slots.allSatisfy { !$0.isGapMarker })
    }

    @Test("Paging older appends below and never duplicates")
    func pagingOlder() {
        let existing = slots(["5", "4"])
        let plan = TimelineMerge.plan(
            existing: existing, page: ["4", "3", "2"], direction: .older, pageWasFull: false)

        #expect(plan.slots.map(\.statusID) == ["5", "4", "3", "2"])
        // "4" was already cached, so it is not inserted a second time.
        #expect(plan.insertedStatusIDs == ["3", "2"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("A short page closes the gap it was fetched for")
    func gapClosesOnShortPage() {
        var existing = slots(["9", "8"])
        existing.append(Slot.gap(below: "8", position: 970))
        existing.append(contentsOf: [
            Slot(statusID: "3", position: 960), Slot(statusID: "2", position: 950),
        ])

        let plan = TimelineMerge.plan(
            existing: existing, page: ["7", "6", "5", "4"],
            direction: .fillingGap(id: "gap:8"), pageWasFull: false)

        #expect(plan.slots.map(\.statusID) == ["9", "8", "7", "6", "5", "4", "3", "2"])
        #expect(plan.closedGapIDs == ["gap:8"])
        #expect(plan.openedGapIDs.isEmpty)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("A full page moves the gap down instead of closing it")
    func gapMovesOnFullPage() {
        var existing = slots(["9", "8"])
        existing.append(Slot.gap(below: "8", position: 970))
        existing.append(Slot(statusID: "2", position: 960))

        let plan = TimelineMerge.plan(
            existing: existing, page: ["7", "6", "5"],
            direction: .fillingGap(id: "gap:8"), pageWasFull: true)

        let ids = plan.slots.map(\.statusID)
        #expect(ids.first == "9")
        #expect(ids.last == "2")
        #expect(plan.closedGapIDs == ["gap:8"])
        #expect(plan.openedGapIDs.count == 1)
        #expect(plan.slots.filter(\.isGapMarker).count == 1)
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("An empty gap-fill page proves the ranges touch and closes the gap")
    func emptyGapFillCloses() {
        var existing = slots(["9", "8"])
        existing.append(Slot.gap(below: "8", position: 970))
        existing.append(Slot(statusID: "7", position: 960))

        let plan = TimelineMerge.plan(
            existing: existing, page: [], direction: .fillingGap(id: "gap:8"), pageWasFull: false)

        #expect(plan.slots.map(\.statusID) == ["9", "8", "7"])
        #expect(plan.closedGapIDs == ["gap:8"])
    }

    // MARK: - Filling from below

    /// After an absence the reader is under the gap, at the post they last
    /// saw. A page from `min_id` of that post is what they scroll up into,
    /// so it goes directly on top of it and the gap stays above.
    @Test("A full page from below joins the row under the gap and keeps the gap above it")
    func fillFromBelowKeepsGapAbove() {
        var existing = slots(["99", "98"])
        existing.append(Slot.gap(below: "98", position: 970))
        existing.append(contentsOf: [
            Slot(statusID: "10", position: 960), Slot(statusID: "9", position: 950),
        ])

        let plan = TimelineMerge.plan(
            existing: existing, page: ["13", "12", "11"],
            direction: .fillingGapFromBelow(id: "gap:98"), pageWasFull: true)

        #expect(plan.slots.map(\.statusID) == ["99", "98", "gap:98", "13", "12", "11", "10", "9"])
        #expect(plan.closedGapIDs.isEmpty)
        #expect(plan.insertedStatusIDs == ["13", "12", "11"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("A page from below that reaches the range above closes the gap")
    func fillFromBelowCloses() {
        var existing = slots(["14", "13"])
        existing.append(Slot.gap(below: "13", position: 970))
        existing.append(Slot(statusID: "10", position: 960))

        let plan = TimelineMerge.plan(
            existing: existing, page: ["13", "12", "11"],
            direction: .fillingGapFromBelow(id: "gap:13"), pageWasFull: true)

        #expect(plan.slots.map(\.statusID) == ["14", "13", "12", "11", "10"])
        #expect(plan.closedGapIDs == ["gap:13"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
    }

    @Test("A short page from below closes the gap; an empty one too")
    func fillFromBelowShortPageCloses() {
        var existing = slots(["99"])
        existing.append(Slot.gap(below: "99", position: 980))
        existing.append(Slot(statusID: "10", position: 970))

        let short = TimelineMerge.plan(
            existing: existing, page: ["11"],
            direction: .fillingGapFromBelow(id: "gap:99"), pageWasFull: false)
        #expect(short.slots.map(\.statusID) == ["99", "11", "10"])
        #expect(short.closedGapIDs == ["gap:99"])

        let empty = TimelineMerge.plan(
            existing: existing, page: [],
            direction: .fillingGapFromBelow(id: "gap:99"), pageWasFull: false)
        #expect(empty.slots.map(\.statusID) == ["99", "10"])
    }

    /// Several pages from below in a row, each into the room the last left,
    /// with the neighbours as tight as a refresh leaves them.
    @Test("Repeated fills from below stay ordered, renumbering only when out of room")
    func repeatedFillsFromBelowStayOrdered() {
        var existing = [
            Slot(statusID: "200", position: 10),
            Slot.gap(below: "200", position: 9),
            Slot(statusID: "100", position: 8),
        ]
        var next = 101
        for _ in 0..<4 {
            let page = (next..<(next + 5)).reversed().map(String.init)
            next += 5
            existing =
                TimelineMerge.plan(
                    existing: existing, page: page,
                    direction: .fillingGapFromBelow(id: "gap:200"), pageWasFull: true
                ).slots
            #expect(TimelineMerge.isWellFormed(existing))
        }
        let ids = existing.map(\.statusID)
        #expect(ids.first == "200")
        #expect(ids[1] == "gap:200")
        #expect(ids[2] == "120")
        #expect(ids.last == "100")
        #expect(ids.count == 23)
    }

    @Test("Re-fetching the same page changes nothing")
    func refetchIsIdempotent() {
        let existing = slots(["3", "2", "1"])
        let plan = TimelineMerge.plan(
            existing: existing, page: ["3", "2", "1"], direction: .newer, pageWasFull: false)

        #expect(plan.insertedStatusIDs.isEmpty)
        #expect(plan.slots.map(\.statusID) == ["3", "2", "1"])
    }

    @Test("Positions stay strictly descending through every operation")
    func positionsRemainOrdered() throws {
        var current = slots(["5", "4", "3"])

        current =
            TimelineMerge.plan(
                existing: current, page: ["9", "8", "7"], direction: .newer, pageWasFull: true
            ).slots
        #expect(TimelineMerge.isWellFormed(current))

        current =
            TimelineMerge.plan(
                existing: current, page: ["2", "1"], direction: .older, pageWasFull: false
            ).slots
        #expect(TimelineMerge.isWellFormed(current))

        let marker = current.first(where: { $0.isGapMarker })
        let gapID = try #require(marker).statusID
        current =
            TimelineMerge.plan(
                existing: current, page: ["6"], direction: .fillingGap(id: gapID),
                pageWasFull: false
            ).slots
        #expect(TimelineMerge.isWellFormed(current))
        #expect(current.map(\.statusID) == ["9", "8", "7", "6", "5", "4", "3", "2", "1"])
    }

    /// Neighbours one position apart, the way a gap that has moved down a few
    /// times ends up: forty posts cannot fit between them, and stepping past
    /// the lower one interleaved the page with the rows below.
    @Test("A page too big for the room around its gap renumbers rather than colliding")
    func crowdedGapRenumbers() {
        let existing = [
            Slot(statusID: "100", position: 12), Slot.gap(below: "100", position: 11),
            Slot(statusID: "20", position: 10), Slot(statusID: "19", position: 9),
            Slot(statusID: "18", position: 8),
        ]
        let page = (60...99).reversed().map(String.init)

        let plan = TimelineMerge.plan(
            existing: existing, page: page, direction: .fillingGap(id: "gap:100"),
            pageWasFull: true)

        let ids = plan.slots.filter { !$0.isGapMarker }.map(\.statusID)
        #expect(ids == ["100"] + page + ["20", "19", "18"])
        #expect(plan.slots.filter(\.isGapMarker).map(\.statusID) == ["gap:60"])
        #expect(TimelineMerge.isWellFormed(plan.slots))
        // The top keeps its place, so the next refresh still lands above it.
        #expect(plan.slots.first?.position == 12)
    }

    @Test("A full refresh leaves room for a page between itself and the old top")
    func fullRefreshLeavesRoom() throws {
        let existing = slots(["3", "2", "1"])
        let page = (10...49).reversed().map(String.init)
        let refreshed = TimelineMerge.plan(
            existing: existing, page: page, direction: .newer, pageWasFull: true)
        let gap = try #require(refreshed.slots.first { $0.isGapMarker })

        let filled = TimelineMerge.plan(
            existing: refreshed.slots, page: (4...9).reversed().map(String.init),
            direction: .fillingGap(id: gap.statusID), pageWasFull: false)

        #expect(TimelineMerge.isWellFormed(filled.slots))
        // Filled in place: the rows around the gap kept their positions.
        let before = Dictionary(
            uniqueKeysWithValues: refreshed.slots.map { ($0.statusID, $0.position) })
        for slot in filled.slots where before[slot.statusID] != nil {
            #expect(before[slot.statusID] == slot.position)
        }
    }

    @Test("A deletion removes the row and leaves the rest ordered")
    func deletion() {
        let existing = slots(["5", "4", "3"])
        let after = TimelineMerge.removing("4", from: existing)
        #expect(after.map(\.statusID) == ["5", "3"])
        #expect(TimelineMerge.isWellFormed(after))
    }

    @Test("A duplicated or misordered timeline is detected")
    func wellFormedDetectsProblems() {
        #expect(
            TimelineMerge.isWellFormed([
                Slot(statusID: "a", position: 10), Slot(statusID: "a", position: 9),
            ]) == false)
        #expect(
            TimelineMerge.isWellFormed([
                Slot(statusID: "a", position: 9), Slot(statusID: "b", position: 10),
            ]) == false)
    }
}

@Suite("Account settings")
struct AccountSettingsTests {

    @Test("Autoplay defaults on, with no per-network state to reason about")
    func autoplayDefault() {
        let settings = AccountSettings()
        #expect(settings.autoplayVideo)
        #expect(settings.startMuted)
    }

    @Test("Server preferences override local defaults")
    func adoptsServerPreferences() {
        var settings = AccountSettings()
        settings.adopt(
            Preferences(
                defaultVisibility: .private, defaultSensitive: true,
                defaultLanguage: "de", expandMedia: .hideAll))

        #expect(settings.defaultVisibility == .private)
        #expect(settings.defaultSensitive)
        #expect(settings.defaultLanguage == "de")
        #expect(settings.sensitiveMediaPolicy == .hideAll)
    }

    @Test("An unknown policy from a fork is ignored rather than adopted")
    func ignoresUnknownPolicies() {
        var settings = AccountSettings()
        let original = settings.sensitiveMediaPolicy
        settings.adopt(Preferences(defaultVisibility: .unknownCase, expandMedia: .unknownCase))
        #expect(settings.sensitiveMediaPolicy == original)
        #expect(settings.defaultVisibility == .public)
    }

    @Test("Modes are filtered by what the server can source")
    func visibleModes() {
        var settings = AccountSettings()
        settings.enabledModes = [.home, .photos, .video, .shorts, .news]

        let mastodon = ServerCapabilities(apiBase: URL(string: "https://m.test/")!)
        #expect(settings.visibleModes(capabilities: mastodon).contains(.news) == false)

        // News and Audio are not offered yet, so a stored choice of either
        // stays hidden even where the server could source it.
        let nextcloud = ServerCapabilities(
            apiBase: URL(string: "https://c.test/")!, onlyNewsFilter: true)
        #expect(settings.visibleModes(capabilities: nextcloud).contains(.news) == false)
        #expect(settings.visibleModes(capabilities: nextcloud) == FeedMode.defaultEnabled)
    }
}

@Suite("Poll scheduling")
struct PollSchedulerTests {

    @Test("The active account polls more often than the others")
    func activeAccountIsFaster() {
        let active = PollScheduler(isActiveAccount: true, activity: .interacting)
        let other = PollScheduler(isActiveAccount: false, activity: .interacting)
        #expect(active.interval == 30)
        #expect(other.interval == 180)
    }

    @Test("Going idle backs the interval off")
    func idleBacksOff() {
        let interacting = PollScheduler(isActiveAccount: true, activity: .interacting).interval
        let shortIdle = PollScheduler(isActiveAccount: true, activity: .idleShort).interval
        let longIdle = PollScheduler(isActiveAccount: true, activity: .idleLong).interval

        #expect(interacting! < shortIdle!)
        #expect(shortIdle! < longIdle!)
    }

    @Test("Low Power Mode doubles every interval")
    func lowPowerDoubles() {
        let normal = PollScheduler(isActiveAccount: true, activity: .interacting).interval!
        let saving = PollScheduler(
            isActiveAccount: true, activity: .interacting, isLowPowerMode: true
        ).interval!
        #expect(saving == normal * 2)
    }

    @Test("Low Data Mode does the same, and the two together no more than either")
    func lowDataDoubles() {
        let normal = PollScheduler(isActiveAccount: true, activity: .interacting).interval!
        let saving = PollScheduler(
            isActiveAccount: true, activity: .interacting, isLowDataMode: true
        ).interval!
        let both = PollScheduler(
            isActiveAccount: true, activity: .interacting, isLowPowerMode: true,
            isLowDataMode: true
        ).interval!
        #expect(saving == normal * 2)
        #expect(both == saving)
    }

    @Test("Manual mode and the background never schedule a tick")
    func noTimerCases() {
        #expect(
            PollScheduler(isActiveAccount: true, activity: .interacting, frequency: .manual)
                .interval == nil)
        // A background state is BGAppRefreshTask's job, not a timer's.
        #expect(PollScheduler(isActiveAccount: true, activity: .background).interval == nil)
    }

    @Test("On cellular with Wi-Fi-only sync, notifications still poll")
    func cellularNarrowsScope() {
        // A badge staying wrong is worse than the bytes it costs to fix.
        let scheduler = PollScheduler(
            isActiveAccount: true, activity: .interacting, isCellular: true, wifiOnlySync: true)
        #expect(scheduler.scope == .notificationsOnly)
        #expect(scheduler.interval != nil)
    }

    @Test("A tick stays inside the three-request budget")
    func requestBudget() {
        let busiest = PollPlan.make(
            scope: .full, timelineRecentlyVisible: true, unreadCountChanged: true)
        #expect(busiest.requestCount == 3)

        // Notifications are only fetched when the cheap call says something moved.
        let quiet = PollPlan.make(
            scope: .full, timelineRecentlyVisible: true, unreadCountChanged: false)
        #expect(quiet.wantsNotifications == false)
        #expect(quiet.requestCount == 2)

        let narrow = PollPlan.make(
            scope: .notificationsOnly, timelineRecentlyVisible: true, unreadCountChanged: false)
        #expect(narrow.wantsTimeline == false)
    }
}

@Suite("Quiet hours")
struct QuietHoursTests {

    private func date(hour: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date())!
    }

    @Test("A window inside one day")
    func sameDayWindow() {
        let quiet = QuietHours(startHour: 9, endHour: 17)
        #expect(quiet.isQuiet(at: date(hour: 12)))
        #expect(quiet.isQuiet(at: date(hour: 8)) == false)
        #expect(quiet.isQuiet(at: date(hour: 17)) == false)
    }

    @Test("A window that wraps midnight")
    func wrappingWindow() {
        let quiet = QuietHours(startHour: 22, endHour: 7)
        #expect(quiet.isQuiet(at: date(hour: 23)))
        #expect(quiet.isQuiet(at: date(hour: 3)))
        #expect(quiet.isQuiet(at: date(hour: 12)) == false)
    }

    @Test("No window set means never quiet")
    func unset() {
        #expect(QuietHours(startHour: nil, endHour: nil).isQuiet(at: date(hour: 3)) == false)
        #expect(QuietHours(startHour: 9, endHour: 9).isQuiet(at: date(hour: 9)) == false)
    }
}
