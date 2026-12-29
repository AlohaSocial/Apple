// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaNetwork
import SwiftUI

/// A media filter can leave the page empty even when the timeline has cached rows.
struct FeedLoadNotice: View {
    let model: TimelineModel
    let isEmpty: Bool

    var body: some View {
        if let message {
            AlohaErrorStrip(
                message: message,
                title: model.isOffline && !isEmpty
                    ? nil : String(localized: "Couldn't refresh this feed", bundle: .module),
                style: isEmpty ? .placeholder : .strip,
                tone: model.isOffline ? .attention : .failure,
                retryEnabled: !model.isRefreshing
            ) { Task { await model.refresh() } }
        } else if isEmpty && (!model.hasCompletedFirstLoad || model.isRefreshing) {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }

    private var message: String? {
        guard model.isOffline else { return model.errorMessage }
        if isEmpty { return APIError.transport(URLError(.notConnectedToInternet)).errorDescription }
        return String(localized: "Offline — showing what's cached", bundle: .module)
    }
}
