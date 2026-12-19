// SPDX-License-Identifier: MIT

import Foundation

/// What the Settings search field finds.
///
/// It used to compare the query against English titles and English keyword
/// strings written into the view, so in German "Darstellung" found nothing
/// and "dunkel" found nothing either. Each section's title and keywords are
/// now localised strings, which a translator fills with the words people in
/// their language actually type — keeping the English ones people use anyway,
/// like "cache". Matching ignores case and accents, as the system's own
/// search does.
enum SettingsSection: CaseIterable, Sendable {
    case accounts, appearance, yourAccount, feeds, timeline, nextcloud, media
    case notifications, posting, intelligence, storage, content, soundAndTouch
    case moderation, deleteAccount, about

    var title: String {
        switch self {
        case .accounts: String(localized: "Accounts", bundle: .module, comment: "Settings section")
        case .appearance:
            String(localized: "Appearance", bundle: .module, comment: "Settings section")
        case .yourAccount:
            String(localized: "Your account", bundle: .module, comment: "Settings section")
        case .feeds: String(localized: "Feeds", bundle: .module, comment: "Settings section")
        // "Reading", as the web app's Settings names the same switches. It
        // was "My Feed", one line below "Feeds", and nobody could tell which
        // of the two held what.
        case .timeline: String(localized: "Reading", bundle: .module, comment: "Settings section")
        case .nextcloud:
            String(localized: "Nextcloud", bundle: .module, comment: "Settings section")
        case .media: String(localized: "Media", bundle: .module, comment: "Settings section")
        case .notifications:
            String(localized: "Notifications", bundle: .module, comment: "Settings section")
        case .posting: String(localized: "Posting", bundle: .module, comment: "Settings section")
        case .intelligence:
            String(localized: "Intelligence", bundle: .module, comment: "Settings section")
        case .storage: String(localized: "Storage", bundle: .module, comment: "Settings section")
        case .content: String(localized: "Content", bundle: .module, comment: "Settings section")
        case .soundAndTouch:
            String(localized: "Sound & touch", bundle: .module, comment: "Settings section")
        case .moderation:
            String(localized: "Moderation", bundle: .module, comment: "Settings section")
        case .deleteAccount:
            String(localized: "Delete account", bundle: .module, comment: "Settings section")
        case .about: String(localized: "About", bundle: .module, comment: "Settings section")
        }
    }

