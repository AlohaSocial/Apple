// SPDX-License-Identifier: MIT

import Testing

@testable import AlohaUI

/// Which of the composer's tools stay in the row, and which go to More.
@Suite("The composer's tool row")
@MainActor
struct ComposerToolbarTests {
    @Test("A narrow row keeps five tools, and paste takes the emoji's place")
    func narrowRow() {
        let row = ComposerTool.inline(isWide: false, hasPasteableMedia: false)
        #expect(row == [.media, .poll, .contentWarning, .visibility, .emoji])
        let pasting = ComposerTool.inline(isWide: false, hasPasteableMedia: true)
        #expect(pasting.count == 5)
        #expect(pasting.contains(.paste) && !pasting.contains(.emoji))
    }

    @Test("A wide row has room for every tool")
    func wideRow() {
        #expect(
            Set(ComposerTool.inline(isWide: true, hasPasteableMedia: false))
                == Set(ComposerTool.allCases))
    }
}
