# 05 — Core UI

## 1. Structure

The feeds — My Feed, Photos, Videos, Shorts — and one shared chrome, laid out
the way Nextcloud Social's web sidebar is: the feeds, then **Activities**, then
**Direct messages**, then **Discover**. (News and Audio stay in the model but
are not offered until they have a screen worth showing.)

Every feed but Shorts carries the timeline scopes in its title menu, the web
app's switcher: **My Feed · For you · Local · Global**. For you is Nextcloud
Social's ranking (`/api/v1/timelines/interests`, narrowed with `media` and
`only_short` on Photos, Videos and Shorts) and is offered only there. Shorts
has the same four scopes as a switch along its top.

**iPhone** — `TabView` with a bottom bar: one tab per feed, then Activities.
Every feed and Activities fit in five tabs. Direct messages are a toolbar
button on the feeds, beside Search, with the unread count on it; compose is the
toolbar's `+`. When that button overflows in a compact layout, the account menu
(the avatar) also offers Direct messages under Inbox. It holds Discover, Lists,
Collections, My profile and the account places as well.

**iPad** — a native, glass `NavigationSplitView`: two columns for browsing,
three when a post or profile is open. Its system sidebar supplies the search,
selection and collapse controls; the account chooser appears once in its
navigation bar. **Mac and Vision Pro** also use `NavigationSplitView`.

**iPhone Duo** is an iPhone, in the same iOS target. Folded it has the iPhone's
tab bar; unfolded, its inner screen is regular in both size classes and it
gets the iPad's shell. The shell is chosen by size class rather than by device
(`ShellLayout`), and folding or unfolding carries the selected place and its
pushed screens across — a place with no tab of its own is pushed onto the feed.
What the feeds hold survives the swap too: their models are kept by the
window's shell, per timeline, for the account on show (`FeedModels`, the eight
most recently used), not by the feed screens, so a feed built again over its
model has its pages loaded and scrolls back to the post that was at the top of
the screen (`TimelineModel.readingAnchorID`, kept for every feed, not only
Home). Shorts keeps its scope and the short on screen; a short or a video
player rebuilt within thirty seconds starts where the last one was, playing
only if it was playing (`PlaybackHandover`). A large iPhone on its side is
regular wide but compact tall, and keeps the tab bar.

- *Sidebar*: the feeds, Activities, Direct messages and Discover, always in
  view. The rest — My profile, Bookmarks, Favorites, Lists, Collections, Follow
  requests, Blocking, Archived posts, Statistics, Settings — is folded into one
  **More** section on iPad, closed until opened; every row in it can still be
  pinned to the tab bar. Search stays at the top, as on the web. iPad uses the
  system sidebar's native search and selection; its account chooser is in the
  sidebar navigation bar. Mac keeps its account card at the sidebar's foot.
  (Feed subscriptions were removed: the server dropped them in 0.26.95.)
- *Account menu*: My profile, Follow requests, Favorites, Bookmarks, Archived
  posts, Statistics, Blocking, Settings, and the other accounts to switch to.
  For you's own settings — what the server has learned, and the learning
  switches — are in Settings → Feeds → Reading, as the web app's Settings →
  Reading.
  What For you learns from reading — how long a post stays on screen,
  which are scrolled past, which are opened — is collected and sent
  (`POST /api/v1/interests/signals`) only while the server says it learns
  from this reader: `reading:learn` in `/api/v1/preferences`, or
  `settings.active` of `/api/v1/interests` on a server without it, and off
  when neither answers. Turning learning off or pausing it stops collection
  at once and drops what was not sent; a 403 or 404 from the signals route
  does the same until the account's state is next refreshed. The first time
  For you is opened while learning is on, it shows what is learned from,
  with Got it and Turn off, and the answer is kept on the server
  (`noticeAcknowledged`) so the web does not ask again.
- *Content*: the selected timeline.
- *Detail*: the selected status's thread, or a profile, or a media viewer.

**Mac** additionally: multiple windows (`⌘N` for a new window on the current
route, `⌘⌥N` for a new compose window), a full menu bar, and every navigation
action available as a keyboard shortcut.

Navigation state is a `Codable` `Route` enum per column, which gives state
restoration, Handoff and deep-linking for free.

## 2. Visual identity

Aloha Social has its own look. It is not an Ice Cubes clone.

### Direction

