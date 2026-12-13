// SPDX-License-Identifier: MIT

import Foundation

/// What a link written by somebody else may do when it is tapped.
///
/// A post's HTML comes from any server in the fediverse, and its `href` can
/// name any scheme: `smb:` makes the Mac's Finder connect to a share,
/// `shortcuts:` runs a Shortcut, another app's scheme acts in that app, and
/// the app's own `alohasocial:` opens the camera or cuts a sign-in short.
/// A web page is what a link in a post is for, so only that opens at once;
/// anything else is shown in full and asked about first, and the few that
/// have no business in a post never open. One rule, here, so the timeline,
/// the reader, the watch and every link around a post agree.
public enum LinkSafety {
    public enum Disposition: Sendable, Equatable {
        /// A web page: open it.
        case open
        /// Mail, a phone number, another app: open only once the reader has
        /// seen the whole address and said yes.
        case confirm
        /// Never from content.
        case refuse
    }

    /// The app's own schemes. `alohasocial` mirrors `RouteResolver.scheme`
    /// in AlohaUI, which this package cannot see; `aloha-run` is the stand-in
    /// the renderer gives a tappable run.
    static let appSchemes: Set<String> = ["alohasocial", "aloha-run"]

    /// Local files, and schemes that run or carry content rather than name
    /// a place; none has a reason to be in a post.
    static let refusedSchemes: Set<String> = [
        "file", "javascript", "vbscript", "data", "blob", "about",
    ]

    public static func disposition(for url: URL) -> Disposition {
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return .refuse }
        if scheme == "http" || scheme == "https" {
            // `https:evil` has no host and nothing a browser can open.
            guard let host = url.host(), !host.isEmpty else { return .refuse }
            return .open
        }
        if appSchemes.contains(scheme) || refusedSchemes.contains(scheme) { return .refuse }
        return .confirm
    }

    /// Bidirectional controls that reorder what follows them. In a link's
    /// text, an override turns `moc.live` into what reads as `evil.com`, so
    /// they are taken out there; in the rest of a post the two overrides
    /// (U+202D, U+202E) go too, since one left open runs on into a link.
    static func isBidiControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x202A...0x202E, 0x2066...0x2069: true
        default: false
        }
    }

    static func isBidiOverride(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x202D || scalar.value == 0x202E
    }

    static func removingBidiControls(_ text: String, overridesOnly: Bool = false) -> String {
        func drop(_ scalar: Unicode.Scalar) -> Bool {
            overridesOnly ? isBidiOverride(scalar) : isBidiControl(scalar)
        }
        guard text.unicodeScalars.contains(where: drop) else { return text }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !drop(scalar) { scalars.append(scalar) }
        return String(scalars)
    }

    // MARK: - What a link's text claims

    /// The host a link's visible text names, if it reads as an address or a
    /// handle: `https://www.example.com/page`, `example.com/page`,
    /// `@bob@example.com`. Nil for ordinary words.
    static func claimedHost(in text: String) -> String? {
        var rest = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))

        // A handle names its server after the second `@`.
        if rest.hasPrefix("@") {
            let parts = rest.dropFirst().split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return hostLike(parts[1])
        }

        if let range = rest.range(of: "://") {
            let scheme = rest[..<range.lowerBound]
            guard !scheme.isEmpty,
                scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) })
            else { return nil }
            rest = rest[range.upperBound...]
        }
        let end = rest.firstIndex { "/?#:".contains($0) || $0.isWhitespace } ?? rest.endIndex
        return hostLike(rest[..<end])
    }

    private static func hostLike(_ candidate: Substring) -> String? {
        let host = candidate.lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return nil }
        guard host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." })
        else { return nil }
        // A top-level domain is letters: `v2.0` and `3.14` are not hosts.
        guard let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter) else { return nil }
        return host
    }

    /// Whether `claimed`, the host a link's text shows, honestly describes
    /// `actual`, where it goes. A subdomain of the shown host is the same
    /// owner's; `www.` is noise either way.
    static func host(_ actual: String, matches claimed: String) -> Bool {
        func normal(_ host: String) -> String {
            var host = host.lowercased()
            if host.hasSuffix(".") { host.removeLast() }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            return host
        }
        let actual = normal(actual)
        let claimed = normal(claimed)
        return actual == claimed || actual.hasSuffix("." + claimed)
    }
}
