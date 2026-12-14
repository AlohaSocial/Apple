// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaHTML

private let parser = StatusHTMLParser()

@Suite("Link safety")
struct LinkSafetyTests {

    private func disposition(_ string: String) throws -> LinkSafety.Disposition {
        LinkSafety.disposition(for: try #require(URL(string: string)))
    }

    @Test("A web page opens; mail, phone and other apps are asked about")
    func dispositions() throws {
        #expect(try disposition("https://example.test/page") == .open)
        #expect(try disposition("HTTP://example.test") == .open)
        #expect(try disposition("mailto:someone@example.test") == .confirm)
        #expect(try disposition("tel:+491234") == .confirm)
        #expect(try disposition("smb://attacker.test/share") == .confirm)
        #expect(try disposition("shortcuts://run-shortcut?name=Wipe") == .confirm)
        #expect(try disposition("otherapp://do/something") == .confirm)
    }

    @Test("The app's own links, local files and script never open from content")
    func refusals() throws {
        #expect(try disposition("alohasocial://story?camera=1") == .refuse)
        #expect(try disposition("ALOHASOCIAL://oauth-callback?code=x") == .refuse)
        #expect(try disposition("aloha-run://3") == .refuse)
        #expect(try disposition("file:///etc/hosts") == .refuse)
        #expect(try disposition("javascript:alert(1)") == .refuse)
        #expect(try disposition("data:text/html,hi") == .refuse)
        #expect(try disposition("relative/path") == .refuse)
        #expect(try disposition("https:no-host") == .refuse)
    }

    @Test("Any scheme still parses as a web link, for the opener to judge")
    func parserKeepsTheAddress() {
        let result = parser.parse(#"<p><a href="smb://attacker.test/share">notes</a></p>"#)
        #expect(result.webLinks.map(\.absoluteString) == ["smb://attacker.test/share"])
    }

    @Test("The watch's attributed text keeps only web pages tappable")
    func attributedStringDropsOtherSchemes() throws {
        let text = parser.parse(
            #"<p><a href="https://example.test/a">web</a> <a href="shortcuts://run-shortcut?name=x">run</a> <a href="alohasocial://story">own</a></p>"#
        ).attributedString
        let web = try #require(text.range(of: "web"))
        let run = try #require(text.range(of: "run"))
        let own = try #require(text.range(of: "own"))
        #expect(text[web].link?.absoluteString == "https://example.test/a")
        #expect(text[run].link == nil)
        #expect(text[own].link == nil)
    }
}

/// `RichText.mentions` and `webLinks` list one entry per run, and a link
/// written across spans is several runs, so these compare sets.
@Suite("Link spoofing")
struct LinkSpoofingTests {

    private let mentions = [
        Status.Mention(
            id: "42", username: "bob", acct: "bob@trusted.test",
            url: URL(string: "https://trusted.test/@bob")),
        Status.Mention(
            id: "7", username: "alice", acct: "alice@evil.test",
            url: URL(string: "https://evil.test/@alice")),
    ]

    @Test("A mention whose text names someone else is a web link to its real target")
    func spoofedMention() throws {
        let html =
            #"<p><a href="https://evil.test/@alice" class="u-url mention">@bob@trusted.test</a></p>"#
        let result = parser.parse(html, mentions: mentions)

        #expect(result.mentions.isEmpty)
        #expect(Set(result.webLinks.map(\.absoluteString)) == ["https://evil.test/@alice"])
        // The real host is spelled out next to the claim.
        #expect(result.plainText == "@bob@trusted.test (evil.test)")
    }

    @Test("A spoofed mention is caught without the status's mention list too")
    func spoofedUndeclaredMention() {
        let html =
            #"<p><a href="https://evil.test/@alice" class="mention">@<span>bob</span></a></p>"#
        let result = parser.parse(html)
        #expect(result.mentions.isEmpty)
        #expect(Set(result.webLinks.map(\.absoluteString)) == ["https://evil.test/@alice"])
    }

    @Test("Mastodon's and Misskey's own mention markup stay mentions")
    func honestMentions() {
        let mastodon = parser.parse(
            #"<p><span class="h-card"><a href="https://trusted.test/@bob" class="u-url mention">@<span>bob</span></a></span></p>"#,
            mentions: mentions)
        #expect(Set(mastodon.mentions) == ["bob@trusted.test"])

        let withDomain = parser.parse(
            #"<p><a href="https://trusted.test/@bob" class="u-url mention">@<span>bob</span><span class="invisible">@trusted.test</span></a></p>"#,
            mentions: mentions)
        #expect(Set(withDomain.mentions) == ["bob@trusted.test"])
        #expect(withDomain.plainText == "@bob@trusted.test")

        // An account whose handle domain differs from the server it lives on.
        let delegated = [
            Status.Mention(
                id: "9", username: "carol", acct: "carol@example.test",
                url: URL(string: "https://social.example.test/users/carol"))
        ]
        let misskey = parser.parse(
            #"<p><a href="https://social.example.test/users/carol" class="u-url mention">@carol@example.test</a></p>"#,
            mentions: delegated)
        #expect(Set(misskey.mentions) == ["carol@example.test"])
    }

    @Test("A link whose text is another address shows where it really goes")
    func mismatchedAddress() {
        let result = parser.parse(
            #"<p>Log in at <a href="https://evil.test/login">https://bank.example/login</a></p>"#)
        #expect(result.plainText == "Log in at https://bank.example/login (evil.test)")
        // The disclosure is part of the same link.
        #expect(result.runs.last?.link == .web(URL(string: "https://evil.test/login")!))
    }

    @Test("Mastodon's shortened links, and ordinary words, gain nothing")
    func honestLinks() {
        let mastodon = parser.parse(
            #"<p><a href="https://www.example.com/a/long/path" rel="nofollow noopener" target="_blank"><span class="invisible">https://www.</span><span class="ellipsis">example.com/a/lo</span><span class="invisible">ng/path</span></a></p>"#
        )
        #expect(mastodon.plainText == "https://www.example.com/a/long/path")

        let words = parser.parse(#"<p><a href="https://evil.test/x">this article</a></p>"#)
        #expect(words.plainText == "this article")

        let subdomain = parser.parse(
            #"<p><a href="https://blog.example.com/post">example.com/post</a></p>"#)
        #expect(subdomain.plainText == "example.com/post")
    }

    @Test("Bidi controls are taken out of a link's text, and overrides out of all text")
    func bidiControls() {
        // U+202E would show "moc.live" as "evil.com" — reversed.
        let result = parser.parse(
            #"<p>a&#x202E;b <a href="https://evil.test/">&#x202E;moc.live&#x2066;</a></p>"#)
        let scalars = result.plainText.unicodeScalars.map(\.value)
        #expect(!scalars.contains(0x202E))
        #expect(!scalars.contains(0x2066))
        #expect(result.plainText.hasPrefix("ab moc.live"))

        // An isolate in ordinary text is somebody's right-to-left writing.
        let prose = parser.parse("<p>&#x2067;שלום&#x2069;</p>")
        #expect(prose.plainText.unicodeScalars.contains { $0.value == 0x2067 })
    }

    @Test("What a link's text claims to be")
    func claimedHost() {
        #expect(LinkSafety.claimedHost(in: "https://www.Example.com/page") == "www.example.com")
        #expect(LinkSafety.claimedHost(in: "example.com/page") == "example.com")
        #expect(LinkSafety.claimedHost(in: "@bob@trusted.test") == "trusted.test")
        #expect(LinkSafety.claimedHost(in: "@bob") == nil)
        #expect(LinkSafety.claimedHost(in: "this article") == nil)
        #expect(LinkSafety.claimedHost(in: "v2.0") == nil)
        #expect(LinkSafety.claimedHost(in: "example.com:8080/x") == "example.com")
    }
}

@Suite("Hostile nesting")
struct NestingTests {

    @Test("Deep formatting finishes quickly and still reads")
    func deepFormatting() {
        // 40 000 levels took 2.8 s when every run re-combined the stack.
        let html = String(repeating: "<b>x", count: 40_000)
        let started = ContinuousClock.now
        let result = parser.parse(html)
        #expect(ContinuousClock.now - started < .milliseconds(500))
        #expect(result.plainText.hasPrefix("xxx"))
        #expect(result.runs.allSatisfy { $0.style == .bold })
    }

    @Test("Deep links and spans finish quickly too")
    func deepLinks() {
        let anchors = String(repeating: #"<a href="https://e.test/">x"#, count: 8000)
        let spans = String(repeating: "<span><em>x", count: 8000)
        let started = ContinuousClock.now
        _ = parser.parse(anchors + String(repeating: "</a>", count: 8000))
        _ = parser.parse(spans)
        #expect(ContinuousClock.now - started < .milliseconds(500))
    }

    @Test("Formatting past the nesting cap is ignored, and closing tags still balance")
    func nestingCap() {
        let depth = StatusHTMLParser.maxNesting + 10
        let html =
            String(repeating: "<b>", count: depth) + "<i>deep</i>"
            + String(repeating: "</b>", count: depth) + "after"
        let result = parser.parse(html)
        let deep = result.runs.first { $0.text == "deep" }
        #expect(deep?.style == .bold)  // the <i> was past the cap
        #expect(result.runs.first { $0.text == "after" }?.style == [])
    }

    @Test("A body past the size cap is cut short, on a character boundary")
    func sizeCap() {
        let html = "<p>" + String(repeating: "é", count: StatusHTMLParser.maxInputBytes) + "</p>"
        let capped = StatusHTMLParser.capped(html)
        #expect(capped.utf8.count <= StatusHTMLParser.maxInputBytes)
        #expect(capped.utf8.count > StatusHTMLParser.maxInputBytes - 4)
        #expect(capped.hasSuffix("é"))
        #expect(StatusHTMLParser.capped("<p>short</p>") == "<p>short</p>")
    }
}