Warm, high-contrast, content-forward. The chrome recedes; media and text do not
compete with it. The iOS/macOS 27 material system is used as intended — floating,
translucent controls layered over content that scrolls beneath them, with the
concentric corner radii the platform provides rather than hand-picked numbers.
No custom blur stacks, no reimplemented navigation bars.
What still floats over content without being a system bar wears the same
glass rather than a material the app drew: the "N new posts" pill (glass
tinted with the server's colour), the Audio mini player where the tab bar has
no accessory to hold it (a glass capsule in a `safeAreaBar`), the Mac
composer's suggestion strip, and the player's error card over a video.
Rows and cards inside the content stay solid — glass is for the layer above
it. Reduce Transparency is the system's to apply to all of it.

### Colour

- Semantic roles only in view code: `Aloha.background`, `.surface`,
  `.surfaceRaised`, `.separator`, `.label`, `.secondaryLabel`, `.tertiaryLabel`,
  `.accent`, `.accentMuted`, `.destructive`, `.boost`, `.favourite`,
  `.bookmark`, `.mention`, `.hashtag`.
- Every role defined for light and dark, and for increased-contrast variants of
  both. Asset catalog colour sets with all four appearances; never a literal
  colour in a view.
- The accent is the server's (see *The accent colour* below), with a warm
  coral as the fallback; boost is green, favorite is amber,
  bookmark is violet — kept distinct at the smallest size a badge is drawn and
  distinguishable under the common colour-vision deficiencies, verified by the
  contrast test in [12-conventions-quality.md](12-conventions-quality.md) §5.
- **Themes**: a small set of built-in themes (System, Warm Light, Warm Dark,
  High Contrast Light, High Contrast Dark, Dim, Black). There is no
  user-chosen accent. Themes change colour roles only, never layout or type
  scale.

### Typography

- System font throughout, with a rounded design for numerals and counts and a
  serif option for status body text as a reading preference.
- Type scale bound to Dynamic Type at every size, including the accessibility
  sizes. No fixed point sizes anywhere.
- User-adjustable body-text size offset (−2…+4 steps) and line spacing, applied
  on top of Dynamic Type.

### Motion

Every animation respects `accessibilityReduceMotion`, which replaces slides and
scales with cross-fades and disables the Shorts auto-advance animation. Haptics
follow the app's own Vibrate switch only: Reduce Motion is about what moves on
screen, and the system does not tie haptics to it either.

**The motion tokens.** Durations, curves and springs live in `AlohaMotion`
(AlohaDesign), not in the views: `press`/`snap`/`heart`/`settle`/`lift`/`page`/
`zoom` for springs, `instant`…`celebration` for durations, and
`pressScale`/`pressOpacity` for the press every borderless button shares
(`.alohaPress`, `.alohaPressTight`). A view names the feel it wants; it does
not invent a spring. Haptic cues are `Senses.Cue` — favorite (`.like`),
its undo (`.unlike`), boost, bookmark (`.save`), selection (`.select`), post, message, failure — each mapped to the
platform's own generator, and each fired only for the moment it names. Taking
a favorite, boost or bookmark back is `.unlike`: a soft release, clearly quieter
than the action that turned it on. A post going out is the one clear success
notification; a bookmark settles with a crisp, rigid detent; a failure is an
error notification.

**The action signatures.** Favoriting bounces the heart and throws a ring and
a fan of small hearts; boosting turns the arrows once round; bookmarking
throws sparks — each in the action's colour, landing with the tick and tap
`Senses` plays for the same action. A double-tap favorite in Photos and Shorts
throws the same hearts around its big heart, and taps once, through `Senses`,
rather than with a second haptic of its own. The burst is mounted only while it
plays (`CelebrationBurst`) — an idle row carries none of it, so the timeline's
scroll cost is unchanged — and under Reduce Motion nothing moves: the glyph
fills and takes its tint, which is the whole answer.

### The accent colour

**The server's, not a preference.** Read from Nextcloud's own `theming`
capability — `GET /ocs/v2.php/cloud/capabilities` at the Nextcloud root, which
is public and which the Social API does not duplicate. An administrator who has
themed their Nextcloud has already chosen the colour their people know that
server by; asking again in here gets two answers to one question.

A plain Mastodon, and a Nextcloud with the Theming app off, leave the app's own
warm accent in place.

The colour is taken as an intention rather than used raw. Nextcloud publishes
the primary darkened for a light background and lightened for a dark one, and
the app picks the right one per scheme — then checks it against *its* ground,
which is not the one Nextcloud computed against, and walks the lightness until
it reaches 4.5:1. The hue and saturation are held, because those are what make
it their colour. Nextcloud's own default blue needs this: it is 4.0:1 on the
app's light ground. A colour that still cannot be rescued is declined and the
app's accent stays, because an unreadable accent is worse than one that is not
quite theirs.

`onAccent` follows the same rule, measured against the *adjusted* colour, and
prefers the server's `color-text` only where that passes too. Boost green,
favorite amber and bookmark violet never move: they carry meaning.

### Depth

- **Elevation** (`AlohaElevation`, AlohaDesign): four steps — none, card,
  raised, floating — each with its own radius, y-offset and low shadow alpha
  (`alohaShadow`). Most of the interface is flat on purpose; the shadow is only
  for a toast, a lifted card or a floating pill, and the few layers agree.
- **Metrics**: `AlohaMetrics` carries the shared rhythm (4-point spacing,
  corner radii 8/14/22), the minimum touch target (`tapTargetMin`, 44), a
  hairline (0.5) and three symbol sizes (16/20/24) beside the density and type
  settings.
- **Hints** (`AlohaHint`) are a quiet wash of the accent, not a grey card: a
  small accent glyph, a footnote title and message, a 44-point dismiss target
  with a 24-point glyph, and a swipe away. They sit in the flow, not over it.

The **app icon** is still a choice (`AlohaIconVariant`), because an icon is
about finding the app on a crowded Home Screen rather than about the server.
The icon's colour never feeds into the accent. Settings → Appearance offers
the primary icon, **Midnight** (its dark appearance, always), **Coral** (the
colours inside out), five colourways of the flower — Ocean, Forest, Grape,
Rose, Slate — and **Mono**, graphite and paper. Every one is recoloured from
the one source drawing by `tools/make-icons.sh`, carries its own dark and
tinted appearances, and is listed once, in `ALOHA_ALTERNATE_APP_ICONS` in
`Supporting/Aloha.xcconfig`. iOS and iPadOS only: the Mac has no alternate
app icons. There are no seasonal icons; a recolour is all the script can
make well, and a seasonal mark needs drawing.

## 3. Timeline

The most-used screen. It must be fast and it must never lie about ordering.

### The row

```
┌───────────────────────────────────────────────┐
│ ⟳ Boosted by Alice                            │  ← context line, only when present
│ ┌──┐  Display Name  @handle@host  ·  2h  ···  │
│ │AV│  ┌─────────────────────────────────────┐ │
│ └──┘  │ Content warning: election talk      │ │  ← only when spoiler_text
│       ├─────────────────────────────────────┤ │
│       │ Body text, parsed rich text, with   │ │
│       │ mentions and #hashtags routed       │ │
│       │ in-app and custom emoji inline.     │ │
│       └─────────────────────────────────────┘ │
│       ┌─────────────────────────────────────┐ │
│       │        media / poll / card          │ │
│       └─────────────────────────────────────┘ │
│       ↩ 3     ⟳ 12     ★ 40     🔖     ···    │
└───────────────────────────────────────────────┘
```

Rules:

- **The context line** carries boost attribution, reply attribution ("Replying
  to @bob"), pin markers, and filter warnings. One line, never two.
- **Handles show the host** when it differs from the reading account's host.
- **Content warnings collapse the body and the media**, both, and the
  disclosure state is per-status and remembered for the session only.
- **Sensitive media** obeys the account's `reading:expand:media` preference:
  `show_all` renders it, `default` blurs it with the blurhash and one tap
  reveals, `hide_all` does not draw it at all and requires opening the status.
- **Counts** are hidden when zero, and the whole action row is a single
  accessibility element group with per-action actions.
- **Long-press** on a row opens a context menu with every action including
  Share, Copy Link, Open in Browser, Translate, Report, Mute Conversation, and
  (own posts) Edit, Delete, Delete & Redraft, Pin.
- **Share as image** (in the same menu) draws the post as a card with
  `ImageRenderer` — the author and avatar, the words, the first picture or the
  poll with its results, framed in the server's colour, with a QR code
  (Core Image) that opens the post's URL — previews it, and hands it to the
  share sheet as a PNG. Text behind a content warning and a sensitive picture
  stay out of it unless the reader opened them, in the timeline
  (`RevealedContent`, session memory only) or in the sheet itself.
- **Swipe actions** are configurable: leading pair and trailing pair, each
  chosen from reply / boost / favorite / bookmark / share / none.
- **Your own posts** carry a short accent capsule beside the avatar, as tall
  as four fifths of it (`StatusRow`). It used to run the full height of the row
  at the screen's left edge, where it read as the scroll indicator; the short
  mark says "this is yours" without looking like chrome.
- **Read-only counts** (a federated video's dislikes, quotes, views on your
  own post) sit under the actions as quiet raised capsules (`StatusMetric`),
  never as bare glyphs that read like another button.

### Performance requirements

- `List` with `.id`-stable rows, no `ForEach` over recomputed arrays.
- Rich text parsed off the main actor and cached by content; a row draws its
  final text on its first layout and never changes height afterwards. Each
  page is parsed as it arrives, in the model, before its rows are handed to
  the list (`RichTextCache.warm`, in parallel slices for a cached launch page);
  the row looks its parse up synchronously (`RichTextCache.immediateEntry`, a
  lock rather than an actor). A post that arrived some other way is parsed in
  place if its HTML is under 8 KB — well under a millisecond — and only a
  larger one shows plain text until its parse lands. The VoiceOver label
  reads the same entry, with no task per row.
- A row redraws only when its own post changes: `StatusRow` compares as
  equal when it would draw the same thing, ignoring its action closure, and
  the timeline uses `.equatable()`. A translation is observed per post, so
  translating one post redraws that post alone.
- Images requested at the exact target size; blurhash placeholder painted
  immediately; no layout shift when the real image arrives (aspect ratio comes
  from `meta.original.aspect`, or from the blurhash's own dimensions, or a
  4:3 default).
- Prefetch the next 10 rows' media; cancel on scroll direction change.
- Target: 120 Hz sustained on ProMotion devices, no frame over 8 ms.

### Loading and refresh

- Paints from cache instantly. Refresh is implicit on appear (if older than
  60 s) and explicit on pull.
- New content arriving above the current scroll position **never moves it**.
  Instead a floating "N new posts" pill appears; tapping it scrolls to top and
  inserts. This is a hard requirement.
- "Load more" gap rows as described in [04-data-model.md](04-data-model.md) §3,
  filled from whichever side the reader is on.
- **Coming back after an absence:** a Home refresh asks for 40 posts. When more
  than that arrived, a gap opens above the post the reader last saw; on launch
  and on every return from the background the timeline fills it from below,
  up to 3 pages, so scrolling up from where they left off is continuous. What
  this adds waits behind the "N new posts" pill like the rest.
- Infinite scroll pages on `next` from the `Link` header, triggered 10 rows from
  the end, one request in flight at a time. Every paged feed (timeline, Photos,
  Video, Shorts, Audio, profile tabs) also ends in a footer that asks for the
  next page when it scrolls into view and shows a "Load more posts" button while
  there may be more. Without it, a page that client-side filtering emptied added
  no row, and nothing ever asked for the page after it.
- **Loading vs. empty:** skeleton rows show until the first fetch has come back;
  the empty state ("Nothing here yet", "No photos yet", …) shows only after a
  fetch has finished with nothing in it, never while the first one is still
  under way, and not over an error or the offline strip.
- **Remember position across launches** per timeline, restored only if the
  cached entry is still present.

### Keyboard

On **macOS** the timeline takes the web app's keys, with the web app's guard:
they fire only while the list itself has keyboard focus, so a letter typed into
a search field or the composer is a letter.

macOS only, because `.focusable()` is what delivers the keys, and on iOS it also
makes the whole list a single focusable, activatable element — enough to change
hit-testing and to put a container in the accessibility tree that VoiceOver must
then be driven through. The `⌘` shortcuts work everywhere.

`J`/`K` move a focus ring through the posts and scroll it into view; `L` or `F`
favorites the one in focus, `B` boosts it, `R` replies, `O` or `Return` opens it;
`?` shows the list of them. `⌘N`, `⌘F` and `⌘⏎` work anywhere. The list is
generated from one table, so a shortcut cannot be documented without existing or
exist undocumented.

## 4. Thread view

- Fetches `/api/v1/statuses/{id}/context` and renders ancestors above, the
  focused status enlarged in the middle, and descendants below as an indented
  tree.
- **Reply bar.** On iPhone, iPad and Mac a field is pinned to the foot of the
  thread (above the keyboard), answering the opened post. Short replies are
  sent from it directly, by the composer's rules (`QuickReply`): everyone the
  post mentions is addressed, the reply is never less private than the post or
  the reader's default, a content warning is carried over, and the count —
  shown in the last fifty characters — includes the mentions and the warning,
  so nothing over the server's limit is sent. The expand button opens the full
  composer with the words as they would have been sent; empty, the composer
  prefills the mentions itself. A retry of the same words reuses its
  idempotency key.
- The focused status scrolls to a stable position on open, with ancestors
  already laid out above it — no jump.
- Indentation is capped at 5 levels with a thread line; deeper replies collapse
  behind "Show N more replies".
- Edit history (`/history`) is available from the status's menu when
  `edited_at` is non-nil, shown as a diff between versions.
- Favorited-by / boosted-by / quotes / reactions lists are pushed views.
- **A photo post's thread is tinted by its picture**, the way Music tints its
  player around album art: a still wash of the photograph's main colours
  across the top of the page, settling into the theme's ground. The colours
  come only from what the app already holds — the image cache on disk, or the
  post's blurhash — never from a download (`PhotoColours`, off the main
  actor, remembered per picture). The wash keeps the hue and gives up
  strength until the faintest label still reads at 4.5:1 and body text at
  7:1 (`PhotoTint`). It is not drawn under Reduce Transparency, Increase
  Contrast or the high-contrast themes, nor for a picture behind a content
  warning or a sensitive one the reading policy covers: its colours would be
  a glimpse of it.
- **Read as article.** Where the conversation holds a thread its author wrote
  to themselves — the same author answering their own post at least three
  times in a row — the opened post offers "Read all N posts as an article".
  It unrolls that run into one scrolling page (`ThreadReaderView`): the
  author's posts in order, their pictures, polls and link cards in place,
  content warnings still closed, and everybody else's replies left out, with
  "Read the replies" at the end leading back. The run is worked out from the
  context the thread already fetched (`SelfThread`), from the top of the
  opened post's own run or from the conversation's first post, whichever is
  longer; where the author answered one post twice, the earlier answer
  carries the thread on. A timeline post that answers its own author offers
  the same from its menu. The thread's *first* post carries nothing that says
  the author went on, and finding out would be a context request per row, so
  it is not marked on the timeline.

## 5. Profile

- Header image, avatar, display name with custom emoji, handle, bot badge,
  join date, fields table with verified-link checkmarks, note (rich text),
  follower/following/post counts, and the relationship state.
- Relationship controls: Follow / Unfollow / Cancel request, a **bell** for
  post notifications, a **hide boosts** switch (Nextcloud honours
  `reblogs` on `POST /accounts/{id}/follow` and enforces it in the timeline
  query, not by filtering a page), Add to list, Mention, Direct message,
  Block, Mute (with duration and "also mute notifications"), Report, Block
  domain, Add note.
- Tabs, in the web app's order: Posts · Photos · Videos · Tagged (Nextcloud
  Social) · Collections (where the server has them).
