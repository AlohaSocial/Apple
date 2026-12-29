# 09 — Platforms and system integrations

## 1. iOS / iPadOS

**iPhone** is the reference platform. `TabView` shell, sheet-based composer,
full-screen media viewer, all six modes.

**iPad** adds:
- `NavigationSplitView` with a persistent sidebar; sidebar collapsible.
- Full keyboard support: `⌘1`–`⌘6` for modes, `⌘N` compose, `⌘R` refresh,
  `⌘F` search, `J`/`K` to move between rows, `L` favourite, `B` boost,
  `R` reply, `↩` open, `esc` back. Every shortcut discoverable via the
  hold-⌘ overlay.
- Pointer interactions with hover effects on rows, buttons and media.
- Multiple scenes: a status, a profile, or the composer can be dragged out
  into its own window.
- Drag and drop: images and video into the composer; a status out as a URL;
  a profile out as a handle.
- Stage Manager and external display: the split view expands to three columns.

## 2. macOS

Native SwiftUI on AppKit. **Not Catalyst.**

- **Windows.** A main window per account-and-route, `⌘N` a new post (a
  compose window of its own), `⌥⌘N` a new main window, full window
  restoration. "Open in New Window" opens the thread or profile alone,
  without a sidebar, titled by its author and handle, the way Mail opens a
  message (`RouteWindow`, `WindowGroup(for: RouteWindowRequest.self)`). A
  post's media opens in a window of its own — resizable, full screen with
  ⌃⌘F, ←/→ between items, Esc closes (`MediaWindow`) — not a sheet over the
  main window.
- **An account per window.** Each main window keeps its own account in its
  scene storage; switching account in one window (sidebar, Account menu,
  ⌃⌘1–9) leaves every other window where it is. The active account is only
  the default a new window starts on, and what the widgets, Dock menu and
  menu bar extra use. A request from outside a window — the Dock menu, a
  notification, a link, a Focus, Add Account in the Settings window — is
  taken up by the main window last in front, and only by it; a thread
  window and the Mini Timeline never take one. With every main window
  closed, one opens to take it (`ShellRequests`).
  A thread or profile window carries its account in its value, so a restored
  thread is looked up on the server it came from (`WindowAccount`).
