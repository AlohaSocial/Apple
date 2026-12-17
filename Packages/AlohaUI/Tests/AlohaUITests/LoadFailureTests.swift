// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import Testing

@testable import AlohaUI

/// What a failed load has to say for itself — and that a cancelled one has
/// nothing to say.
@Suite("Load failures")
@MainActor
struct LoadFailureTests {
    @Test("A cancelled load is not a failure")
    func cancellationIsSilent() {
        #expect(LoadFailure.message(for: CancellationError()) == nil)
        #expect(LoadFailure.message(for: APIError.cancelled) == nil)
        #expect(LoadFailure.message(for: URLError(.cancelled)) == nil)
        #expect(LoadFailure.message(for: APIError.transport(URLError(.cancelled))) == nil)
    }

    @Test("Any other failure says what went wrong")
    func failureHasMessage() {
        let message = LoadFailure.message(
            for: APIError.transport(URLError(.notConnectedToInternet)))
        #expect(message?.isEmpty == false)
        #expect(LoadFailure.message(for: APIError.notFound()) != nil)
    }
}
