// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaUI

/// The German strings live in this package's own catalog, which ships as a
/// separate resource bundle inside the app. A string looked up without
/// `bundle: .module` is looked up in the app's main bundle, which has none of
/// them, and shows in English whatever the device language.
@Suite("Package strings come from the package's own catalog")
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
