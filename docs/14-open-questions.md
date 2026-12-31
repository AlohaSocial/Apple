# 14 — Open questions and assumptions

Decisions deliberately deferred, assumptions made where the specification had
to choose, and things to check with the server before building against them.

## 1. Assumptions made without being asked

| # | Assumption | Why | Cost of being wrong |
|---|---|---|---|
| 1 | ~~Autoplay is on by default in Shorts mode, Wi-Fi-only elsewhere.~~ **Resolved:** autoplay is always on, on every network, including cellular and Low Power Mode. One off-switch, no per-network states. | Confirmed by the product owner. | — |
| 2 | ~~Bundle id `com.nextcloud.alohasocial`.~~ **Resolved:** `social.aloha.client`, with `group.social.aloha.client` as the app group and the extensions under it (`.share`, `.widgets`, `.notificationservice`, `.watch`); the Mac app (2026-12-14) and the Apple TV app (2026-12-15) share `social.aloha.client` (universal purchase), the Top Shelf extension is `.topshelf`. | The brand moved to its own organisation before the first TestFlight build, which was the last cheap moment. `social.aloha.app` and its group were then taken by a free development team, which cannot hand them on, so the App Store ids use `.client` (2026-12-13). | — |
| 3 | The app name is "Aloha Social" and the URL scheme is `alohasocial://`. | From the working directory and the seed project. | Rename is cheap now, expensive after launch. |
| 4 | No CLAUDE.md at the repository root; conventions live in [12-conventions-quality.md](12-conventions-quality.md). | The multi-file spec set was chosen over the variant that added one. | None — a CLAUDE.md can be added later pointing at doc 12. |
| 5 | Age rating 17+. | Unrestricted access to arbitrary federated content. | Rejection at review if set lower. |
| 6 | No iCloud sync of any app state in 1.0. | Tokens are `ThisDeviceOnly` by design; syncing drafts and settings without syncing accounts is confusing. | A post-1.0 feature. |

## 2. Deferred past 1.0

- **Cross-account merged timeline and merged notifications.** Genuinely useful,
  genuinely hard: deduplication across servers, ordering across clock skew, and
  per-post account context on every action. The data model already carries
  `accountID` on every row, so it is additive.
- **Live Activities for anything but uploads.**
- **Immersive visionOS experiences.**
- **Safari extension** for "open this in Aloha Social".
- **Nextcloud Files browser** beyond the composer's path picker.
- **Admin and moderation console** over Nextcloud's admin API.
- **CarPlay** for audio mode.

**Deferred, then built anyway.** Annual reports / Wrapstodon
(`/api/v1/annual_reports`), memories (`/api/v1/memories/on_this_day`), starter
packs, places, channels, the follow graph and GIF search were all listed here
as past 1.0. Every one of them is now in the app — `AnnualReportView`,
`MemoriesView`, `StarterPacksView`, `PlaceView`, `ChannelsView`,
`FollowConstellationView`, `GIFPicker`, each behind its capability flag. They
were cheap once the endpoints were modelled, and none is load-bearing, which is
what made them easy to add and would make them easy to drop. Recorded in §6.

## 3. To verify against the server before building