- Own profile additionally: Edit profile (`PATCH /accounts/update_credentials`
  — name, avatar, header, note, fields, bot, locked, discoverable, and
  `source[privacy]`). **A Nextcloud with an external identity backend (LDAP,
  SAML) answers 422 for name and avatar**; the UI must show that as "Your
  server manages your name and picture" rather than as a failure.

## 6. Notifications

- Prefers `GET /api/v2/notifications` (grouped) where
  `capabilities.groupedNotifications`; falls back to v1.
- Groups render as one row: "Alice, Bob and 34 others favorited your post",
  with a stacked avatar row. Tapping the count opens
  `/api/v2/notifications/{group_key}/accounts`.
- Mentions never group. Polls, edits and moderation decisions never group.
- Filter chips across the top, in the web app's order: All · Mentions ·
  Favorites · Boosts · Follows · Polls · Edits.
- Unread count from `/api/v2/notifications/unread_count` (groups, not rows) or
  the v1 route, both capped at 99 by the server.
- The read marker is `POST /api/v1/markers` with `notifications[last_read_id]`.
  **Markers never move backwards** — the server enforces it and so must the
  client, so two devices do not un-read each other.
- **Notification policy** (`/api/v2/notifications/policy`, v1 fallback): a
  settings screen with the five decisions (`for_not_following`,
  `for_not_followers`, `for_new_accounts`, `for_private_mentions`,
  `for_limited_accounts`), each `accept` / `filter` / `drop`. Note that on
  Nextcloud **`drop` behaves as `filter`** — the UI says so in a footnote
  rather than pretending otherwise. The policy screen is reachable from both
  Settings → Notifications and the Notifications screen; when there are
  pending filtered requests, their count is shown next to the policy link.
