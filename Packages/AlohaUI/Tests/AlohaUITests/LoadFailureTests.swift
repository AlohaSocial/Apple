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

    @Test("Raw networking and decoding errors use the same copy as API failures")
    func consistentMessages() {
        let timeout = URLError(.timedOut)
        #expect(LoadFailure.message(for: timeout) == APIError.transport(timeout).errorDescription)
        let malformed = DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "internal"))
        #expect(LoadFailure.message(for: malformed) == APIError.invalidResponse.errorDescription)
    }

    @Test("Any other failure says what went wrong")
    func failureHasMessage() {
        let message = LoadFailure.message(
            for: APIError.transport(URLError(.notConnectedToInternet)))
        #expect(message?.isEmpty == false)
        #expect(LoadFailure.message(for: APIError.notFound()) != nil)
    }
}