| # | Question | Where it matters |
|---|---|---|
| 1 | ~~Does `POST /api/v1/statuses` honour `Idempotency-Key`?~~ **Answered:** yes, for an hour — but the key is stored only once the post exists, so a retry that overtakes a slow first attempt still double-posts, and scheduled and held-for-review posts skip it. The composer now checks the account's last few posts for an identical one before resending after a transient failure. Upstream fix proposed in [15](15-upstream-proposals.md) §2.7. | [07-composer.md](07-composer.md) §5 |
| 2 | ~~Does Nextcloud accept `scheduled_at` on create?~~ **Answered:** yes, at least five minutes ahead (`ScheduledStatusService::requestedTime`). | [07-composer.md](07-composer.md) §5 |
| 3 | ~~Does OAuth accept `urn:ietf:wg:oauth:2.0:oob` for a new registration?~~ **Answered:** yes; the code is shown on a page with a Copy button. It is sixty characters and lives ten minutes, so the TV shows a QR code and the code is pasted from the iPhone's Apple TV keyboard. A phone relay is proposed in [15](15-upstream-proposals.md) §1.3. | [03-auth-and-accounts.md](03-auth-and-accounts.md) §7 |
| 4 | ~~What credentials does WebDAV browsing need?~~ **Answered:** the Social token is issued by Social's own authorisation server and is not a Nextcloud session, so WebDAV refuses it. **Nextcloud Login Flow v2** grants a real app password, and one app password unlocks both Files browsing and push. Implemented; see §7. | [07-composer.md](07-composer.md) §6 |
| 5 | ~~Is an unsupported narrowing a 422?~~ **Answered:** never — unknown parameters are ignored on Nextcloud and Mastodon alike, so the probe could not detect anything. Narrowing is now decided by the software name alone. | [02-server-api.md](02-server-api.md) §4 |
| 6 | ~~Does `Account.avatar` still come back `""`?~~ **Answered:** yes, for an actor with no icon (`Person::exportAsLocal`), and `header` falls back to the avatar. The defensive decode stays, and a header equal to the avatar is now treated as no header. | [04-data-model.md](04-data-model.md) §2 |
| 7 | ~~Does the ActivityPub attachment-shape defect reach this client?~~ **Answered:** fixed on `master` (`MediaAttachment::asDocument`), and the client API was never affected. | [04-data-model.md](04-data-model.md) §2 |

## 4. Worth proposing upstream to Nextcloud

Each of these would make the client materially better and none is large.
All six are written up as issues ready to file in
[15-upstream-proposals.md](15-upstream-proposals.md) §2, with a full design for
Web Push.

1. **An `only_short` timeline narrowing**, decided on the write like `only_video`
   and `only_news` are, using duration and aspect from the stored media meta.
   It would turn Shorts mode from a heuristic into an exact feed and would
   benefit every client, not just this one.
2. **Web Push (`/api/v1/push/*`)**. Already identified upstream as a known
   weeks-long item. It is the single largest quality gap for a mobile client:
   everything else in this specification works around its absence.
3. **The streaming API.** Second largest, and a smaller win than push for a
   phone.
4. **Fill `meta.original.{width,height,duration}` for every video attachment.**
   The Shorts classifier degrades to a deferred reclassification without it, and
   every client that lays out media needs the aspect ratio to avoid layout shift.
5. **Make the root-rewrite rules part of the standard Nextcloud installation
   guidance**, or register the routes at the root from the app. Every third-party
   client is blocked on this, and the discovery dance in
   [03-auth-and-accounts.md](03-auth-and-accounts.md) §2 exists only because of it.
6. **A non-empty `static_url` distinct from `url` for animated custom emoji**,
   so a Reduce Motion reader can be shown a still.

## 5. Things intentionally not specified

- Exact pixel values, spacing numbers and animation durations. Those are the
  implementer's, within the design system's scale.
- The app icon and marketing assets.
- The precise wording of user-facing strings, beyond the few quoted where the
  wording carries a decision (the privacy statement, the `drop`/`filter`
  footnote, the "your server manages your name" message).
- Which of the seven built-in themes is the default. System.


## 6. Implementation status

Recorded 2026-09-20, after building the app against this specification, and
kept current since. **Phases 0–9 are implemented.** 294 tests across eight
package suites plus 62 UI tests; all five platform targets build in Release
with `SWIFT_TREAT_WARNINGS_AS_ERRORS=YES`; both extensions ship.

### Complete

Every phase in [13-implementation-plan.md](13-implementation-plan.md), including
the pieces that were partial in the first pass: alt-text generation, on-device
translation, video trim, scheduled-post management, Web Push, the upload Live
Activity, the collections UI, the Nextcloud attach picker, String Catalogs and
the CI gates.

### Deliberately different from the specification

