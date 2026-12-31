// SPDX-License-Identifier: MIT

import Foundation

/// How the Aloha Directory's files, and the sign-up answer of a server chosen
/// from it, reach the app. A seam of its own rather than `HTTPTransport`:
/// these requests go to servers the person has no account with, so they carry
/// nothing and take no more than they asked for.
public protocol DirectoryFetching: Sendable {
    /// The body and response of a GET to `url`. Throws
    /// `DirectoryFetchFailure.tooLarge` once the body passes `limit` bytes.
    /// With `followsRedirects` a redirect to the same host over https is
    /// followed; any other one is the answer itself.
    func get(
        _ url: URL, limit: Int, followsRedirects: Bool
    ) async throws -> (Data, HTTPURLResponse)
}

public enum DirectoryFetchFailure: Error, Sendable {
    case tooLarge
    case invalidResponse
}

/// `DirectoryFetching` over the network: no cookies, cache, stored credentials
/// or entity tags, and the same headers from everybody.
public struct DirectorySession: DirectoryFetching {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .directory) {
        session = URLSession(configuration: configuration)
    }

    public func get(
        _ url: URL, limit: Int, followsRedirects: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(
            for: request, delegate: SameHostRedirects(isFollowing: followsRedirects))
        guard let http = response as? HTTPURLResponse else {
            throw DirectoryFetchFailure.invalidResponse
        }
        guard http.expectedContentLength <= Int64(limit) else {
            throw DirectoryFetchFailure.tooLarge
        }
        // Counted as they arrive: the length a server announces is a promise,
        // and one it may leave out.
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw DirectoryFetchFailure.tooLarge }
            data.append(byte)
        }
        return (data, http)
    }
}

/// Follows a redirect only to the host that was asked, over https, and only
/// where asked to. A refused one leaves the redirect itself as the answer.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    private let isFollowing: Bool

    init(isFollowing: Bool) {
        self.isFollowing = isFollowing
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        guard isFollowing, Self.isAllowed(from: task.originalRequest?.url, to: request.url) else {
            return nil
        }
        return request
    }

    static func isAllowed(from: URL?, to: URL?) -> Bool {
        guard let host = from?.host()?.lowercased(), let to else { return false }
        return to.scheme?.lowercased() == "https" && to.host()?.lowercased() == host
    }
}

extension URLSessionConfiguration {
    /// For the Aloha Directory and the servers it lists.
    public static var directory: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.forgetCookies()
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 60
        configuration.httpAdditionalHeaders = [
            "User-Agent": AlohaUserAgent.value,
            // Named, or URLSession fills in the person's own languages.
            "Accept-Language": "*",
        ]
        return configuration
    }
}
