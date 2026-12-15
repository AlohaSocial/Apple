// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaModels
import Foundation
import SwiftData

/// The account's filters, for posts read outside the app's lists: a widget,
/// an alert, Siri.
///
/// Those read the cache or ask the server themselves, and none of them went
/// through the lists' `FilterVerdicts` — so a post a hide filter was written
/// for still turned up on the Home Screen and in an alert. They read the
/// filters the app synced (`SupportStore.replaceFilters`) from the store,
/// read-only, and decide together with the server's own verdict.
public struct FilterScreen: Sendable {
    public let filters: [Filter]
    public let context: FilterContext

    public init(filters: [Filter], context: FilterContext) {
        self.filters = filters
        self.context = context
    }

    /// The account's synced filters. One small fetch, and nothing at all
    /// where the store cannot be read: the server's verdict still applies.
    public static func load(
        accountID: UUID, context: FilterContext,
        container: ModelContainer = StoreContainer.reader()
    ) async -> FilterScreen {
        let filters =
            (try? await SupportStore(modelContainer: container).activeFilters(
                accountID: accountID)) ?? []
        return FilterScreen(filters: filters, context: context)
    }

    public func decision(for status: Status, now: Date = Date()) -> FilterEvaluator.Decision {
        FilterEvaluator.decision(for: status, filters: filters, context: context, now: now)
    }
}
