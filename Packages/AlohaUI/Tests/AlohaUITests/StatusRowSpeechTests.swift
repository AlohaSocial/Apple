// SPDX-License-Identifier: MIT

import AlohaModels
import Testing

@testable import AlohaUI

@Suite("What VoiceOver says about a post")
struct StatusRowSpeechTests {
    @Test("A toggle is named for what a tap does now")
    func actionNames() {
        #expect(StatusActionNames.like(isOn: false) == "Favorite")
        #expect(StatusActionNames.like(isOn: true) == "Remove from favorites")
        #expect(StatusActionNames.boost(isOn: false) == "Boost")
        #expect(StatusActionNames.boost(isOn: true) == "Undo boost")
        #expect(StatusActionNames.bookmark(isOn: true) == "Remove bookmark")
    }

    @Test("A post not everybody can see says who can")
    func audience() {
        #expect(StatusRow.spokenAudience(.private) == "Followers only")
        #expect(StatusRow.spokenAudience(.direct) == "Direct message")
        #expect(StatusRow.spokenAudience(.public) == nil)
    }
}
