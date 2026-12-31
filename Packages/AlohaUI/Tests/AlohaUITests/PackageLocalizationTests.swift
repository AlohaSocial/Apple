// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaUI

/// Whether the build turned the string catalog into per-language tables;
/// an uncompiled one is still in the bundle as `Localizable.xcstrings`.
private nonisolated let catalogIsCompiled =
    Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings") == nil

/// The German strings live in this package's own catalog, which ships as a
/// separate resource bundle inside the app. A string looked up without
/// `bundle: .module` is looked up in the app's main bundle, which has none of
/// them, and shows in English whatever the device language.
///
/// The checks need the catalog compiled into per-language tables. Xcode's
/// build does that (the app, and the package tests on the iOS simulator), and
/// so does `swift test` with Xcode 27; the `swift test` of older toolchains
/// only copies `Localizable.xcstrings` into the bundle, which then reports
/// English alone. There the suite does not run, and says why.
@Suite(
    "Package strings come from the package's own catalog",
    .enabled(
        if: catalogIsCompiled,
        "This toolchain's swift test copied the string catalog uncompiled"))
struct PackageLocalizationTests {
    private func german(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "de")
        return String(localized: resource)
    }

    @Test("The catalog ships with the package, German included")
    func bundleHasGerman() {
        #expect(Bundle.module.localizations.contains("de"))
    }

    @Test("Timeline scope titles resolve in German")
    func timelineScopes() {
        let titles = TimelineSourceMenu.options(offersForYou: false).map { german($0.title) }
        #expect(titles == ["Mein Feed", "Lokal", "Global"])
    }

    @Test("Favorite and its undo resolve in German")
    func favorites() {
        #expect(german(LocalizedStringResource("Favorite", bundle: .module)) == "Favorisieren")
        #expect(
            german(LocalizedStringResource("Remove from favorites", bundle: .module))
                == "Aus Favoriten entfernen")
    }

    @Test("Whether a server works with Bluesky resolves in German")
    func bluesky() {
        #expect(
            german(LocalizedStringResource("Works with Bluesky", bundle: .module))
                == "Funktioniert mit Bluesky")
        #expect(german(LocalizedStringResource("No Bluesky", bundle: .module)) == "Ohne Bluesky")
    }
}

/// The apps share one vocabulary with the web app (docs/00 §7): a post is
/// favorited, a post that lasts 24 hours is a short, and the audience beside
/// Public is Unlisted.
@Suite("Every catalog keeps to the shared vocabulary")
struct VocabularyTests {
    private struct Catalog: Decodable {
        struct Entry: Decodable {
            var comment: String?
        }
        var strings: [String: Entry]
    }

    private static let root = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test(
        "No string uses another word",
        arguments: [
            "AlohaSocialMac", "AlohaSocialTV", "AlohaSocialWatch", "AlohaWidgets",
            "Packages/AlohaNetwork/Sources/AlohaNetwork/Resources",
            "Packages/AlohaUI/Sources/AlohaUI/Resources",
        ])
    func oneWording(folder: String) throws {
        let file = Self.root.appending(path: folder).appending(path: "Localizable.xcstrings")
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
        #expect(!catalog.strings.isEmpty)
        let otherWord = try Regex(
            #"\b(likes|liked|unliked?|favourite[sd]?|stor(y|ies)|quiet public)\b|^like( the| this)? post|^like$"#
        ).ignoresCase()
        let offenders = catalog.strings.keys.filter { $0.contains(otherWord) }
        #expect(offenders.isEmpty, "\(offenders.sorted())")
    }
}