| Change | Why |
|---|---|
| `ContentMode` is named **`FeedMode`** | Collides with SwiftUI's own `ContentMode`. |
| `AlohaStore` depends on `AlohaHTML` | The plain-text projection is derived at write time; deriving it elsewhere would mean two parsers that can disagree. |
| **`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` is set on the app target only, not on `AlohaUI`/`AlohaDesign`** | It caused a shipped crash (below) and then blocked correct use of `TranslationSession`. SwiftUI already makes `View.body` main-actor, so the flag bought ergonomics the platform provides anyway. View models keep an explicit `@MainActor`. |
| Alt text is generated by **Vision**, then phrased by the language model | `FoundationModels` takes no image. Vision reads the picture and the model only sees a list of detected things — which is what makes "never identify anyone" enforceable rather than hopeful. |
| On-device translation uses **`translationPresentation`** | `TranslationSession.translate` is `@concurrent` while `ViewModifier.body` is main-actor, so a session obtained there cannot legally be handed to it. Apple's presentation is the same on-device translation and handles the language-pair download. iOS and iPadOS only; the server path covers the rest. |

### Two crashes found by running the app, and their causes

Both were the same class of defect and neither was caught by the type checker.

1. **Sign-in trapped the process.** `ASWebAuthenticationSession` delivers its
   completion on a background XPC queue, but under `MainActor` default
   isolation the closure was inferred main-actor-isolated, so Swift's runtime
   isolation check trapped. Found three more instances of the same pattern by
   audit — `StreamingConnection`'s socket callbacks and two
   `MPRemoteCommandCenter` handlers — all of which would have crashed the first
   time streaming or lock-screen audio controls were used. Pinned by
   `CallbackIsolationTests`.

   A second bug sat behind it: `INFOPLIST_KEY_CFBundleURLTypes = ""` never
   registered the `alohasocial` scheme, so the session failed its dry run and
   called back immediately — which is how the crash was reached at all.

2. **The app launched with no window.** Twice, from two different causes. A
   custom `INFOPLIST_FILE` drops the generated `NSPrincipalClass`, without
   which AppKit never finishes launching. Then localized package resources
   without `defaultLocalization` produced resource bundles the app could not
   load, with the same symptom and no crash report either time.

### What a screenshot tour found that reading the code did not

The first time the app ran with data on an iOS simulator (`-AlohaMockServer`,
driven by `AlohaSocialUITests/ScreenTourTests`, which photographs every screen
into `/tmp/shots/`) it showed a different class of defect: things that compile,
pass unit tests, and are wrong on the screen.

- **The app could not be installed on iOS at all.** All three extensions relied
  on `INFOPLIST_KEY_NSExtensionPointIdentifier`, which is not a generated key;
  without an `NSExtension` dictionary the installer refused the bundle. Each
  extension now carries an explicit `Supporting/<Target>-Info.plist`.
- **Shorts drew off-screen.** The rotated-`TabView` vertical pager mis-measured
  under the safe area; every page was shifted half a screen left. Replaced with
  a paging `ScrollView` (`scrollTargetBehavior(.paging)`), with the overlay
  padded by the real safe-area insets and the navigation bar hidden.
- **Photos showed blank tiles** for text-only statuses — Mastodon ignores
  `only_media` on the home timeline. The grid filters locally as well.
- **Text read “with a  link .”** in Video rows, Shorts and notifications: three
  places still stripped tags with a regex instead of the parser. All go through
  `StatusHTMLParser.plainText` now.
- **The composer's counter wrapped one digit per line.** Eight tool icons plus
  the counter overflowed an iPhone; the icons scroll and the counter is
  `fixedSize()`.
- **Tapping a name did nothing useful** — only the avatar opened a profile;
  and your own profile offered a Follow button. Both fixed.
- **Search had no field.** `.searchable` on a pushed iOS screen rendered
  nothing; it now uses `.navigationBarDrawer(displayMode: .always)` and focuses
  on arrival.
- Toolbar symbols had no accessibility labels; a portrait video swallowed the
  row (capped at 4:5 and 300pt); “Bob and 1 others”; the notification permission
  prompt appeared on the welcome screen, and even in mock mode.