    /// The words that should find this section, in the reader's language.
    var keywords: String {
        switch self {
        case .accounts:
            String(
                localized: "account accounts add sign switch remove sign out log out",
                bundle: .module,
                comment:
                    "Settings search keywords for the Accounts section: words, separated by spaces, that people would type to find it. Translate into the words people in your language use; they do not have to match the English one for one."
            )
        case .appearance:
            String(
                localized:
                    "appearance theme dark light density serif icon counts numbers text size compact",
                bundle: .module,
                comment:
                    "Settings search keywords for the Appearance section, separated by spaces. Translate into the words people in your language would type."
            )
        case .yourAccount:
            String(
                localized:
                    "profile edit name bio avatar header fields featured hashtags channels migration export import move alias authorized apps tokens year wrapped on this day memories looking back recap nextcloud backup",
                bundle: .module,
                comment:
                    "Settings search keywords for the Your account section, separated by spaces. Translate into the words people in your language would type."
            )
        case .feeds:
            String(
                localized: "feeds modes home photos video shorts news audio screens timelines",
                bundle: .module,
                comment:
                    "Settings search keywords for the Feeds section, separated by spaces. Translate into the words people in your language would type."
            )
        case .timeline:
            String(
                localized:
                    "reading my feed timeline boosts replies pill position restore swipe links browser for you interests",
                bundle: .module,
                comment:
                    "Settings search keywords for the Reading section (how feeds behave), separated by spaces. Translate into the words people in your language would type."
            )
        case .nextcloud:
            String(
                localized: "nextcloud files push notification server connect",
                bundle: .module,
                comment:
                    "Settings search keywords for the Nextcloud section, separated by spaces. Translate into the words people in your language would type."
            )
        case .media:
            String(
                localized: "media autoplay video sensitive blur mute loop data",
                bundle: .module,
                comment:
                    "Settings search keywords for the Media section, separated by spaces. Translate into the words people in your language would type."
            )
        case .notifications:
            String(
                localized:
                    "notifications when to tell you push digest quiet hours delivery check sync often battery wi-fi data live activities",
                bundle: .module,
                comment:
                    "Settings search keywords for the Notifications section, separated by spaces. Translate into the words people in your language would type."
            )
        case .posting:
            String(
                localized: "posting compose composer visibility language alt draft",
                bundle: .module,
                comment:
                    "Settings search keywords for the Posting section, separated by spaces. Translate into the words people in your language would type."
            )
        case .intelligence:
            String(
                localized: "intelligence ai writing rewrite summary on-device apple",
                bundle: .module,
                comment:
                    "Settings search keywords for the Intelligence section, separated by spaces. Translate into the words people in your language would type."
            )
        case .storage:
            String(
                localized: "storage cache cached media clear disk",
                bundle: .module,
                comment:
                    "Settings search keywords for the Storage section, separated by spaces. Translate into the words people in your language would type."
            )
        case .content:
            String(
                localized:
                    "content filter filters language translate translation mute block break reminder pause wellbeing scrolling",
                bundle: .module,
                comment:
                    "Settings search keywords for the Content section, separated by spaces. Translate into the words people in your language would type."
            )
        case .soundAndTouch:
            String(
                localized: "sound touch haptics vibrate vibration audio chime tick senses silent",
                bundle: .module,
                comment:
                    "Settings search keywords for the Sound & touch section, separated by spaces. Translate into the words people in your language would type."
            )
        case .moderation:
            String(
                localized:
                    "moderation moderator reports admin administrator suspend silence trends",
                bundle: .module,
                comment:
                    "Settings search keywords for the Moderation section, separated by spaces. Translate into the words people in your language would type."
            )
        case .deleteAccount:
            String(
                localized: "delete account erase remove deactivate close",
                bundle: .module,
                comment:
                    "Settings search keywords for the Delete account section, separated by spaces. Translate into the words people in your language would type."
            )
        case .about:
            String(
                localized:
                    "about licence license version source code developer contact server peers activity federation keyboard shortcuts introduction tour privacy policy",
                bundle: .module,
                comment:
                    "Settings search keywords for the About section, separated by spaces. Translate into the words people in your language would type."
            )
        }
    }

    /// Whether `query` finds this section. An empty query finds everything.
    func matches(_ query: String) -> Bool {
        Self.matches(query, in: [title, keywords])
    }

    /// The rule on its own, so it can be tested without a catalog: any of the
    /// texts contains the query, ignoring case and accents — "dunkel" finds
    /// "Dunkel", "resume" finds "résumé".
    static func matches(_ query: String, in texts: [String]) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return texts.contains {
            $0.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// The few rows Settings opens with on iPhone, iPad and Vision Pro, each
/// leading to a page of the sections that belong together.
///
/// The phone's Settings used to be every section in one scroll — eighteen
/// headers, some thirty switches and pickers, sixteen links — while the Mac
/// already split the same sections into panes. These groups are the Mac's
/// sidebar groups, named after their first pane, so a setting is in the same
/// place on every device. Accounts stay at the top of the root, outside any
/// group, as before.
public enum SettingsGroup: String, CaseIterable, Codable, Hashable, Sendable {
    case yourAccount, appearance, feeds, posting, notifications, content, about

    /// The sections on the group's page, in the order the page shows them.
    var sections: [SettingsSection] {
        switch self {
        case .yourAccount: [.yourAccount, .nextcloud, .deleteAccount]
        case .appearance: [.appearance, .soundAndTouch]
        case .feeds: [.feeds, .timeline, .media]
        case .posting: [.posting, .intelligence]
        case .notifications: [.notifications]
        case .content: [.content, .moderation]
        case .about: [.about, .storage]
        }
    }

    /// The name of its first pane, so the row and the Mac's sidebar agree.
    var title: String { lead.title }

    /// The same symbol the first pane wears on the Mac.
    var symbolName: String { lead.tileSymbolName }

    private var lead: SettingsSection { sections[0] }

    /// Whether the search finds anything in the group.
    func matches(_ query: String) -> Bool {
        sections.contains { $0.matches(query) }
    }
}

extension SettingsSection {
    /// Every section in the order the groups list them, Accounts first: the
    /// Mac's sidebar order and the order a search shows results in.
    static var groupedOrder: [SettingsSection] {
        [.accounts] + SettingsGroup.allCases.flatMap(\.sections)
    }
}
