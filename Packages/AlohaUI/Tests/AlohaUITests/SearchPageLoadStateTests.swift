// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaUI

@Suite("Search pagination state")
struct SearchPageLoadStateTests {
    @Test("An older page cannot clear a newer request's loading state")
    func staleRequestCannotFinishCurrentLoad() {
        var state = SearchPageLoadState()
        let olderRequest = state.begin()
        state.invalidate()
        let currentRequest = state.begin()

        state.finish(olderRequest)

        #expect(state.isLoading)
        #expect(!state.isCurrent(olderRequest))
        #expect(state.isCurrent(currentRequest))

        state.finish(currentRequest)
        #expect(!state.isLoading)
    }

    @Test("A late page is rejected after its query or offset changes")
    func latePageCannotAppendToANewerFirstPage() {
        var state = SearchPageLoadState()
        let searchID = UUID()
        let requestID = state.begin()

        #expect(
            state.accepts(
                requestID, searchID: searchID, currentSearchID: searchID,
                offset: 20, currentOffset: 20))
        #expect(
            !state.accepts(
                requestID, searchID: searchID, currentSearchID: searchID,
                offset: 40, currentOffset: 20))
        #expect(
            !state.accepts(
                requestID, searchID: searchID, currentSearchID: UUID(),
                offset: 20, currentOffset: 20))
    }
}