A second tour on the Mac (`SidebarTourTests`, which clicks every sidebar row)
found two more that reading never would have:

- **Nothing in the sidebar but the modes did anything.** Notifications,
  Bookmarks, Favorites, Explore, Search, Lists, Conversations and Settings were
  value-based `NavigationLink`s in a `NavigationSplitView` sidebar, which has no
  stack of its own to push onto. The sidebar now selects a `SidebarItem` — a
  mode or a destination — and the detail column shows whichever is selected.
  On iPhone, where Explore, Lists, Bookmarks, Favorites and Conversations had no
  entry point at all, they join the source menu as a “Browse” section.
- **Shorts killed the Mac app.** SwiftUI's `VideoPlayer` aborts inside
  `_AVKit_SwiftUI` on macOS 27 while building its representable's class
  metadata. `PlayerSurface` wraps `AVPlayerView` directly on the Mac and keeps
  `VideoPlayer` elsewhere; the viewer and the trim sheet go through it too.

### A third pass, driving the app rather than photographing it

Tapping, typing and posting — rather than only looking — found a different
class again (`InteractionTourTests`, plus a mock server that now accepts posts,
records favorites and boosts, and serves search, trends, lists and
conversations):

- **Replying published a top-level post.** The composer was presented with
  `.sheet(isPresented:)` and a separate `composerReplyTo`, so the sheet's body
  could be built before the reply target landed: no "Replying to", no `@handle`
  prefilled, and `in_reply_to_id` nil on the way out. The composer is now
  presented by item (`ComposerPresentation`), which cannot come apart.
- **A post you had just made did not appear.** It went to the store, but the
  timeline only picked it up on the next refresh — and then behind the "new
  posts" pill, which is exactly where you would not look for it. The session
  publishes what it posted and matching timelines insert it at the top.
- **A just-posted status was dated in the future** — "in 0s", because the
  server's `created_at` lands a fraction of a second ahead. `PostAge` reads
  "now" for anything under a minute old or dated ahead, which also covers real
  clock skew between a server and a phone.
- **Conversations showed the home timeline.** The route rendered
  `timelines/direct` — deprecated in Mastodon 3.0, so empty on newer servers —
  instead of the chat-shaped screen docs/05 §8 describes. `ConversationsView`
  now uses `/api/v1/conversations`, one row per conversation with participants,
  last message, unread dot and mark-read on open.
- **The image in the media viewer sat against the top edge**, because a
  `GeometryReader` lays its child out top-leading and `RemoteImage` never
  claimed the space it was given.
- **Explore offered a trend period picker to servers that ignore it.** Only
  Nextcloud narrows trends by period; on Mastodon the control changed
  nothing. It now appears only where it works.
- **Every row was called "ellipsis" to VoiceOver on macOS** — the combined row
  inherited the overflow menu's identifier — and the spoken label named the
  author and the age but never the post. Both fixed; a boost now says who
  boosted it.

Two things this pass proved were *not* bugs, having looked: clicking a post on
the Mac works in every part of the row (the first tour clicked a dead point and
then a back button that does not exist in a split view), and polls, cards,
mentions and hashtags all render — the fixtures simply had none until now.

The mock server also grew the routes any real server has and the app depends
on — single status, context, account, account statuses, relationships,
notifications (grouped and flat) — so the tour exercises the thread, profile
and notification screens rather than a 404 banner.

### Making it beautiful

A fourth pass, this one about how the app feels rather than whether it works.

**The app had no icon.** `AppIcon.appiconset` held a `Contents.json` and no
images at all. `tools/make-icons.sh` renders the Aloha Social mark — the
"@ stamen hibiscus" from https://github.com/AlohaSocial/Logos — with Inkscape
and writes every size the catalog asks for, plus five alternate icon sets (the
flower recoloured) registered through
`ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`.

**Nobody had a face.** Every row, notification and conversation showed an empty
grey circle wherever an avatar had not loaded. `MonogramView` draws initials on
a hue hashed from the handle (FNV-1a, so it survives a relaunch and a rename),
which is what Nextcloud does server-side. A profile with no banner gets the same
colour as a gradient instead of a grey slab.

