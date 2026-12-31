// SPDX-License-Identifier: MIT

import Foundation

/// What VoiceOver and Voice Control call a post's toggles: what a tap will
/// do now, so a post already liked offers "Remove from favorites".
nonisolated enum StatusActionNames {
    static func like(isOn: Bool) -> String {
        isOn
            ? String(
                localized: "Remove from favorites", bundle: .module, comment: "Accessibility action"
            )
            : String(localized: "Favorite", bundle: .module, comment: "Accessibility action")
    }

    static func boost(isOn: Bool) -> String {
        isOn
            ? String(localized: "Undo boost", bundle: .module, comment: "Accessibility action")
            : String(localized: "Boost", bundle: .module, comment: "Accessibility action")
    }

    static func bookmark(isOn: Bool) -> String {
        isOn
            ? String(
                localized: "Remove bookmark", bundle: .module, comment: "Accessibility action")
            : String(localized: "Bookmark", bundle: .module, comment: "Accessibility action")
    }
}
