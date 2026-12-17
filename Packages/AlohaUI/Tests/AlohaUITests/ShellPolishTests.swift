// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaUI

@Suite("Shell polish")
struct ShellPolishTests {
    // MARK: - Settings search

    @Test("Settings search ignores case, accents and surrounding space")
    func settingsSearchMatchingRule() {
        #expect(SettingsSection.matches("DUNKEL", in: ["Darstellung", "dunkel hell"]))
        #expect(SettingsSection.matches("resume", in: ["Résumé"]))
        #expect(SettingsSection.matches("  cache ", in: ["Speicher cache"]))
        #expect(!SettingsSection.matches("bluetooth", in: ["Darstellung", "dunkel hell"]))
    }

    @Test("An empty search shows every section")
    func emptySearchShowsEverything() {
        for section in SettingsSection.allCases {
            #expect(section.matches(""))
            #expect(section.matches("   "))
        }
    }

    @Test("A section is found by its own title and its keywords")
    func sectionsFindThemselves() {
        for section in SettingsSection.allCases {
            #expect(section.matches(section.title))
        }
        #expect(SettingsSection.appearance.matches("dark"))
        #expect(SettingsSection.storage.matches("cache"))
        #expect(!SettingsSection.storage.matches("dark"))
    }

    @Test("Every section but Accounts is on exactly one group's page")
    func everySectionHasOneGroup() {
        let grouped = SettingsGroup.allCases.flatMap(\.sections)
        #expect(grouped.count == Set(grouped).count)
        #expect(Set(grouped) == Set(SettingsSection.allCases).subtracting([.accounts]))
        #expect(SettingsSection.groupedOrder.count == SettingsSection.allCases.count)
        #expect(SettingsSection.groupedOrder.first == .accounts)
        // A short list: the review asked for about seven rows, not eighteen.
        #expect(SettingsGroup.allCases.count <= 8)
    }

    @Test("A group is named after its first pane and found by any of its sections")
    func groupsShareTheMacNames() {
        for group in SettingsGroup.allCases {
            #expect(group.title == group.sections[0].title)
            #expect(group.symbolName == group.sections[0].tileSymbolName)
            for section in group.sections {
                #expect(group.matches(section.title))
            }
        }
        #expect(SettingsGroup.about.matches("cache"))
        #expect(!SettingsGroup.about.matches("autoplay"))
        #expect(SettingsGroup.feeds.matches("autoplay"))
    }

    // MARK: - ⌘1… order

    @Test("The menu bar numbers places in the sidebar's order")
    func placesFollowTheSidebar() {
        let places = ShellPlace.sidebarOrder(
            modes: [.home, .photos, .video], modeTitle: { "\($0)" })
        // Nextcloud Social's sidebar order: the feeds, then Activities,
        // Direct messages and Discover.
        #expect(
            places.map(\.route) == [
                .timeline(TimelineKey(mode: .home, source: .home)),
                .timeline(TimelineKey(mode: .photos, source: .home)),
                .timeline(TimelineKey(mode: .video, source: .home)),
                .notifications, .conversations, .explore,
            ])
    }

    @Test("Only the first nine places get a digit")
    func digitsStopAtNine() {
        #expect(ShellPlace.shortcutDigit(at: 0) == "1")
        #expect(ShellPlace.shortcutDigit(at: 8) == "9")
        #expect(ShellPlace.shortcutDigit(at: 9) == nil)
        #expect(ShellPlace.shortcutDigit(at: -1) == nil)
    }

    // MARK: - iPad tab customisation

    /// The system stores where a person pinned each tab under these ids, so
    /// two places sharing one would move together, and a place falling back
    /// to the catch-all would lose its position.
    @Test("Every pinnable iPad place has its own customisation id")
    func customisationIDsAreDistinct() {
        let routes: [Route] = [
            .lists, .interests, .collections(accountID: nil), .bookmarks,
            .favourites, .followRequests, .safety, .archived, .statistics, .settings,
            .notifications, .conversations, .explore,
        ]
        let ids = routes.map(ShellTab.customizationID(for:))
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains("aloha.tab.other"))
    }

    // MARK: - Haptics

    @Test("Haptics follow the app's own switch, not Reduce Motion")
    func hapticsGate() {
        #expect(Senses.allowsHaptics(enabled: true))
        #expect(!Senses.allowsHaptics(enabled: false))
    }

    @Test("Every cue has a Mac sound, since iOS sound IDs are silent there")
    func macSoundNames() {
        for cue in Senses.Cue.allCases {
            #expect(!cue.macSoundName.isEmpty)
        }
        #expect(Senses.Cue.like.macSoundName == "Tink")
        #expect(Senses.Cue.post.macSoundName != Senses.Cue.directMessage.macSoundName)
    }
}