**Nothing moved.** Favoriting now springs and throws a short burst of sparks in
the action's own colour, boosting turns its arrows a full circle, counts roll
over rather than cutting, and both tap back through the Taptic Engine. Sending a
post gives a success haptic; the first post ever made from the app is met with
confetti, once and never again.

Also: a zoom transition carries a photograph out of the grid and back into it;
media picks up a hairline, and a shadow tinted with its own average colour taken
from the blurhash DC term (no decode pass needed); link cards take a wash of the
same; a cold launch shimmers three skeleton rows instead of showing nothing; the
Photos grid sits on near-black so pictures carry the colour; News reads in serif
at reader spacing; Shorts has scrims top and bottom and a heart that bursts on a
double tap; empty states have a tinted symbol and somewhere to go; the accent
colour is a choice of six; and emoji reactions — which Nextcloud has and
Mastodon does not — have a picker and a pop.

The iPhone's top-left corner, which held nothing, now holds the reader's own
avatar as the account switcher. The Mac already had one in its sidebar.

### Still not built

- **A Mastodon Web Push relay.** The subscription, key generation and RFC 8291
  decryption are written and tested, but a Mastodon server pushes to a Web Push
  endpoint rather than to APNs, so a relay would have to exist for it to reach a
  device. This path stays dormant — **Nextcloud's own push proxy covers the case
  that matters** (§7), and it is the one the official client uses.
- **Translations.** English is complete and every string carries a translator
  comment, enforced in CI by `tools/check-localisation.py`. Adding a language is
  a pull request against the String Catalogs.
- **A notification action that opens the composer with the typed text in it.**
  The reply action now runs and reaches the right status, but the text the
  person typed at the lock screen opens the thread rather than the composer —
  a composer cannot be presented from a notification response without a view
  of ours on screen to present it from. Favorite, boost and Mute conversation
  carry out immediately.
- **The visionOS-specific behaviour of docs/09 §3, two of three.** The app
  *runs* on visionOS — the iOS target declares `xros`, and the shell picks the
  split view. `.hoverEffect(.highlight)` on the interactive rows is built: one
  modifier, `alohaRowHighlight()`, that is `hoverEffect` on visionOS and the
  view itself everywhere else. Still open are the media viewer and video player
  opening as **separate windows** so a video can be parked in space while
  reading continues, and **Shorts as a full ornamented window** rather than a
  plain one.

### Built since the last review pass, and left listed because a list that
lies about what is built is worse than no list

- **Digest batching.** Every notification held for the next digest hour arrived
  as its own alert at that hour, so four things held through the day was four
  interruptions at 08:00. It is one summary now: the count with the kinds
  listed beneath it, passive, no sound — the day's mail, not a message. The
  request's id is the digest time, so a later poll replaces what is pending
  instead of stacking a second summary, and the running totals live in its
  userInfo so the number grows through the day. Mentions still break through
  immediately. The rule that picks the hour is a pure static function with
  nineteen tests (`nextDigestHour`), and the tests found three wrong
  expectations on their first run.
- **An unread badge on Direct messages** in the iPad and Mac sidebar. The
  count is the one the messages list already holds, not a second fetch.
- **The macOS client.** docs/09 §2 had described one in detail — the sidebar
  shell, the menu bar, the shortcuts — and there was no Mac target at all: four
  app targets, and macOS missing from every one of them. The target is thin
  because the app was built as one app: `AppShell` already picks a
  `NavigationSplitView` on a regular-width window. What the entry adds is
  genuinely Mac — a menu bar whose New Post goes through the same
  `alohasocial://compose` link the quick-compose widget uses, and a window that
  opens at the width of a timeline plus a thread.
