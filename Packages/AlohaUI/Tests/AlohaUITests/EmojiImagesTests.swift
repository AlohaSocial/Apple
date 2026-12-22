// SPDX-License-Identifier: MIT

import AlohaModels
import CoreGraphics
import Foundation
import Observation
import Synchronization
import Testing

@testable import AlohaUI

@MainActor
@Suite("Emoji pictures")
struct EmojiImagesTests {

    private static let picture: CGImage = {
        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }()

    private func emoji(_ name: String) -> CustomEmoji {
        CustomEmoji(shortcode: name, url: URL(string: "https://emoji.test/\(name).png"))
    }

    /// Every load succeeds at once, except for shortcodes starting "broken".
    private func images(capacity: Int = 256) -> EmojiImages {
        EmojiImages(capacity: capacity) { url in
            url.lastPathComponent.hasPrefix("broken") ? nil : Self.picture
        }
    }

    /// Waits up to two seconds for `condition`.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test("A picture that arrives redraws the views showing it, and no others")
    func perEmojiInvalidation() async {
        let images = images()
        let blobcat = emoji("blobcat")
        let blobfox = emoji("blobfox")
        let changed = Mutex(false)

        // A row showing only blobcat, as its body would read it.
        withObservationTracking {
            _ = images.image(for: blobcat)
            _ = images.hasFailed(blobcat)
        } onChange: {
            changed.withLock { $0 = true }
        }

        images.load([blobfox], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: blobfox) != nil })
        #expect(!changed.withLock { $0 })

        images.load([blobcat], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: blobcat) != nil })
        #expect(changed.withLock { $0 })
    }

    @Test("Asking for a picture again neither loads it again nor redraws anything")
    func loadIsIdempotent() async {
        let count = Mutex(0)
        let images = EmojiImages { _ in
            count.withLock { $0 += 1 }
            return Self.picture
        }
        let blobcat = emoji("blobcat")
        images.load([blobcat], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: blobcat) != nil })

        let changed = Mutex(false)
        withObservationTracking {
            _ = images.image(for: blobcat)
        } onChange: {
            changed.withLock { $0 = true }
        }
        images.load([blobcat, blobcat], holding: EmojiImages.Hold())
        try? await Task.sleep(for: .milliseconds(50))
        #expect(count.withLock { $0 } == 1)
        #expect(!changed.withLock { $0 })
    }

    @Test("A picture that does not load is drawn as its shortcode")
    func failure() async {
        let images = images()
        let broken = emoji("broken")
        #expect(!images.hasFailed(broken))
        images.load([broken], holding: EmojiImages.Hold())
        #expect(await eventually { images.hasFailed(broken) })
        #expect(images.image(for: broken) == nil)
        // An emoji without a URL never had a picture to wait for.
        #expect(images.hasFailed(CustomEmoji(shortcode: "nothing")))
    }

    /// A failure used to be for good: a moment offline left shortcodes until
    /// the app was started again.
    @Test("A picture that did not load is asked for again later, and then drawn")
    func failureIsRetried() async {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = Mutex(start)
        let isOnline = Mutex(false)
        let requests = Mutex(0)
        let images = EmojiImages(
            loader: { _ in
                requests.withLock { $0 += 1 }
                return isOnline.withLock { $0 } ? Self.picture : nil
            }, now: { clock.withLock { $0 } })
        let blobcat = emoji("blobcat")
        images.load([blobcat], holding: EmojiImages.Hold())
        #expect(await eventually { images.hasFailed(blobcat) })

        // Not at once: a picture that is gone is not asked for on every scroll.
        isOnline.withLock { $0 = true }
        images.load([blobcat], holding: EmojiImages.Hold())
        try? await Task.sleep(for: .milliseconds(50))
        #expect(requests.withLock { $0 } == 1)

        clock.withLock { $0 = start.addingTimeInterval(31) }
        images.load([blobcat], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: blobcat) != nil })
        #expect(!images.hasFailed(blobcat))
    }

    @Test("Each further failure is left alone for longer, up to an hour")
    func retryBacksOff() {
        #expect(EmojiImages.retryDelay(afterFailures: 1) == 30)
        #expect(EmojiImages.retryDelay(afterFailures: 2) == 120)
        #expect(EmojiImages.retryDelay(afterFailures: 20) == 3_600)
    }

    @Test("Past capacity the least recently drawn pictures nothing holds are let go")
    func leastRecentlyUsedEviction() async {
        let images = images(capacity: 4)
        let onScreen = EmojiImages.Hold()
        let held = [emoji("held0"), emoji("held1")]
        images.load(held, holding: onScreen)

        // Six more, each drawn once and then scrolled away.
        let passing = (0..<6).map { emoji("passing\($0)") }
        for item in passing {
            let hold = EmojiImages.Hold()
            images.load([item], holding: hold)
            #expect(await eventually { images.image(for: item) != nil })
            hold.release()
        }

        #expect(images.loadedPictures <= 4)
        // What is on screen stays, however long ago it was drawn.
        for item in held { #expect(images.image(for: item) != nil) }
        // The most recent stays; the oldest went.
        #expect(images.image(for: passing[5]) != nil)
        #expect(images.image(for: passing[0]) == nil)
        #expect(images.image(for: passing[1]) == nil)
    }

    @Test("A picture let go is loaded again when it is drawn again")
    func evictedPictureReloads() async {
        let images = images(capacity: 1)
        let first = emoji("first")
        let second = emoji("second")
        images.load([first], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: first) != nil })
        images.load([second], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: second) != nil })
        #expect(await eventually { images.image(for: first) == nil })

        // A row reading the empty slot is told when its picture is back.
        let changed = Mutex(false)
        withObservationTracking {
            _ = images.image(for: first)
        } onChange: {
            changed.withLock { $0 = true }
        }
        images.load([first], holding: EmojiImages.Hold())
        #expect(await eventually { images.image(for: first) != nil })
        #expect(changed.withLock { $0 })
    }

    @Test("A view's hold follows what it shows now")
    func holdIsReplaced() async {
        let images = images(capacity: 1)
        let hold = EmojiImages.Hold()
        let before = emoji("before")
        let after = emoji("after")
        images.load([before], holding: hold)
        #expect(await eventually { images.image(for: before) != nil })
        // The post was edited: it shows another emoji, and lets the old go.
        images.load([after], holding: hold)
        #expect(await eventually { images.image(for: after) != nil })
        #expect(await eventually { images.image(for: before) == nil })
        #expect(!hold.isEmpty)
    }
}
