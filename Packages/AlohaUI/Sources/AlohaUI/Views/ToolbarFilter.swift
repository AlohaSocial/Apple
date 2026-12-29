// SPDX-License-Identifier: MIT

import SwiftUI

/// Measure the translated labels at the current text size before choosing the control.
extension View {
    func adaptiveFilter() -> some View {
        ViewThatFits(in: .horizontal) {
            self.pickerStyle(.segmented).labelsHidden().fixedSize()
            self.pickerStyle(.menu).labelsHidden()
        }
    }
}

extension EnvironmentValues {
    /// Whether a screen is one of several sharing a window's toolbar — a
    /// column of the Mac's multi-column view — and so keeps its filter out
    /// of it: three filters in one toolbar's centre say nothing about which
    /// column each belongs to.
    @Entry var sharesToolbar = false
}