- **CI.** `docs/12` §6 describes seven jobs and there were none: no `.github`
  directory existed at all. Six now run on every push and pull request — package
  tests on macOS and again on an iOS simulator, a build matrix across all four
  app platforms, the UI tour suite, swift-format in strict mode, and a licence
  gate. The licence gate found 22 real violations on its first run, 8 of them
  `Package.swift` manifests with no SPDX header.
- **The grouped list carries the catch-up divider.** It was built for the flat
  list only, which left the default view on every server that groups
  notifications without it. The divider now sits below the group whose
  `most_recent_notification_id` is the marker's, and scrolling past it advances
  the marker to the group below.
- **Notification actions run.** Four actions were registered on the mention
  and reply categories and nothing answered them. The app is now a
  `UNUserNotificationCenterDelegate`: favorite, boost, and mute/unmute run
  immediately against the payload the notification carried — which account,
  which status — through the same `StatusActions` path the post menu uses, so
  there is no second implementation of what muting means.
- **Batch alt-text generation.** A four-picture post meant four trips through
  the same editor; the composer now offers "Describe all", sequentially, with
  progress, a stoppable run, and one bad image reported without undoing the
  ones that succeeded.
- **One error strip, one skeleton, for every list.** Twenty-one hand-rolled
  error strips and six private loading skeletons were replaced by
  `AlohaErrorStrip` and `SkeletonListRow`. Screens that used to open as a blank
  screen with a spinner floating over it now arrive as the shape of the list
  they are about to be.
- **The notification policy screen says what Drop does.** docs/05 §6 requires
  it: on Nextcloud Social `drop` behaves as `filter`, and the screen now says so
  rather than letting somebody choose Drop and later find the message held.
- **A compile break was fixed in the policy screen and in both quiet-hours
  pickers** — each left a `Binding`'s `set` closure unterminated. Three
  different files, the same typo, all shipped in this branch before it.

- **The grouped list carries the catch-up divider.** It was built for the flat
  list only, which left the default view on every server that groups
  notifications without it. The divider now sits below the group whose
  `most_recent_notification_id` is the marker's, and scrolling past it advances
  the marker to the group below.
- **Notification actions run.** Four actions were registered on the mention
  and reply categories and nothing answered them. The app is now a
  `UNUserNotificationCenterDelegate`: favorite, boost, and mute/unmute run
  immediately against the payload the notification carried — which account,
  which status — through the same `StatusActions` path the post menu uses, so
  there is no second implementation of what muting means.
- **Batch alt-text generation.** A four-picture post meant four trips through
  the same editor; the composer now offers "Describe all", sequentially, with
  progress, a stoppable run, and one bad image reported without undoing the
  ones that succeeded.
- **One error strip, one skeleton, for every list.** Twenty-one hand-rolled
  error strips and six private loading skeletons were replaced by
  `AlohaErrorStrip` and `SkeletonListRow`. Screens that used to open as a blank
  view with a spinner floating over the middle of it now arrive as the shape of
  the list they are about to be.
- **The notification policy screen says what Drop does.** docs/05 §6 requires
  it: on Nextcloud Social `drop` behaves as `filter`, and the screen now says so
  rather than letting somebody choose Drop and later find the message held.
- **A compile break was fixed in the policy screen and in both quiet-hours
  pickers** — each left a `Binding`'s `set` closure unterminated. Three
  different files, the same typo, all shipped in this branch before it.
Built since this list was written, and left here because a list that lies about
what is built is worse than no list:

- **The accessibility audit runs in CI**, over seventeen screens, in the `ui`
  job alongside the screen tours.
- **Places, starter packs, annual reports and memories** all exist —
  `PlaceView`, `StarterPacksView`, `AnnualReportView`, `MemoriesView`. The
  annual report is Mastodon's `#Wrapstodon`, which Nextcloud serves over
  the API and has no web page of its own for.


## 7. Nextcloud beneath Social

Signing in to Social yields a token from Social's own authorisation server. It
is resolved through `social_client_auth` and is **not a Nextcloud session** — so
WebDAV and the OCS APIs refuse it. Two features needed those, and both are now
unlocked by one optional step.

### Connecting

