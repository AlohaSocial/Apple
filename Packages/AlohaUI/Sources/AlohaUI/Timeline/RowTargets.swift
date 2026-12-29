// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// How big the controls inside a post are drawn, and how far apart.
///
/// A timeline row packs its actions, poll options and reactions into the width
/// beside an avatar. A finger or a pointer hits 32pt there, and the row stays
/// one line. Eyes aim less finely: visionOS asks for targets of at least 44pt
/// with about 60pt between the centres of neighbours, and a look that lands
/// between two small targets picks neither. There the same controls grow and
/// spread; everywhere else nothing changes.
nonisolated enum RowTargets {
    #if os(visionOS)
        /// The height of a control in a row's action strip.
        static let height: Double = 44
        /// The smallest side of any control in a post; nothing below it.
        static let minimumSide: Double = 44
        /// Between a glyph and its number when each is its own control:
        /// 44 + 16 puts their centres 60pt apart.
        static let pairSpacing: Double = 16
        /// Between neighbouring chips and between poll options.
        static let chipSpacing: Double = AlohaMetrics.space3
        /// The glyph of a row action, and the font it is drawn in.
        static let glyphSide: Double = 22
        static let glyphFont: Font = .callout
    #else
        static let height: Double = 32
        static let minimumSide: Double = 0
        static let pairSpacing: Double = AlohaMetrics.space1
        static let chipSpacing: Double = AlohaMetrics.space2
        // The same presence the gaze gets on visionOS: a footnote glyph read
        // as fine print next to a photograph; callout reads as a control.
        static let glyphSide: Double = 20
        // 18/pt medium rather than the 16/pt regular a footnote was set in:
        // the strip spans the full width of a post, and a thin callout glyph
        // floating in that much space read as an ornament instead of a
        // control.
        static let glyphFont: Font = .system(size: 18, weight: .medium)
    #endif
}
