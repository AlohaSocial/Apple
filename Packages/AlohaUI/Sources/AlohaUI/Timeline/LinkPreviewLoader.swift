// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import SwiftUI

/// Which link cards may have their picture fetched from the page itself.
///
/// Only a public `https` address: a card's URL is whatever the post's author
/// put there, and fetching it from the reader's Mac must not become a way to
/// make that Mac call a printer, a router or a NAS on its own network — or
/// send the request where anyone on the path can read it.
nonisolated enum LinkPreviewPolicy {
    static func isFetchable(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty
        else { return false }
        return !LocalNetwork.isLocal(host: host)
    }

    /// The longest side a fetched picture is kept at: a card is at most a
    /// column wide, on a 2× screen.
    static let maximumPixels = 1200

    /// The most a page's picture may be before it is not drawn at all.
    static let maximumBytes = 10 * 1024 * 1024
}

#if os(macOS)
    import ImageIO
    import LinkPresentation
    import UniformTypeIdentifiers

    /// The picture a page offers for itself, fetched from that page, for a
    /// link card the server sent without one.
    ///
    /// Only when the reader has asked for it (`MacOptions.linkPreviewsKey`):
    /// the request goes to the site the link leads to, which learns an
    /// address and a time, and a timeline should not make that call on a
    /// reader's behalf. Kept while there is memory for it, drawn down to the
    /// card's size, so a card scrolled past twice asks once and a long
    /// session does not keep every page's full-size picture.
    @MainActor
    final class LinkPreviewLoader {
        static let shared = LinkPreviewLoader()

        private final class Entry {
            let image: CGImage
            init(_ image: CGImage) { self.image = image }
        }

        private let images: NSCache<NSURL, Entry> = {
            let cache = NSCache<NSURL, Entry>()
            cache.totalCostLimit = 48 * 1024 * 1024
            return cache
        }()
        private var failed: Set<URL> = []

        func image(for url: URL) async -> Image? {
            if let entry = images.object(forKey: url as NSURL) {
                return Image(decorative: entry.image, scale: 1)
            }
            guard LinkPreviewPolicy.isFetchable(url), !failed.contains(url) else { return nil }
            guard let data = await Self.pictureData(for: url),
                let picture = await Self.downsample(data)
            else {
                // A remembered failure is a URL, not a picture; still, a week
                // of scrolling should not grow it without end.
                if failed.count > 1000 { failed.removeAll() }
                failed.insert(url)
                return nil
            }
            images.setObject(
                Entry(picture), forKey: url as NSURL, cost: picture.bytesPerRow * picture.height)
            return Image(decorative: picture, scale: 1)
        }

        private static func pictureData(for url: URL) async -> Data? {
            let provider = LPMetadataProvider()
            provider.timeout = 8
            guard let metadata = try? await provider.startFetchingMetadata(for: url),
                let item = metadata.imageProvider ?? metadata.iconProvider
            else { return nil }
            return await withCheckedContinuation { continuation in
                _ = item.loadDataRepresentation(for: UTType.image) { data, _ in
                    continuation.resume(returning: data)
                }
            }
        }

        /// Drawn straight to the card's size, off the main actor; never
        /// decoded whole.
        @concurrent
        private static func downsample(_ data: Data) async -> CGImage? {
            guard data.count <= LinkPreviewPolicy.maximumBytes,
                let source = CGImageSourceCreateWithData(
                    data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: LinkPreviewPolicy.maximumPixels,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
#endif