- **Requests inbox** (`/api/v1/notifications/requests`): one row per held
  sender with their count and latest post, with Accept / Dismiss, and bulk
  accept/dismiss for a screenful. Unknown senders must be easy to clear.
- **Conversation mute** — on mention and reply notifications, a context menu
  action and a push-notification action to mute (or unmute) the conversation.
  The post menu reads "Unmute conversation" when the conversation is already
  muted.
- **"Show numbers" switch** (Settings → Notifications) — **off by default**,
  like Aloha Social's own `show_counts`. Off, it hides reply/boost/
  favorite counts on posts, follower/following/post counts on profiles and
  in the Mac hover card, the "and N others" tail of grouped notifications,
  short view counts, and the follower figures in the year-in-review. Poll
  results, unread counts and character limits stay.

## 7. Search and Explore

One screen, segmented.

- **Search** — `/api/v2/search` with `type` narrowing, `resolve=true` when the
  query looks like a URL or a handle. Results in three sections: Accounts,
  Hashtags, Posts. Recent searches stored locally and clearable.
  `/api/v1/accounts/search` is used for the composer's `@` autocomplete, since
  no other route substitutes for it.
- **Explore** — Trending hashtags (`/trends/tags`, with the period selector the
  server supports: `1h`, `12h`, `1d`, `3d`, `10d`), trending posts
  (`/trends/statuses`), trending links (`/trends/links`), suggested accounts
  (`/api/v2/suggestions`, dismissible via `DELETE /suggestions/{id}`), and the
  directory (`/api/v1/directory`).
  Note Nextcloud's `Tag.history` carries a single bucket and
  `accounts` is always `0` — the UI must not draw a sparkline from one point or
  claim a participant count. Show uses only.