- **The menu bar.**
  - File: New Post `⌘N`, New Window `⌥⌘N`, Open Link… `⌘L` (a post's or a
    profile's address, or `@name@server`, resolved through the window's
    account).
  - View: Show Columns `⌃⌘C` (the Deck; not `⌃⌘D`, the system's Look Up),
    Show Trends `⌃⌘T`, Refresh `⌘R` (every list that can be pulled to
    refresh), Actual Size `⌘0`, Bigger `⌘+` (and `⌘=`, where "+" needs
    Shift), Smaller `⌘−` (Dynamic Type steps, `MacTextSize`), then the
    system's sidebar and toolbar items.
  - Go: Go to… `⌘K`, Back `⌘[`, Home `⇧⌘H`, the sidebar's places `⌘1–⌘9`,
    Search `⌘F` (focuses the toolbar's search field).
  - Post, acting on the selected post: Open `⌘O`, Quick Look `⌘Y`, Reply
    `⇧⌘R`, Boost `⇧⌘B`, Favourite `⇧⌘L`, Bookmark `⌘D`, Translate `⇧⌘T`,
    Copy Link `⇧⌘C`, Open in Browser `⌥⌘O`, Next/Previous Post. ⌘R stays
    Refresh, as in every reading app on the Mac, which is why Reply has ⇧.
  - Account: the accounts (`⌃⌘1–⌃⌘9`, checked for this window's), Add
    Account…, Sign Out….
  - Window: Mini Timeline `⇧⌘M` (not `⌥⌘M`, the system's Minimize All).
  - Help: Keyboard Shortcuts `⌘/`, the project on GitHub.
  In the Deck the Post menu and ⌘R act on the column that has the focus.
- **Lists of posts and the keyboard.** Every list of posts — timelines,
  Activities, threads, profiles, search results, each Deck column — has a
  selected row (`statusListNavigation`). The list takes the keyboard focus
  when its window appears. `j`/`k` and ↑/↓ move the selection, Home/End go to
  the ends, Space pages down without moving it (the next `j` carries on from
  what is on screen), `⇧Space` or `⌘Y` previews the post over the list,
  Return opens it, `l`/`f`, `b`, `r` favourite, boost and reply, `?` shows the
  shortcuts. **A click selects; a double click or Return opens** — the way
  Mail and the Finder work, and what lets the keyboard and the pointer share
  one selection, which VoiceOver and Full Keyboard Access follow. Activities'
  rows stay buttons that open on a click. The selection is drawn in the
  theme's accent rather than the system's blue, because rows are drawn in the
  theme's label colours.
- **Toolbar** with a real search field (`⌘F`), not a pushed screen; the
  screens that search themselves (Search, Discover, Messages) show their own.
- Sidebar with disclosure groups, drag-to-reorder for lists and hashtags.
- **Running without windows.** Closing the last window leaves the app running,
  in the Dock and (optional) the menu bar, so the sync engine keeps polling
  and notifications keep arriving. Push reaches the Mac the iOS way: the app
  registers with APNs, hands the token to Nextcloud's push proxy for every
  account with its Nextcloud connected, and the notification service
  extension embedded in the Mac app decrypts what arrives. Settings ▸ Login
  has Open at Login (`SMAppService.mainApp`).
- Menu bar extra (optional, off by default): unread count and a compact
  notifications popover. Its latest posts come from the cache, and are asked
  of the server at most every five minutes.
- Services menu integration: "Post to Aloha Social" for selected text and images.
- Dock badge, Dock menu (New Post, accounts), and bounce-free notifications.
- Full pointer and keyboard parity with iPad, plus right-click context menus
  everywhere a long-press exists on iOS. The post menu has a Share & Copy
  submenu (Share…, Copy Link, Copy Text, Open in Browser, Share as Image, and
  "Links in This Post" with each link to open or copy — SwiftUI does not say
  which link in a text a secondary click is on).
- Composer: `⌘V` of a copied picture or of media files copied in the Finder
  attaches them; the paperclip is Attach Files… (an open panel).
- Settings window: reopens on the pane last shown.
- Sandboxed, hardened runtime, notarised. Entitlements: outgoing network,
  user-selected files read-only, Photos (add-only), camera and microphone for
  capture, app group.

## 3. visionOS

- Main window as a `TabView`, which visionOS draws as the tab bar at the
  window's leading edge (`visionShell`): the feeds, Activities, Direct
  messages, Discover and Search. Lists, albums and the account's places are
  in the account menu and pushed on the tab in front. The window opens
  portrait, sized to the reading column (760pt).
- Media viewer and video player open as separate windows so a video can be
  parked in space while reading continues. The window opens beside the main
  one (`defaultWindowPlacement`, trailing) rather than over the feed, in the
  shape of the picture or video it starts on (`MediaWindowSizing`), and
  resizes from there.
- Shorts mode as a full ornamented window, not immersive — a vertical feed in an
  immersive space is uncomfortable and nobody asked for it.
- Hover effects on every interactive element, `.hoverEffect(.highlight)` on rows.
  Cards — link cards, video cards, photo tiles — also rise under the look
  (`alohaHoverLift`), in a shape with the card's own corners.
- Controls inside a post are at least 44pt, with a glyph and its number 60pt
  apart centre to centre (`RowTargets`): eyes aim less finely than a finger.
- Glass background materials as the platform provides; no custom translucency.
  One palette (`AlohaTheme.glassPalette`) whatever theme was chosen elsewhere,
  and no theme picker: white text at fixed strengths on the glass, the dark
  themes' tints.
- Depth where the content has it, in the media viewer: a spatial photo is shown
  in its own two eyes (`ImagePresentationComponent`, `.spatialStereo`), any
  other photo can be made into a spatial scene on the device ("3D",
  `.spatial3D`), and a spatial video plays in depth (`VideoPlayerComponent`).
  An ordinary video keeps the system player. Nothing else in the app has depth.
- SharePlay "Watch together" seats the call's spatial Personas side by side,
  facing the shared player (`SystemCoordinator`, `.sideBySide`).
- Layered app icon (`AppIcon-Vision`): sand ground, flower, @, from
  `tools/make-icons.sh`.
- No immersive spaces in 1.0.

## 4. watchOS

Companion, not a client. It never authenticates on its own; the phone hands it
the active account's token and API base over `WatchConnectivity`, and it stores
that in the watch Keychain (`…AfterFirstUnlockThisDeviceOnly`).

The `WCSession` is activated when the app is made, not by a view, and the
app handles `.backgroundTask(.watchConnectivity)`: the phone's pushes wake
it in the background, and the task returns only once nothing is pending
(bounded at fifteen seconds), so a pushed count or a new pairing lands
without the app being opened.

The watch keeps small account-scoped timeline, mention, notification and
conversation snapshots in its own protected app container. File access is
serialized on a dedicated queue, and writes run off the UI path; a generation
token invalidates network responses and pending writes when the pairing is
cleared, so a delayed result cannot restore the previous account's private data
after sign-out.
Only the newest overlapping refresh may update a list or its loading state.
`AlohaSocialWatchTests` covers these orderings.

- Home timeline (text and image thumbnails only; no video).
- Notifications list with grouped notifications collapsed to their summary.
  Seeing the list reads it: once the server's page has loaded, the
  notifications marker (`POST /api/v1/markers`) moves to its newest id —
  after reading the marker first, never backwards — and the face's unread
  count is asked again and the complications reloaded
  (`WatchNotificationMarker`). A cached list moves nothing.
- Actions: favourite, boost and bookmark on a post; follow back from a
  follow notification (the server's relationship decides whether it says
  "Follow back", "Following" or "Requested"). Each tells the wrist how it
  went: a success or failure haptic once the server has answered.
- Reply composer, the same for a reply to a post and in a conversation
  (`WatchReplyComposer`): dictation, Scribble, emoji, and quick replies — a
  row of up to 8 canned responses above the field. The words are shown, in a
  field that opens them for correcting, with **Send** and **Discard**;
  nothing goes out until Send. A failure keeps the words, with **Try
  again** under the same idempotency key, so a retry after a timeout cannot
  post twice. A quick reply fills the draft rather than sending: a stray tap
  on a moving wrist should not answer anybody. (Review rather than an
  "Undo" countdown, because a countdown sends whatever dictation heard
  unless the reader keeps watching, which a lowered arm does not.)
- Quick replies: a built-in set (`WatchQuickReplies.builtIn`) until edited
  on the phone in Settings → Posting → Apple Watch quick replies (iPhone
  only, shown where a watch may be paired). The phone sends its list in the
  application context under `quickReplies`, beside the pairing; absent means
  the built-in set, an empty list means none. The watch keeps the last list
  it received. "Use the suggested replies" on the phone goes back to the
  built-in set.
- Double Tap (`handGestureShortcut(.primaryAction)`): on a post or in a
  conversation it opens the reply field, and once there is a draft it
  sends it; on New post it posts; on a single follower it follows back.
- Direct messages: the conversations newest first, with an unread dot and
  the last message's first lines; a conversation's messages oldest first; a
  reply by the same composer, addressed to everybody in the conversation.
  Starting a conversation with somebody new is the phone's.
- New post: words only, shown before they are sent because dictation
  mishears, with a choice of Public, Unlisted or Followers only.
- Complications (`AlohaWatchWidgets`, a WidgetKit extension embedded in the
  watch app): unread notification count (`.accessoryCircular`,
  `.accessoryCorner`, `.accessoryInline`, `.accessoryRectangular`) and the
  latest mention (`.accessoryRectangular`, showing the content warning rather
  than the post where there is one). A tap on the latest mention opens it,
  or the mentions list; a tap on the unread count opens the notifications
  list (`WatchComplicationLink.notifications`), since it counts every kind.
  Unread direct messages (`.accessoryCircular`,
  `.accessoryCorner`, `.accessoryInline`, `.accessoryRectangular`): a paper
  plane and the number of conversations with something unread. A tap opens
  the direct messages list.
- The complications draw from one snapshot in the watch's app group
  (`WatchComplicationSnapshot`), kept current three ways: the watch app
  refreshes it whenever it comes to the front; the phone pushes the paired
  account's unread count with `transferCurrentComplicationUserInfo` when it
  changes, only while a complication is on the face and within the daily
  budget, with the active account's unread conversation count
  (`AppGroup.unreadConversationsKey`) riding along, sent again when only
  that count changes; and the complication's own timeline asks the server
  directly when the snapshot is older than fifteen minutes, with the token
  the watch app keeps in the shared Keychain group. The three complications
  fall due together, so their refreshes go through one
  `WatchComplicationRefreshGate`: one asking while another's refresh runs
  waits for it, and a refresh's answer — a failure included — serves for a
  minute. The app's own refresh on coming to the front is skipped while the
  snapshot is under five minutes old
  (`WatchComplicationSnapshot.appRefreshInterval`); the phone's pushed counts
  do not reset that age.
- Smart Stack: each complication's entries carry a `TimelineEntryRelevance`
  (`WatchComplicationSnapshot.relevance(for:)`), on the scale the phone's
  widgets use: unread conversations score 10 + their count, a mention under
  an hour old while something is unread 15 for the rest of that hour, and
  unread notifications 5 + their count (counts capped at 20). Nothing
  unread scores zero and lets them sink.
- No modes, no media viewer, no settings beyond notification toggles.

## 5. tvOS

Video only. Video mode and Shorts mode, nothing else.

- Sign-in by out-of-band code (see [03-auth-and-accounts.md](03-auth-and-accounts.md) §7).
  While the QR code shows, *Use a different server* goes back to the address
  field. A 401 from anywhere means the token was revoked: the app shows one
  *You're signed out* screen, and *Sign in again* forgets the account (here,
  in the app's legacy stores and on the Top Shelf) and returns to sign-in.
  Cancelling or restarting the out-of-band flow invalidates its outstanding
  discovery and token-exchange responses before they can save an account.
- Browse UI: shelves for Continue Watching, Following, Local, Global
  ("Everywhere"), Trending. Trending is `trends/statuses` narrowed to video;
  trending links are left out, since they are cards for other sites' pages,
  which the TV cannot play. Each shelf pages on (`Link` header, else
  `max_id`, `offset` for trends) as focus nears its end, and hides while
  empty. A shelf that failed says so quietly with *Try again*; when every
  shelf failed, the screen says it once. Focus-driven, with a preview that
  starts muted after 1.2 s of focus: one card at a time, stopped when focus
  leaves, and never where video autoplay is turned off in Accessibility or
  the network is in Low Data Mode.
- Full-screen player with the standard tvOS transport, subtitle and audio
  selection, and watch-position reporting.
- Shorts mode as a full-screen pager driven by swipe-up/down on the remote:
  a vertical, paging scroll view of focusable full-screen pages. Only the
  short on screen has a player, so neighbours never play at once; Play/Pause
  pauses it, select opens the full player.
- Actions limited to favourite, boost and follow: in the player's transport
  bar, and in the context menu (long press) of a card or a short. No
  composer, no text entry beyond search.
- Search via the system keyboard and dictation, backed by `/api/v2/search`
  narrowed to statuses with video. People and hashtags in the results open
  a grid of that account's or tag's videos.
- Every card, shelf, short and the Top Shelf leave out posts with sensitive
  media or a content warning (`TVVideoRules`).
- **Top Shelf** (`AlohaTopShelf`, `social.aloha.client.topshelf`): when the
  app sits in the top row, the shelf shows *Continue watching* (with each
  video's progress) and the newest videos from *Following*. The TV app writes
  what its Video tab loaded into the app group (`TopShelfSnapshot`) and asks
  the system to redraw only when that changed; the extension reads it, and
  goes to the server itself only when the snapshot is missing or older than
  half an hour, with the account the app keeps in the shared Keychain group
  (`TVAccountStore`). Posts with sensitive media or a content warning are left
  off: the shelf draws stills full size on the home screen, with no way to
  hide them. Select and Play open `alohasocial://tv/show|play/<id>?t=<s>`,
  which starts the video where it was left.

## 6. Share extension

Target: `AlohaShareExtension`, available on iOS, iPadOS and macOS.

- Accepts: plain text, URLs, images (multiple), video, and file URLs.
- Presents the real composer — the same SwiftUI view from `AlohaUI`, not a
  reduced one — with the shared content pre-attached and the account picker
  available.
- Reads accounts from the app group SwiftData store and tokens from the shared
  Keychain access group.
- Uploads through the same background `URLSession` configuration, so an upload
  started in the extension completes even after the extension is gone; the
  host app picks up the completion via
  `application(_:handleEventsForBackgroundURLSession:)`.
- A share made while offline writes a `DraftRecord` with `queuedForSend = true`
  and tells the person so.
- Memory budget is tight: the extension must not build the full model container
  with every relationship warm. It uses a dedicated lightweight fetch path.
- One target builds for both. On the Mac it keeps its iOS id,
  `social.aloha.client.share` (the Mac app shares the iOS app's id), and is
  embedded in `AlohaSocialMac`, sandboxed with outgoing network, the app group and the
  Keychain group (`AlohaShareExtensionMac.entitlements`). Only the hosting
  controller differs; the Mac's share sheet owns its window's toolbar, so the
  composer draws Cancel and Post itself there (`composerHost`).
- Shared media goes up in the first type a server stores (JPEG, PNG, HEIC, GIF,
  WebP; MPEG-4 or QuickTime for video). An image offered only as something
  else — a Mac's TIFF — is handed to the composer as it is, typed by its
  bytes, and the uploader converts it for the account's server: to HEIC, or
  to JPEG only for a server without HEIC (docs/07 §4).

## 7. App Intents and Shortcuts

Target: `AlohaIntents`.

| Intent | Parameters | Behaviour |
|---|---|---|
| `PostStatusIntent` | text, visibility, media, account | Posts directly, or opens the composer when `requestValueDialog` is needed. Donatable. |
| `OpenTimelineIntent` | mode, source | Opens the app on that timeline. |
| `SearchIntent` | query, type | Opens search results. |
| `LatestMentionsIntent` | count, account | Returns mentions as an entity list, usable in Shortcuts, and Siri reads the first three aloud with their authors ("Read my mentions"). |
| `PostLastPhotoIntent` | caption, visibility, account | "Post my last photo" (iPhone, iPad, Vision Pro): the newest picture in the library, with the caption, after a confirmation naming the account. Goes the composer's way: no location, HEIC kept, spatial kept. |
| `LatestPostsFromPersonIntent` | person | "What's new from <person>?": their latest posts, the first three read aloud. The people Siri knows are the ones the account follows, refreshed with the Spotlight index (`updateAppShortcutParameters`). |
| `ReplyToLatestMentionIntent` | text, account | "Reply to my latest mention": Siri reads the newest mention (its content warning instead, where it has one), asks for the reply, reads it back with the account and posts only after a confirmation. Addressed and restricted as a lock-screen reply is (`NotificationResponder.replyDraft`); the idempotency key is `PostStatusIntent`'s, with the post replied to as part of what is posted, so a retry is the same reply. |
| `ReadMessagesIntent` | count, account | "Read my messages": the newest unread direct conversations, newest first, each read as its last sender and text, without opening the app. Returns the messages as posts. Nothing is marked read. |
| `FavouriteStatusIntent` | status entity | For automations. |
| `NextShortIntent` | — | Opens Shorts mode. |

- `AppEntity` conformances for `AccountEntity`, `StatusEntity`, `TimelineEntity`
  with `DisplayRepresentation` and `EntityQuery`, so Shortcuts can browse them.
- `AppShortcutsProvider` with phrases for the most useful: "Post to Aloha
  Social", "Show my Aloha mentions" / "Read my mentions in Aloha Social",
  "Reply to my latest mention in Aloha Social", "Read my messages in Aloha
  Social", "Search Aloha Social", "Open Aloha Shorts", "Post my last photo to
  Aloha Social" and "What's new from <person> in Aloha Social".
- Every intent that reads or writes as the account requires an unlocked
  device (`authenticationPolicy`).
- Assistant schemas (`@AppIntent(schema:)`): none adopted. The SDK's messages
  domain has sending, drafting and marking read, but nothing that returns
  messages to read out, and a public reply in a thread is not a `sendMessage`.
- **On-screen awareness**: the Handoff activity of a thread (and the thread
  reader and a video) carries `appEntityIdentifier` for its `PostEntity`, and
  a profile's for its `PersonEntity`, so Siri and Apple Intelligence know
  which post or person is on screen (`Continuity.entityIdentifier`). A
  profile opened by handle has no id yet and is left untagged.
- Intents are donated on use so Spotlight and Siri suggestions learn them.
- Controls (Control Center, the Lock Screen, the Action button), each an
  `alohasocial://` link handed over by `ControlLink`, so none needs the app
  group: New post (`compose`), New story (`story`), Messages
  (`conversations`), Scheduled posts (`scheduled`), Search (`search`) and
  Story camera (`story?camera=1`), which opens the story composer with the
  full-screen system camera already up for a picture or a video. The
  composer's own canvas is a live viewfinder too, but it takes stills only.

## 8. Widgets

Target: `AlohaWidgets`. All widgets but Quick compose are configurable via
`AppIntent` configuration (account, and for Latest posts the feed and list).

Six widgets, the ones a social app is looked at for. The gallery once had
seventeen; the people, poll, scheduled-post, requests, reports, weekly-stats,
creator-dashboard, trends and "On this day" widgets were removed with their
code and the snapshot sections that fed them. A placed widget of a removed
kind disappears.

| Widget (kind) | Families |
|---|---|
| Latest posts (`LatestPosts`) | `systemSmall`, `systemMedium`, `systemLarge`, `systemExtraLarge` (iPad/Mac) |
| Unread notifications (`Unread`) | `systemSmall`, `accessoryCircular`, `accessoryRectangular`, `accessoryInline` |
| Mentions (`Mentions`) | `systemMedium`, `systemLarge` |
| Direct messages (`DirectMessages`) | `systemSmall`, `accessoryCircular`, `accessoryRectangular`, `accessoryInline`: the unread count and who sent them; `systemMedium`, `systemLarge`: the newest conversations as rows |
| Photo frame (`PhotoFrame`; Home, a hashtag, a person or a list) | `systemSmall`, `systemMedium`, `systemLarge`, `systemExtraLarge` |
| Quick compose (`QuickCompose`) | `systemSmall` (deep-links into the composer) |

Direct messages was two widgets, a count and a list (`Conversations`), that
read the same snapshot and opened the same screen; the family now says which
is wanted, and the count's kind was kept so Lock Screens that had it keep it.

Controls: New post, New story, Story camera, Messages, Scheduled posts,
Search (§7).

- Timelines are built from the SwiftData store in the app group, never from the
  network inside the widget extension.
- **Favourite from the widget**: post and mention rows carry a heart that runs
  an intent in the extension. It reads the token from the shared Keychain
  group, favourites on the server, and records the tap in the shared defaults
  (`WidgetFavourites`) so the row redraws filled before the next sync.
- **Snapshot widgets**: direct messages and photos are server queries too,
  as are the scheduled posts and the account's own poll that the countdown
  Live Activities read (§9). The app writes one snapshot per account
  (`WidgetSnapshotWriter` into `WidgetSnapshotStore`) when it becomes active,
  at most every ten minutes, and in what is left of a background refresh.
  Each section is fetched on its own and keeps its last answer when its
  request fails. Pictures are shrunk once by the app; none comes from behind
  a content warning. A pending refresh rechecks that its account still exists
  before writing, so removing an account cannot recreate its private snapshot.
  A snapshot written by an older build decodes with its
  retired sections ignored, and what "On this day" left in the folder is
  deleted on the next write or sign-out.
- **What the widgets want**: a widget's configuration lives in the extension,
  so each provider records the account and photo sources it shows in the
  shared defaults (`WidgetWants`), and the writer fetches those. A want not
  renewed for three days belonged to a removed widget and is dropped.
- **Account links**: a snapshot widget opens its screen as
  `alohasocial://<screen>/<account UUID>`, so a tap switches to the account the
  widget shows.
- **Smart Stack**: entries carry a `TimelineEntryRelevance` — high while
  something is unread and for two hours after a mention arrives, and zero
  when there is nothing.
- **Bookmark from the widget**: post and mention rows carry a bookmark beside
  the heart, recorded in `WidgetBookmarks` the same way.
- Reload triggered from the app's background refresh and after any post.
- Images come from the shared disk cache; a widget never downloads.
- Lock Screen and StandBy variants use the accessory families with the
  vibrant rendering mode handled explicitly.
- macOS widgets in Notification Centre and on the desktop: the same extension
  target builds for the Mac (bundle id `social.aloha.client.widgets`, the same
  as on iOS) and is embedded in `AlohaSocialMac`. The Lock Screen
  accessory families are iPhone-only and left out there.

## 9. Live Activities

`ActivityKit`, iOS and iPadOS. Both activities also declare the small
supplemental family (`.supplementalActivityFamilies([.small])`), so a paired
Apple Watch shows them in its Smart Stack with a layout of its own: a
two-word title, the bar or the countdown large enough to read at a glance,
and one line of the post. The watch layout has no Cancel; a tap there opens
the activity on the watch.

- **Media upload**: shown for any upload over 5 MB or any video. Per-file
  progress, total progress, cancel action, and a completion state that persists
  8 seconds. Dynamic Island compact, minimal and expanded presentations.
- **Countdowns to the account's own poll closing and its next scheduled post
  going out** (`EventLiveActivity`, `EventActivityAttributes`): started while
  the app is in front, when either happens within the next 60 minutes, for
  the active account. They read the widget snapshot that the app has just
  refreshed. Where that snapshot is missing or older than 15 minutes (for
  example, a build without the app group), the app asks the server for the
  scheduled posts and its own recent posts. The Lock Screen and the Dynamic
  Island (compact, minimal, expanded) show the poll's question or the post's
  text, and a countdown drawn with `Text(timerInterval:)`. It runs by itself,
  so nothing pushes an update. After its server fallback, the app verifies that
  the same account is still active before starting a countdown, so a response
  from a removed or switched account cannot start a stale activity.
  - Each activity is stale at its moment, so it says the poll closed or the
    post went out instead of freezing at 0:00. While the app runs, a timer
    ends it. Otherwise the next activation or background refresh ends it,
    with five minutes left on the Lock Screen.
  - A countdown whose post was rescheduled or deleted ends at the next
    activation.
  - A tap opens the poll's post, or the scheduled posts list.
  - Settings → Notifications → Live Activities has an off switch. The switch
    is disabled, with an explanation, when the system has Live Activities
    turned off for the app.
- Nothing else gets a Live Activity. They are for work in progress and
  moments that are about to happen, not for content.

## 10. Deep links and universal links

Custom scheme `alohasocial://`:

```
alohasocial://oauth-callback?code=…&state=…
alohasocial://timeline/{mode}/{source}
alohasocial://status/{accountID}/{statusID}
alohasocial://profile/{accountID}/{handle}
alohasocial://tag/{name}
alohasocial://compose?text=…&visibility=…&in_reply_to=…
alohasocial://search?q=…
```

Universal links: the app associates with **nothing by default** — it cannot
claim other people's domains. Instead:

- A fediverse URL tapped in a post or a link card is resolved through
  `GET /api/v2/search?q={url}&resolve=true` on the **active account's**
  server, so a remote post opens with the reading account's relationship
  state and action buttons that work. This is the single most valuable link
  behaviour in a fediverse client and it is the default
  (`FediverseLinkResolver`).
  - **Which links.** Only those shaped like a post or profile
    (`RouteResolver.isFediverseCandidate`): `/@user`, `/@user/{id}`,
    `/@user@host`, `/users/{name}[/statuses/{id}]`, Pleroma's `/notice/` and
    `/objects/`, Misskey's `/notes/`, Pixelfed's `/p/{user}/{id}`,
    PeerTube's `/w/` and `/videos/watch/`, with Nextcloud Social's
    `/index.php/apps/social` or `/apps/social` prefix ignored. HTTPS only;
    never a file (`.pdf`, `.jpg`, `.html`, …) and never the big sites that
    borrow the shapes (YouTube, Medium, Instagram and the like). Everything
    else goes straight to the browser, without a request.
  - **Which answer.** A result is taken only when its `url` or `uri` is the
    link, when it is the account a `/@user@host` path spells, or when it is
    the single thing the server returned and does not itself contain the
    link — a server that falls back to full-text search must not open a post
    that merely *mentions* the address.
  - **How long.** Four seconds, raced in the app rather than left to the
    request's idle timeout. Meanwhile a capsule at the top says "Opening in
    Aloha Social…" with **Open in browser** beside it; VoiceOver hears
    "Opening link".
  - **Fallback.** Nothing found, an error or the timeout: the link opens in
    the browser, as any web link does (`LinkOpening`).
  - **Cache.** Answers are kept per account for as long as the app runs, "not
    found" included, so a second tap opens at once; failures are not kept. A
    lookup is dropped if the account is switched while it runs.
- A fediverse URL handed in from elsewhere (share sheet, "Open in…", pasted)
  should take the same path; no such entry point hands web URLs to the shell
  yet, so this is still to do.
- In-app links to `@handle@host` and `#tag` route internally, resolved against
  the status's `mentions`/`tags` arrays first and `/api/v2/search` second. A
  link marked `class="hashtag"` is a hashtag even when it is also marked
  `mention` — which is how Mastodon writes every hashtag.
- An "Open in Aloha Social" Safari extension is out of scope for 1.0.

`RouteResolver` is the one place any of this is parsed. Every entry point —
scheme, universal link, Handoff, Spotlight, intent, notification — produces a
`Route` and goes through it.

## 11. Handoff

- `NSUserActivity` per route with `isEligibleForHandoff`,
  `isEligibleForSearch` and `isEligibleForPrediction`.
- Activity types: `…​.viewingTimeline`, `…​.viewingStatus`, `…​.viewingProfile`,
  `…​.composing`.
- A post's or a profile's activity names its App Entity
  (`appEntityIdentifier`, §7), which is how Siri knows what is on screen.
- The composing activity carries the draft text, so a post started on a phone
  continues on a Mac. Media is **not** handed off (it may not exist on the other
  device); the activity says so.
- Continuation resolves through `RouteResolver` and falls back gracefully when
  the target account is not signed in on the receiving device.

## 12. Spotlight

- `CoreSpotlight` indexing of: signed-in accounts, followed accounts,
  bookmarked statuses, and saved searches. **Not** the general timeline —
  indexing a stranger's posts onto the device's search index is not something
  anybody consented to.
- Index updates on bookmark, on follow, and during the maintenance background
  task.
- Index entries are deleted when the account is removed, immediately and
  completely.
- `CSSearchableItemAttributeSet` with thumbnail, title, content description, and
  the `alohasocial://` URL as `relatedUniqueIdentifier`.
