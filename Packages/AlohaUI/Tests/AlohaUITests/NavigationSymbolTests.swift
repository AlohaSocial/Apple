// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import Testing

@testable import AlohaUI

#if os(macOS)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

@MainActor
struct NavigationSymbolTests {
    @Test func navigationSymbolsResolve() {
        let modes = FeedMode.allCases
        let places = ShellPlace.sidebarOrder(modes: modes, modeTitle: { $0.rawValue })
        let symbols = places.map(\.symbolName)
        #expect(Array(symbols.prefix(modes.count)) == modes.map(\.symbolName))
        #expect(Set(symbols).count == places.count)
        let actions = [
            AlohaSymbol.comments, AlohaSymbol.repost, AlohaSymbol.reply, AlohaSymbol.edit,
            AlohaSymbol.poll, AlohaSymbol.translate,
            AlohaSymbol.list, AlohaSymbol.listFilled, AlohaSymbol.collections,
            AlohaSymbol.collectionsFilled, AlohaSymbol.directMessageFilled, AlohaSymbol.media,
            AlohaSymbol.discoverFilled, AlohaSymbol.mute, AlohaSymbol.unmute,
        ]
        for symbol in symbols + modes.map(\.selectedSymbolName) + actions {
            #if os(macOS)
                #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
            #elseif canImport(UIKit)
                #expect(UIImage(systemName: symbol) != nil)
            #endif
        }
    }
}