- **Other servers' directories** (`/api/v1/directories`, `/directories/search`)
  appear as an extra section where the capability is present.
- **The directory** — this instance's own, the accounts here that opted in,
  ordered by most recently active or most recently joined. Nobody appears
  without opting in, and the footer says so.
- **The follow constellation.** The same walk the suggestion list uses
  (`/api/v1/follow_graph`), drawn instead of listed: you in the middle,
  everybody the walk found on rings around you, each star sized by how many of
  your follows follow them. Tapping one opens who it came through and a Follow
  button. Laid out deterministically — golden-angle placement rather than a
  physics simulation — because the same graph has to draw the same way twice, or
  dragging it becomes a way of losing somebody you had just spotted. Capped at
  24 stars, past which the rings overlap into a smudge. A per-device switch, off
  by default: the list answers "who should I follow", the constellation answers
  "who is around me", and the web app offers both for that reason.

### Messages

A new message opens on **mutual follows** (`/api/v1.1/direct/compose/mutuals`)
rather than an empty search field: most messages go to somebody already
followed, and making a person search for them first is a step that answers its
own question. Search is still there underneath, and the section simply does not
appear on a server without the route.

A conversation can be deleted and the whole list marked read. Deleting takes the
conversation off the list and leaves the messages alone on both sides — a later
message brings it back — which the row says, because "delete" reads stronger
than what it does.

