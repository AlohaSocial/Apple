// SPDX-License-Identifier: MIT

import AlohaMedia
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AlohaUI

@Suite("Link previews only reach public https pages")
struct LinkPreviewPolicyTests {

    @Test("A public https page is fetched")
    func publicHTTPS() {
        #expect(LinkPreviewPolicy.isFetchable(URL(string: "https://example.com/article")!))
        #expect(LinkPreviewPolicy.isFetchable(URL(string: "https://93.184.216.34/")!))
    }

    @Test("Plain http and other schemes are not")
    func otherSchemes() {
        #expect(!LinkPreviewPolicy.isFetchable(URL(string: "http://example.com/article")!))
        #expect(!LinkPreviewPolicy.isFetchable(URL(string: "ftp://example.com/file")!))
        #expect(!LinkPreviewPolicy.isFetchable(URL(string: "file:///etc/hosts")!))
    }

    @Test("Nothing on the reader's own network is")
    func localHosts() {
        for address in [
            "https://192.168.1.1/", "https://10.0.0.2/admin", "https://127.0.0.1:8080/",
            "https://nas.local/", "https://router/", "https://localhost/", "https://[::1]/",
            "https://[fd12:3456::1]/",
        ] {
            #expect(!LinkPreviewPolicy.isFetchable(URL(string: address)!), "\(address)")
        }
    }
}

#if canImport(CoreImage)
    @Suite("Photo filters draw from the file")
    struct PhotoFilterFileTests {

        private func writePNG(width: Int, height: Int) throws -> URL {
            let context = try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let image = try #require(context.makeImage())
            let url = FileManager.default.temporaryDirectory
                .appending(path: "filter-\(UUID().uuidString).png")
            let destination = try #require(
                CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return url
        }

        @Test("A filtered file comes back at its own size and type")
        func filtersAFile() async throws {
            let url = try writePNG(width: 120, height: 80)
            defer { try? FileManager.default.removeItem(at: url) }

            // Off the main actor, as the composer runs it.
            let rendered = await Task.detached {
                PhotoFilterRenderer.apply(
                    .mono, toFileAt: url, mimeType: "image/png", format: .heic)
            }.value
            let result = try #require(rendered)
            #expect(result.mimeType == "image/png")
            let source = try #require(CGImageSourceCreateWithData(result.data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 120 && image.height == 80)
        }

        @Test("Original, or a file that is not there, draws nothing")
        func nothingToDraw() throws {
            let url = try writePNG(width: 10, height: 10)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(
                PhotoFilterRenderer.apply(
                    .none, toFileAt: url, mimeType: "image/png", format: .heic)
                    == nil)
            let missing = FileManager.default.temporaryDirectory.appending(path: "missing.png")
            #expect(
                PhotoFilterRenderer.apply(
                    .mono, toFileAt: missing, mimeType: "image/png", format: .heic) == nil)
        }
    }
#endif