**Login Flow v2** (`POST /index.php/login/v2`, then poll the endpoint it
answers with) grants a Nextcloud **app password**. The person approves it in
their own browser, so this app never sees a password. Offered in
Settings → Nextcloud, skippable, and revoked on disconnect
(`DELETE /ocs/v2.php/core/apppassword`).

A plain Mastodon answers 404 to the first call, which the UI reports as "this
isn't a Nextcloud" rather than as a failure.

### Files browsing

`PROPFIND` with `Depth: 1` against
`/remote.php/dav/files/{loginName}/`, parsed with `XMLParser`. The browser shows
folders plus only the files this server's `supported_mime_types` would accept —
offering a `.docx` the upload will refuse is a wasted tap. Thumbnails come from
`/index.php/core/preview`, so showing a 200 MB video costs a few kilobytes.

Picking a file sends its **path** to `POST /api/v1/media/from-file`; the bytes
never touch the device. Without a connection the picker degrades to the path
field, which still works because the server resolves the path.

### Saving media into Files

The media viewer's **Save to Nextcloud** puts the attachment's original —
`url`, or `remote_url` where there is no local copy, never the preview and
never re-encoded — into `Aloha Social/Saved/`. The file is fetched to a
temporary file on the transfer session (with the account's token only for its
own server's media) and streamed up with a WebDAV `PUT`, so a long video is
never held in memory; the bar is half fetch, half upload, from each task's own
`Progress`. The folders are made with `MKCOL` as needed. A free name is found
with `HEAD` first — "photo (2).jpg", as Files itself names a copy — so a large
file is sent once, and the `PUT` carries `If-None-Match: *`, so a file that
appeared under that name meanwhile is never overwritten. Offered only where a
Nextcloud is connected.

### Drafts, synced through Files

Where a Nextcloud is connected, each account's drafts are kept in its Files as
well as on the device: one JSON file per draft, `Aloha Social/Drafts/<id>.json`,
readable and sorted so a person can open their own file. Settings → Nextcloud
has the switch, **on by default**: it only ever acts after the person has
connected their Nextcloud, which is already a choice to let this app into their
Files, and the drafts go to no server but their own. The web app and the other
clients read and write the same files, so a post started here can be finished in
the browser; what is said of another device below holds for the web too.

Sync runs when the app comes to the front (at most once a minute), in the
background refresh (at most every 15 minutes, five seconds at most), a couple
of seconds after a draft is saved or deleted, and on pull-to-refresh in Drafts.
`DraftSync` decides when; `DraftMerge` decides what, and is pure and tested.

- **Three-way.** A ledger per account (app-group defaults) records the time and
  `ETag` both sides last agreed on, draft by draft. Changed here means
  different from the ledger; changed there means the file is. A file whose
  `ETag` matches the ledger is not downloaded.
- **Newest wins** where only one side changed, or both made the same change.
- **Nothing is lost silently.** Two different changes keep both: the newer
  version keeps the draft, the older becomes a copy beside it with a fresh
  idempotency key, marked in Drafts as the older version.
- **Deletions travel as tombstones** — the same file with `deletedAt` and no
  content — applied only to a draft untouched since the last sync. An edit
  made after a deletion elsewhere brings the draft back. Tombstones are
  cleared after 60 days; a file removed by hand is put back, not taken as a
  deletion.
- **A draft open in a composer is left alone** until it closes, because the
  composer saves what it shows on closing. A write is also skipped if the
  draft changed between sync reading it and writing it.
- **The send queue stays per device.** A draft queued to send arrives on the
  other device as a plain draft, so two devices never both send it; its
  idempotency key travels, so the server would recognise a second send anyway.
- **Media.** Already-uploaded attachments travel as their `media_id`s: they are
  the account's, on its own server, and reopening the draft on the other
  device fetches them, or says they expired. Files never uploaded stay on
  their device; their number travels, and Drafts says they stayed behind.
- Account ids are per device, so a file carries none: a draft is the account's
  whose Nextcloud it is in. A file in a newer format, or one that will not
  read, is left exactly as it is.

### Backup to Nextcloud

Aloha Social can write a backup of the account — posts, follows, settings —
into the person's own Files on a schedule, and keep the newest few. The server
does the work; Settings → Nextcloud → Backup to Nextcloud shows whether it is
on, daily or weekly, the folder, the last and next backup, the last error, and
a **Back up now** button, polling every five seconds while one is running.

`GET api/v1/social/backup` answers the state, `PATCH` changes `enabled` and
`frequency` (a 422 carries the server's reason, shown as it is), and
`POST api/v1/social/backup/run` starts one and answers 202. These are the
Social app's own routes with the bearer token, not WebDAV, so no Nextcloud
connection is needed. The row asks first and **draws nothing on a 404**, which
is what a stock Mastodon and an Aloha Social from before backups answer; on
any other failure it is shown, and the screen says what went wrong.
### A call from a direct message

Where the connected Nextcloud has Talk, a direct-message conversation has
**Start a call** in its bar. After a confirmation that says the link will be
public, it creates a **public** Talk room — type 3, so fediverse people with no
account on this Nextcloud can join from the link as guests — named after
everybody in the conversation, posts the join link into the conversation as a
direct message to all of them, and then opens the call: in the Talk app through
its own `nextcloudtalk://open-conversation?server=…&user=…&withRoomToken=…`
link where it is installed (iOS and visionOS; the handler is in talk-ios'
`AppDelegate`), and otherwise the web link in the person's browser.

The OCS requests are authenticated exactly as push registration and the user
lookup are: against the Nextcloud root, the Login Flow app password as HTTP
Basic, `OCS-APIRequest: true`, `format=json`. The Social bearer token is never
sent to Talk, which would refuse it. The action appears only when
`ocs/v2.php/cloud/capabilities` lists `spreed` with `conversation-v4` (or v3),
calls are not switched off (`config.call.enabled`) and the person may create
rooms (`config.conversations.can-create`); the answer is kept an hour, a
failure five minutes. The join link is `index.php/call/<token>`, which works
whether or not the administrator has turned on pretty URLs.

### Push, through Nextcloud's proxy

Modelled on `nextcloud/ios` (`NCPushNotification.swift`) and its `NextcloudKit`
endpoints:

1. RSA-2048 key pair, kept in the Keychain beside the token under the same
   `ThisDeviceOnly` class.
2. `POST /ocs/v2.php/apps/notifications/api/v2/push` with the SHA-512 of the
   APNs token, the public key as PEM **SubjectPublicKeyInfo**, and the proxy's
   address. Answers a device identifier, a signature over it, and the server's
   public key.
3. `POST {proxy}/devices?format=json` with those and the APNs token. The proxy
   refuses a user agent that does not declare `Strict VoIP`.
4. Each push carries a `subject` encrypted to the device key. The notification
   service extension tries every account's key, and OAEP before PKCS#1 v1.5 —
   servers of different vintages pad differently, and a push that cannot be
   decrypted says nothing.

Proxy default: `https://push-notifications.nextcloud.com`, as the official
client uses.

**This is why Social announcing no Web Push does not settle the question.**
Social has none, but the Nextcloud underneath it does, and where the person has
connected it the poller drops to a ten-minute safety net rather than driving the
app. It is not trusted absolutely: a push can be dropped, so polling continues
underneath, exactly as it does under a streaming socket.

Two things a real deployment still needs, neither of which is code here: an APNs
key for the bundle id, and either the community proxy or a self-hosted one
(`customerpush.nextcloud.com` for Enterprise, as the official client's
commented-out default shows).

**The push entitlement is only in the `-Shared` entitlements** of the iOS and
Mac apps, which only the team that owns the app group signs (Release, and
Debug with the switch on). A build signed with an entitlement its profile does
not grant misbehaves at launch rather than failing cleanly, so the plain files,
which any Apple ID signs, leave it out; such a build polls, which is the
documented baseline anyway. The Mac registers and decrypts exactly like iOS,
with the notification service embedded in the Mac app. See
`Supporting/README.md`.