Conversation pages follow the server's `Link` cursor and deduplicate IDs both
within a page and across pages. A read marker changes the local unread dot and
badge only after the server confirms it; a failed request leaves both intact.
Thread context responses are generation-checked so a late load cannot replace
newer content, and a streamed edit is not overwritten by an older context copy.
New direct replies are appended only when their parent is already in that thread.

## 8. Lists, hashtags, bookmarks, favorites, conversations

- **Lists**: CRUD, membership management, per-list `replies_policy` and
  `exclusive` where supported. A list's timeline is
  `/api/v1/timelines/list/{id}` and accepts the same media filters, so a
  "Photos from this list" view is free.
- **Followed hashtags**: `/api/v1/followed_tags`, with follow/unfollow from any
  hashtag chip. Note hashtags normalise to lowercase, no `#`, ≤127 characters —
  `#NextCloud` and `nextcloud` are one tag. Something that normalises to nothing
  is a 422, which the UI reports as "That isn't a hashtag".
- **Tag groups**: a local-only feature — several hashtags viewed as one
  timeline, merged client-side from parallel requests, deduplicated by status
  id, ordered by `created_at`.
- **Bookmarks** and **Favorites**: plain timelines.
- **Conversations** (`/api/v1/conversations`): a chat-shaped view of direct
  messages, one row per conversation with the last message and unread state;
  opening it shows the thread and a reply field pre-filled with the
  participants and visibility locked to direct. Mark read via
  `POST /conversations/{id}/read`. Where the connected Nextcloud has Talk,
  the thread's bar offers **Start a call**: a public Talk room whose link is
  posted into the conversation ([14-open-questions.md](14-open-questions.md) §7).

## 9. Settings

Grouped, searchable (on platforms with settings search).

On iPhone, iPad and Vision Pro, Settings opens with the accounts and seven
rows — **Your account, Appearance, Feeds, Posting, Notifications, Content,
About** — each a page of the sections below that belong together
(`SettingsGroup`). The Mac's Settings window lists the same sections down its
sidebar, grouped the same way and in the same order, so a setting is in the
same place on every device. A search on the root shows every section it finds,
in place, whichever page it lives on.

- **Accounts** — list, add, reorder, sign out, per-account settings.
- **Appearance** — theme, app icon, text size offset, line spacing, serif body,
  avatar shape (circle/rounded square), compact/comfortable/spacious density,
  show/hide counts, hide the app badge.
- **Modes** — which modes appear, in what order, on which platforms.
- **Timeline** — default timeline on launch, restore position, show boosts,
  show replies, swipe actions, tap-to-open behaviour, "N new posts" pill on/off.
- **Media** — autoplay video (on by default, and on every network — there is no
  Wi-Fi-only state; see [06-media-modes.md](06-media-modes.md) §4), loop shorts, start muted,
  sensitive-media policy (writes `PUT /api/v1/preferences` where supported,
  otherwise local-only), image quality on cellular, download quality.
- **Composer** — default visibility, default language, default sensitive,
  always show content-warning field, confirm before posting, thread numbering.
- **Notifications** — per-type local notification toggles, polling frequency,
  quiet hours, the server-side policy screen, the requests inbox.
- **Intelligence** — the on-device AI toggles. See
  [10-ai-features.md](10-ai-features.md).
