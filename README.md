# Aloha Social

A fediverse client for Apple platforms — iPhone, iPad, Mac, Apple Vision Pro,
Apple Watch and Apple TV. Built for iOS 27 / iPadOS 27 / macOS 27 / visionOS 27 /
watchOS 27 / tvOS 27 and nothing older.

Aloha Social speaks the Mastodon client API, so it works with Mastodon,
GoToSocial, Akkoma and anything else that serves that protocol. Its primary
target is the [Aloha Social server](https://github.com/AlohaSocial/social) on
[Nextcloud](https://nextcloud.com), and it goes further there: photo, video,
short-video, audio, news and story experiences, Bluesky and Eurosky through the
AT Protocol bridge, and Nextcloud Files and Talk, built on the extensions that
server publishes alongside the Mastodon surface. Every extension sits behind a
capability check, so the app stays fully usable on a plain Mastodon server.

Text posts. Photos, the way Pixelfed does them. Long video, the way PeerTube
does it. Short vertical video, the way Loops does it. Audio. One app, one
account list, six platforms.

Six platforms, but not six identical apps, and deliberately so
([docs/00 §3](docs/00-overview.md)):

| Platform | What it is |
|---|---|
| iPhone, iPad | The full app. Tabs on iPhone, a sidebar on iPad, iPhone Duo aware. |
| Mac | A native Mac app: sidebar, menus and keyboard shortcuts, several windows, a menu bar extra, its own Settings window. |
| Apple Vision Pro | The full app, plus media in their own windows and spatial photos. |
| Apple Watch | A companion: home timeline, notifications, quick actions, short replies, complications. It never signs in on its own; the phone hands over the account. |
| Apple TV | Video only: Video and Shorts shelves, search, and a Top Shelf. No composer. Signs in with a QR code. |

## What is in it

**Reading.** Home, Local, Federated, lists, hashtags, links and trends, with
your place kept across devices through the server's read markers and a
"You're caught up" divider. Threads, quote posts, polls, edit history,
translation (on the server or on the device), content warnings and filters.
Counts of likes, boosts and followers stay hidden until you switch them on.

**Media modes.** Photos as a feed or a grid, long video with a watch page,
Shorts, an audio player with a queue, lock-screen controls, playback speed and
a sleep timer, a reader for news and long posts, and stories with their own
camera. Watch Together uses SharePlay. Low Data Mode and cellular lower the
video bit rate and the image prefetch.

**Posting.** One composer for text, photos (with filters, focal point and alt
text, including "Describe all" on the device), video with trimming, polls,
threads, scheduled posts, drafts that sync through Nextcloud Files, custom
emoji, GIFs, places and the song that is playing. Pick which of your accounts
posts, in the app and in the share extension.

**People and safety.** Profiles, follow requests (accept or reject right in
Notifications), lists, muted and blocked accounts, filtered notifications,
reports, and a moderation view for admins.

**On-device intelligence.** Thread summaries and "Catch me up" for the posts
you missed, alt-text suggestions and rewriting help, all with Apple's
Foundation Models on the device. Nothing is ranked: timelines stay in order.

**Getting started.** One sign-in screen, a short way to find a server if you
have no account yet, and a skippable first run that helps a new account find
people through interests, suggestions and starter packs.

**Aloha Social server extras.** Memories, "Your year", statistics, stories,
channels, collections, Nextcloud Files browsing and saving, Talk calls, account
backup and migration from other networks, and the Bluesky / Eurosky bridge.

**Well-being.** A gentle "Time for a break?" reminder after a stretch of
scrolling, with the time set per account (or off).

**System integration.** Widgets (unread, mentions, messages, latest posts,
photo frame, quick compose), Control Center controls, Live Activities for
uploads, poll endings and scheduled posts, Shortcuts and Siri through App
Intents, Spotlight, Handoff, a Focus filter, push notifications with reply and
quick actions on iPhone, iPad and Mac, and the share extension.

## Status

**1.0 in TestFlight.** Builds for iOS (with watchOS), macOS (universal
purchase with iOS), visionOS and tvOS are being tested through TestFlight and
run against real Aloha Social and Mastodon servers.

About 145,000 lines of Swift, 108,000 of them in eight local packages, with
about 1,440 package tests and 83 UI tests. Every platform target
builds in Release with warnings as errors, and CI runs on every pull request:
the package tests on macOS and on an iOS simulator, a build for each platform,
the UI screen tours, strict swift-format and a licence check.

Everything below `docs/` is the contract the implementation satisfies, and
[docs/14 §6](docs/14-open-questions.md) records where it deliberately differs.

## Building

Xcode 27 and nothing older; the toolchain is not optional, because every
platform is pinned to the 27 line. Open `AlohaSocial.xcodeproj`, set a signing
team, and run. There are no dependencies to fetch — the eight packages are
`path:` siblings and there is no third-party code.

| Scheme | Builds |
|---|---|
| `AlohaSocial` | iPhone and iPad, with the watch app, widgets, and the share and notification extensions; visionOS with `-destination 'generic/platform=visionOS'` |
| `AlohaSocialMac` | The Mac app (product name `Aloha Social.app`) |
| `AlohaSocialWatch` | The watch app on its own |
| `AlohaSocialTV` | The Apple TV app and its Top Shelf |

`-AlohaMockServer` as a launch argument boots straight into a populated
timeline against the in-process mock, skipping OAuth. It is how the screen
tours run, and the fastest way to see the app without an account. Add
`-AlohaMockFirstRun` to see the first run of a new account, or
`-AlohaMockCatchUp` to come back to unread posts and activities with
"Catch me up" on offer.

Before a pull request, run what CI runs: `swift test` in each package under
`Packages/`, `xcrun swift-format lint --strict --configuration .swift-format`
on the Swift files you changed, and `python3 tools/check-localisation.py`.
[CONTRIBUTING.md](CONTRIBUTING.md) has the commit rules and how translations
work (Transifex).

## Reading order

| Document | What it settles |
|---|---|
| [docs/00-overview.md](docs/00-overview.md) | Product scope, platforms, non-goals, vocabulary |
| [docs/01-architecture.md](docs/01-architecture.md) | Targets, Swift package layout, concurrency, dependency rules |
| [docs/02-server-api.md](docs/02-server-api.md) | The server contract: endpoints, capability detection, pagination, errors |
| [docs/03-auth-and-accounts.md](docs/03-auth-and-accounts.md) | API base discovery, OAuth + PKCE, Keychain, multi-account |
| [docs/04-data-model.md](docs/04-data-model.md) | SwiftData schema, DTO mapping, cache policy, migrations |
| [docs/05-core-ui.md](docs/05-core-ui.md) | Timelines, threads, profiles, notifications, search, settings |
| [docs/06-media-modes.md](docs/06-media-modes.md) | Photos, Video, Shorts, Audio, News, Stories, the media viewer |
| [docs/07-composer.md](docs/07-composer.md) | Posting: text, media, alt text, polls, threads, drafts, scheduling |
| [docs/08-notifications-sync.md](docs/08-notifications-sync.md) | Polling engine, background refresh, streaming, push |
| [docs/09-platforms-integrations.md](docs/09-platforms-integrations.md) | Per-platform UI, widgets, App Intents, share extension, Handoff |
| [docs/10-ai-features.md](docs/10-ai-features.md) | On-device Foundation Models and Translation framework features |
| [docs/11-safety-privacy-appstore.md](docs/11-safety-privacy-appstore.md) | Moderation UI, privacy manifest, App Store review requirements |
| [docs/12-conventions-quality.md](docs/12-conventions-quality.md) | Coding standards, testing, accessibility, localisation, CI |
| [docs/13-implementation-plan.md](docs/13-implementation-plan.md) | Phased work packages with acceptance criteria |
| [docs/14-open-questions.md](docs/14-open-questions.md) | Decisions deliberately left open, and assumptions made |
| [docs/15-ios-quality.md](docs/15-ios-quality.md) | The October 2026 iPhone and iPad quality pass |
| [docs/15-upstream-proposals.md](docs/15-upstream-proposals.md) | Server questions answered from the Social app's source, and proposals for it |

## Licence

MIT. See [LICENSE](LICENSE).

## Acknowledgements

Architectural debt is owed to [Ice Cubes](https://github.com/Dimillian/IceCubesApp)
by Thomas Ricouard — a modular, readable SwiftUI Mastodon client that showed
what the shape of this kind of app should be. Aloha Social shares none of its
code (Ice Cubes is AGPL v3, this is MIT) and none of its visual identity.
