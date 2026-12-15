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
}