- **Filters** — v2 filter management: a filter is a title, the contexts it
  applies in, warn or hide, an optional expiry and the words that match. **v2
  only**: a filter of three words is three ids in v1 and one in v2, and an
  editor that mixed the two would delete the wrong row. Keywords are edited in
  place with Rails' `keywords_attributes[n][…]`, which is the shape both
  Mastodon and Nextcloud take; a removed one is sent with `_destroy`
  rather than left out, because the server leaves what it is not told about
  alone. Saving refreshes the local store too, so a new filter takes effect over
  cached content immediately.
- **Sound & touch** — a tick on a like, a breath of air when a post goes out
  (the composer, a quick reply, or the offline queue draining), a chime when a
  direct message arrives while the app is in front, and a tap in the hand — on
  the Mac, the system's named sounds and the Force Touch trackpad. Device-local,
  never sent to the server. Sound is off until it is turned on; touch answers
  to its own switch only. With sounds on, a foreground direct-message alert
  leaves its sound to the app's chime, so it does not ring twice.
- **Moderation** — the moderator's screens, where the account is an
  administrator of the Nextcloud. See
  [11-safety-privacy-appstore.md](11-safety-privacy-appstore.md) §7.
- **Privacy & Safety** — blocked accounts, muted accounts, blocked domains,
  data & storage, clear cache.
- **Your year** — the annual report, under Your account. Mastodon's
  `#Wrapstodon` over `/api/v1/annual_reports`, told as a full-screen story:
  the year and its archetype in a sentence, the posts written and the busiest
  month, a month-by-month chart, the hashtags, and the posts that travelled
  furthest — one card each, and only for what the year actually holds
  (`AnnualReportStory`). Cards advance by themselves behind a progress bar; a
  tap on the leading third goes back and anywhere else forward, a horizontal
  swipe pages, and a resting finger pauses. Every gesture is also a button
  along the bottom (back, pause, share, forward) and a VoiceOver action. Under
  Reduce Motion or with VoiceOver running nothing advances on its own and the
  cards cross-fade; paging by hand works the same. Each card shares as a
  picture drawn with `ImageRenderer` from the same view, at story proportions
  and the default text size. Follower figures follow "Show numbers". Nextcloud
  serves this and its own web client has no page for it, so the app is the
  first place it can be read. `generate` is still called before reading — this
  server answers instantly with nothing to do, and a server that does need it
  will act on it.
- **About** — version, licences, source link, the keyboard shortcuts, the
  server's privacy policy and terms (`/instance/privacy_policy`,
  `/instance/terms_of_service`, both of which 404 where the administrator has
  published none — the row is then hidden, not shown broken), and **About this
  server**: the weekly activity series, the instances it has heard of, and the
  servers it refuses where the administrator publishes that list
  (`/instance/activity`, `/instance/peers`, `/instance/domain_blocks`). Each of
  the three can legitimately answer with nothing, so each section hides itself
  rather than showing a broken row.

## 10. Empty, error and offline states

Every list has three non-default states and each is designed, not a spinner:

- **Empty** — an illustration-free, one-line explanation and, where possible, a
  primary action ("Follow some people", "Find your first server"). Shown only
  once a load has *finished* with nothing. Before the first fetch is back the
  list shows skeleton rows (`TimelineModel.hasCompletedFirstLoad`).
- **Error** — what failed, in plain language, with Retry. Never a status code
  alone. A 422's message is shown verbatim after a lead-in.
- **Offline** — cached content plus a persistent inline strip, not a blocking
  overlay. Actions taken offline queue and say so.

## 11. First launch

Before any account, the window is the sign-in screen: one field, one
Continue, then the server's own web login (docs/03 §8). Under it, small and
muted, "What's a server?" explains, and "Don't have an account yet?" opens a
short sheet: find a server in the Aloha Directory first, a list inside the
app (docs/03 §9), or a Mastodon server (joinmastodon.org/servers). Continuing is also
the agreement to the community rules (docs/11 §1.5), and every feed the
server supports starts on. There are no intro pages, terms sheet or feed
choice in front of it.

**The introduction tour.** Settings → About → Show the introduction runs two
pages, each saying one thing that makes the app different and is true on
every server, with a small mockup that can be played with (`WelcomeView`):

1. **A calmer client for the social web.** The logo, and the feeds — posts,
   photos and videos, each in a feed made for it. The mockup's tab bar is
   `FeedMode.offered`, so it cannot show more feeds than the app offers.
2. **Calm and private by design.** Sensitive media covered until tapped,
   counts that appear only when switched on (off by default), no ads, no
   tracking, nothing collected (docs/11 §3). The mockup's two switches work.

Rules the tour keeps:

- **Done** is on every page; Back and Continue are at the bottom, and a
  horizontal swipe does the same.
- **Nothing that depends on the server.** 24-hour shorts, For you, News and any other
  capability-gated feature are not promised.
- **No claim the defaults contradict.** The copy is checked against the
  settings' defaults (`AccountSettings`) and the offered feeds.
