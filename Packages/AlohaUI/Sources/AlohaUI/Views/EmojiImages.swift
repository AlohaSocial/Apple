// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import CoreGraphics
import Observation
import SwiftUI

/// The pictures behind custom emoji, loaded once and shared by every post,
/// name and content warning that shows them.
///
/// A `Text` can only hold an `Image` it already has, so a body draws its
/// shortcodes' space first and its pictures as they arrive; the first frame
/// is never held up waiting for a server's emoji.
///
/// Each picture is observed on its own (`Slot`): an emoji that arrives
/// redraws the rows that show it, not every row on screen with an emoji in
/// it. Memory is bounded: past `capacity` pictures, the least recently drawn
/// ones that no view on screen holds (`Hold`) are let go, and come back from
/// the disk cache when they are needed again.
@MainActor
final class EmojiImages {
    static let shared = EmojiImages()

    /// One emoji's picture, observed on its own.
    @MainActor
    @Observable
    final class Slot {
        fileprivate(set) var image: CGImage?
        /// A picture that would not load: the shortcode is drawn instead, as
        /// the server's own renderer does for an emoji it does not have.
        fileprivate(set) var failed = false
        /// How often in a row it did not load, and when to ask again. A
        /// device that was offline for a moment must not show shortcodes
        /// until the app is started again.
        @ObservationIgnored fileprivate var failures = 0
        @ObservationIgnored fileprivate var retryAt = Date.distantPast
        /// Not observed: asking for the picture changes nothing on screen.
        @ObservationIgnored fileprivate var requested = false
        @ObservationIgnored fileprivate var lastUse: UInt64 = 0
    }

    /// The slots one view draws, kept for as long as it is on screen, so a
    /// picture in view is never the one let go.
    final class Hold {
        fileprivate var slots: [Slot] = []

        var isEmpty: Bool { slots.isEmpty }

        /// Off screen: what it showed may be let go.
        func release() { slots.removeAll() }
    }

    /// Pixels, not points: a 20 pt emoji on a 3× screen at large text sizes
    /// without decoding the original, which can be a 1024px upload.
    private static let pixelSize = CGSize(width: 128, height: 128)

    /// Pictures kept at most, beyond those on screen. At 128 px a picture is
    /// at most 64 KB, so this is about 16 MB.
    let capacity: Int
    private let loader: (URL) async -> CGImage?
    private let now: () -> Date
    /// Not observed: only each slot is.
    private var slots: [URL: Slot] = [:]
    private var loadedCount = 0
    private var clock: UInt64 = 0

    init(
        capacity: Int = 256,
        loader: @escaping (URL) async -> CGImage? = EmojiImages.fromCache,
        now: @escaping () -> Date = Date.init
    ) {
        self.capacity = capacity
        self.now = now
        self.loader = loader
    }

    /// How long a picture that did not load is left alone: half a minute,
    /// then four times as long after each further failure, an hour at most.
    /// One that is gone for good is not asked for on every scroll.
    static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        min(30 * pow(4, Double(max(failures, 1) - 1)), 3_600)
    }

    static func fromCache(_ url: URL) async -> CGImage? {
        await ImageLoader.shared.image(for: url, targetSize: pixelSize, scale: 1)
    }

    static func url(of emoji: CustomEmoji) -> URL? {
        // The still frame when the server has one: an emoji in running text
        // is not worth an animation loop per row.
        emoji.staticURL ?? emoji.url
    }

    /// The slot for `url`, made on first use; every use counts as recent.
    func slot(for url: URL) -> Slot {
        clock += 1
        if let existing = slots[url] {
            existing.lastUse = clock
            return existing
        }
        let created = Slot()
        created.lastUse = clock
        slots[url] = created
        return created
    }

    func image(for emoji: CustomEmoji) -> CGImage? {
        Self.url(of: emoji).flatMap { slot(for: $0).image }
    }

    func hasFailed(_ emoji: CustomEmoji) -> Bool {
        Self.url(of: emoji).map { slot(for: $0).failed } ?? true
    }

    /// Loads what is not loaded yet, and makes `hold` keep exactly these.
    func load(_ emojis: [CustomEmoji], holding hold: Hold) {
        var held: [Slot] = []
        held.reserveCapacity(emojis.count)
        for emoji in emojis {
            guard let url = Self.url(of: emoji) else { continue }
            let slot = slot(for: url)
            held.append(slot)
            guard !slot.requested, slot.image == nil, !slot.failed || now() >= slot.retryAt
            else { continue }
            slot.requested = true
            Task {
                let image = await loader(url)
                slot.requested = false
                if let image {
                    slot.image = image
                    slot.failed = false
                    slot.failures = 0
                    loadedCount += 1
                    trimIfNeeded()
                } else {
                    slot.failures += 1
                    slot.retryAt = now().addingTimeInterval(
                        Self.retryDelay(afterFailures: slot.failures))
                    // Set once: a retry that fails redraws nothing.
                    if !slot.failed { slot.failed = true }
                }
            }
        }
        hold.slots = held
    }

    /// How many pictures are held in memory now: for tests.
    var loadedPictures: Int { loadedCount }

    /// Lets go of the least recently drawn pictures nothing holds, down to
    /// three quarters of `capacity`, so the next arrivals do not trim again.
    /// A slot itself stays, empty, so a view that already reads it is told
    /// when its picture comes back; only far past `capacity` are the oldest
    /// empty slots dropped too.
    private func trimIfNeeded() {
        guard loadedCount > capacity else { return }
        var unheld: [(url: URL, lastUse: UInt64)] = []
        for url in Array(slots.keys) where isKnownUniquelyReferenced(&slots[url]!) {
            if let slot = slots[url], slot.image != nil { unheld.append((url, slot.lastUse)) }
        }
        unheld.sort { $0.lastUse < $1.lastUse }
        for entry in unheld.prefix(loadedCount - capacity * 3 / 4) {
            slots[entry.url]?.image = nil
            loadedCount -= 1
        }
        pruneEmptySlots()
    }

    private func pruneEmptySlots() {
        guard slots.count > capacity * 8 else { return }
        var empty: [(url: URL, lastUse: UInt64)] = []
        for url in Array(slots.keys) where isKnownUniquelyReferenced(&slots[url]!) {
            if let slot = slots[url], slot.image == nil, !slot.requested {
                empty.append((url, slot.lastUse))
            }
        }
        empty.sort { $0.lastUse < $1.lastUse }
        for entry in empty.prefix(slots.count - capacity * 4) { slots[entry.url] = nil }
    }
}

extension Text {
    /// Several `Text`s as one, so a run of text and an emoji picture wrap and
    /// truncate together.
    ///
    /// Built as an interpolation rather than with `+`, which is deprecated,
    /// and not from a literal, which the string catalog would extract as a
    /// key of nothing but placeholders.
    static func concatenating(_ parts: [Text]) -> Text {
        var interpolation = LocalizedStringKey.StringInterpolation(
            literalCapacity: 0, interpolationCount: parts.count)
        for part in parts { interpolation.appendInterpolation(part) }
        return Text(LocalizedStringKey(stringInterpolation: interpolation))
    }

    /// A custom emoji drawn at the size of the text around it.
    static func emoji(_ image: CGImage, pointSize: CGFloat) -> Text {
        let scale = CGFloat(max(image.height, 1)) / max(pointSize, 1)
        return Text(Image(decorative: image, scale: scale))
            // A picture sits on the baseline; centred on the line it reads as
            // a letter rather than a raised badge.
            .baselineOffset(-pointSize * 0.2)
    }
}