- **Accessible.** Titles are headings; text reflows at every Dynamic Type size
  and the pages scroll rather than truncate; Reduce Motion turns the page
  transition into a cut; every control in a mockup is a labelled button or
  switch.

**Getting started.** A new account lands on an empty Home. Once per account,
when it follows two people or fewer (`verify_credentials`'s
`following_count`), Home opens a short flow over itself (`GettingStartedView`,
`Route.gettingStarted`). Each step is left out where the server cannot take
it, so a plain Mastodon gets what it can do and no dead ends:

1. **What are you into?** Trending hashtags as chips that follow and unfollow
   the tag (`/api/v1/trends/tags`, `/api/v1/tags/:name/follow`).
2. **People to follow.** The server's suggestions (`/api/v2/suggestions`) as
   follow rows (`FollowableAccountRow`, with the follow settling as everywhere
   else), and on Aloha Social its starter packs, each opening the pack's own
   screen.
3. **Bring your people.** On Aloha Social only: the move-in tools
   (`MigrationView` — another account, Instagram) and, where Bluesky is set
   up, its follow-from.

A server with none of these gets one page pointing at Discover. **Skip** is a
small button in the bar on every step; Back, "Step n of m" and Continue/Done
sit at the foot. Shown, finished, skipped, or found not needed (the account
already follows people), the decision is remembered per account and Home stops
asking; a failed request decides nothing. The empty Home keeps a quiet "Get
started" link under "Find people to follow". The mock's seeded accounts are
marked as decided; `-AlohaMockFirstRun` leaves it open and makes the mock's
account follow nobody.

## 12. Break reminder

After a long stretch of use without a break, a calm full-screen notice
suggests one: **Time for a break?** — "You have been scrolling for N minutes.
Maybe stretch, look away from the screen for a moment, or come back later." —
and one button, **Keep scrolling**. The same feature, with the same rules and
words, is in the server's web client, Android and the desktop app.

- **The length is the person's own choice.** Settings → Content → **Break
  reminder** (the Content pane in the Mac's Settings window): Off, 15, 30, 45
  minutes, 1 hour, 1.5 hours, 2 hours. A value set elsewhere that is none of
  these shows as one more "N minutes" choice rather than being snapped. The
  footer: "Suggest a break after this long without one. You can always
  dismiss it and keep scrolling." It is per account
  (`AccountSettings.breakReminderMinutes`, default **30**, `0` off).
- **Where it is kept.** On Aloha Social it is the reader's preference on the
  server (`wellbeing:break_reminder_minutes` in `/api/v1/preferences`, written
  with `PATCH /api/v1/social/break_reminder`, docs/02 §2), read on every
  `refreshServerState` — launch, account switch, the usual refresh — so it is
  the same on every device. A change shows at once and is put back, with a
  short line under the picker, if the server refuses. Anywhere else, or on an
  Aloha Social from before the setting (404), it stays on the device.
- **A change applies at once.** The count keeps its time: a lower limit
  already passed puts the reminder up, a higher one not yet reached takes it
  down and counts on, and Off takes it down. Switching account uses that
  account's choice.
- **What counts** is time with a window in front (iOS, iPadOS, visionOS:
  the scene active; macOS: the app active) and a signed-in account showing.
  Time in the background does not count, and **ten minutes or more away** in
  one go is a break: the count starts again from zero. While the reminder
  shows, the count is paused; **Keep scrolling** starts a fresh one. A break
  taken with the reminder still up closes it.
- **Survives relaunch.** The seconds counted and the last moment of use are
  kept in the app's own `UserDefaults` (`aloha.breakReminder.seconds`,
  `aloha.breakReminder.lastActive`), written every 30 s while counting, so
  quitting and reopening within ten minutes carries on.
- **Never in the way of work.** Only a main window in front puts it up
  (`BreakReminderHost`), never during sign-in or the introduction, and never
  over a sheet: with a composer, a sign-in or any other sheet open it waits
  until that closes, so no draft is lost. On the Mac the composer is a
  window of its own, and the reminder is a sheet on the main window when
  that is the key window.
- **Calm and accessible.** A leaf, no red, no warning sign, no sound, no
  haptics and nothing while the app is in the background. On iPhone, iPad and
  Vision it is a cover that fades in rather than sliding up. The title is a
  heading; VoiceOver reads the title, the text, then the button; text scales
  with Dynamic Type and scrolls at the largest sizes; Reduce Motion leaves
  only the fade. Return, Escape and VoiceOver's escape gesture keep
  scrolling.
- The timing is `BreakReminderClock` (pure, tested with a clock moved by
  hand) inside `BreakReminder`, one per process on `AppEnvironment`. In DEBUG,
  `-AlohaBreakReminderMinutes <n>` overrides the chosen value, and the mock
  server (`-AlohaMockServer`) has no reminder unless that asks for one, so the
  UI tours are not interrupted.
