# iOS quality pass

The current priority is to finish and verify iPhone and iPad, with native iPad
sidebar/navigation and bounded loading buffers. Mac design work is deferred. Photos should open in an Instagram-style post feed. The overall
interface should use native Liquid Glass controls without crowding the content.
Changes are pushed to draft PR #8 from `SchBenedikt:codex/liquid-glass-quality`.

## Evidence recorded on 12 October 2026

| Area | Current evidence | Remaining checks |
| --- | --- | --- |
| Introduction | Standard and accessibility-size UI flows passed; vector logo visually inspected | Terms navigation and heading contrast passed on the smaller phone; the Welcome Continue control still requires audit diagnosis. Dark appearance remains open |
| Photos | Default feed, feed/grid switching and opening media passed; screenshot inspected | Multi-image gestures, loading failures, large text and dark appearance |
| Composer | Publishing, reply prefilling and additional-actions menu passed | Card creation, media/polls/scheduling, cancellation and accessibility |
| Account navigation | Account switching and search passed | Disabled active feed, sign-out, expired credentials and deep links |
| Feed preferences | UI choice passed; persisted settings survive a fresh database container | Changes through Settings and account-specific navigation |
| Themes | Theme test runner exited unexpectedly; no completed result bundle | Complete light/dark sheet checks and contrast audits |
| Other screens | Earlier navigation checks cover the main tabs and Settings | Notifications, conversations, profile/thread, safety and error states |
| iPhone sizes | Recent interaction checks used iPhone 18 Pro | iPhone 17e audit in progress; first-run contrast failures recorded. Landscape and large text remain open |
| iPad | Native sidebar and deep-content tour passed; Black/Warm Light feed canvas checked in portrait and landscape on iPad Pro 13-inch | Resizing, smaller iPads and large text remain open |
| Packages | 100 UI-package tests passed after the buffering, navigation and network-recovery changes; all eight suites passed in the earlier baseline | Re-run relevant suites when source changes require it |

A build, an empty test suite, and a test-runner restart do not prove that a
screen works. Runtime tests and screenshots must be evaluated against the
actual navigation and visible controls, including new menu locations. Mock
accounts use an in-memory store; persistence is verified separately against a
file-backed store instead of inferred from a mock app relaunch.

## Current loading and navigation improvements

- Timeline and photo views request another page while eight posts remain.
- Photo views use the existing bounded image prefetcher.
- End-of-history responses stop repeated older-page requests; a remaining
  server cursor is preserved when client-side filtering yields an empty page.
- Thread details paint cached posts before fetching fresh context and counts.
- iPad sidebar width is configured on the sidebar column. Compose controls
  are attached to navigation destinations so pushed profiles keep the action.

Buffered paging is also integration-tested with delayed responses: overlapping
near-end events issue one request, and a successful retry clears the offline
state while failed requests retain cached posts.

## iPad canvas and navigation repair (2026-10-13)

The theme now wraps a separate shell view before that shell reads its palette.
Previously the shell read the default Warm Light palette while the feed read the
selected dark palette, leaving bright gutters around a dark scrolling surface.
Reader columns also paint their surrounding canvas from the inherited palette.

The iPad home feed fills the detail column, with adaptive row insets limiting
reading width (680 points since 2026-11-18, see below). Other reading surfaces
use the same column on iPad, Mac and Vision. The split detail uses a compact native
navigation title and the existing system sidebar, search and toolbar controls.

Validation: iPad Pro 13-inch simulator build and deep-content tour; a screenshot
luminance regression checks the home feed margin in Black and Warm Light in
portrait and landscape. The theme-tour helper now returns through the iPad
sidebar instead of accidentally toggling it while remaining in Settings.

## Native adaptive iPad navigation (2026-10-13)

The iPad shell now uses the system sidebar-adaptable TabView. Collapsing the
sidebar reveals the native top tab bar, including the system Search tab.
Library and account destinations use native TabSections; the Account section
starts collapsed. Narrow iPad windows retain this adaptive shell instead of
switching to the separate iPhone navigation.

The account control is a system Menu with a checked account Picker. Its iPad
menu contains profile, settings, switching and adding accounts; other account
screens live in the sidebar. The custom expanding drawer and its selected-row
painting have been removed. Account controls remain available on pushed iPad
detail screens as well as in the sidebar bottom bar.

Each iPad tab owns its navigation path. Platform and tab boundaries erase their
concrete view types so the root does not embed every navigation tree. Home rows
use the 680-point reading column; Discover media grids use the full detail pane. People and
tag lists use native grouped lists, a system section picker and native search.
Settings, lists and safety screens retain a bounded reading canvas.

Submitting search ends its expanded presentation while preserving the query
and results, allowing navigation back to the feed. The loading/welcome logo
breathes gently without delaying launch; Reduce Motion renders a static mark.

Validated: native sidebar/top-tab transition and the bottom-left account switch
on iPad Pro 13-inch; Black/Warm Light canvas in portrait and landscape; iPhone
17e account switching and navigation to Discover and lists; iPad deep navigation
through profile, publishing, search, settings and the photo viewer; 100 UI package tests.
Smaller iPads, window resizing and large text remain open runtime checks.

## The opened post, and where glass belongs (2026-11-04)

An opened post now reads like the post screens a reader already uses (X,
Threads, Instagram): the name and handle at the top, the words and media at
reading size, then one line saying the exact moment, what it was written with
and how far it got, a hairline, and one row of five evenly spread actions
(reply, boost, favourite, bookmark, share) with each count beside its glyph
(**12** replies, **40** boosts, **128** favourites). Tapping a glyph acts on
the post; tapping its number opens the people behind it. The post's own menu
sits at the end of the provenance line, so translate, report, edit and delete
are reachable where they were missing. Nothing is drawn twice.

What changed, and why:

- The raised card and the accent rail around the opened post are gone. A card
  with a painted edge reads as a selected row; an opened post is the screen.
- The two glass pills ("12 favourites", "40 boosts") are gone. They repeated
  the counts the action row had already shown, and they sat between a glass
  navigation bar and the content: glass inside glass.
- The actions moved out of the row's text column, where they were squeezed to
  footnote size beside the avatar, into the full width underneath at tap-target
  size, centred, with their counts. The timeline keeps its compact row.
- A thread follows the store while it is open: favouriting or boosting the
  post being read updates its counts, its glyphs and the same post in the
  replies around it at once, instead of only after the screen was loaded
  again.
- The relative age left the header; the exact moment is stated once,
  underneath.
- The numbers sit beside their glyphs, not on a line of their own under
  them. A separate "**1** reply · **1** favourite · **1** boost" line was a
  second place to look for the same fact, twenty points below the controls it
  described, and at the accessibility text sizes it wrapped into a stack that
  read as three unrelated sentences. Counts nobody can act on from here —
  quotes, views on the reader's own post, a federated video's dislikes — stay
  on the provenance line, where they describe the post rather than being
  something to do to it.
- A count is its own control: the glyph performs the action, the number opens
  the sheet of who favourited or boosted. It is the one number on the screen
  that was always asking to be tapped.
- A thread draws no accent rule beside the reader's own posts. The rule sits
  outside the row's inset, so an opened post and each of its replies by the
  same author grew a blue stripe against the screen's edge that looked like a
  selection that had gone wrong. Timelines keep it.

The rule this settles, and the rest of the app now follows it:

- **Glass is for controls that float over content** — the media viewer, the
  short player, the photo viewer. Those keep `.alohaGlassButtonStyle()`.
- **Everything inside content — sheets, lists, forms, error strips, empty
  states — uses the system's standard button styles** (`.bordered`,
  `.borderedProminent`). A sheet is already a layer of material; a glass button
  inside it is the nesting the platform warns about.
- **A control is custom only where the system cannot do it**: the favourite and
  boost celebrations (spring, sparks, symbol effects), the Large Content Viewer
  on fixed-size glyphs, and the thread's inline reply indentation. Everything
  else is a system control.

## Smooth reading, iPad and iPhone Duo (2026-11-18)

- **Rows keep their height.** Rich text is parsed per page, off the main
  actor, before the rows are committed; a row looks its parse up
  synchronously and draws its final text on its first layout. The one-frame
  regex fallback (paragraphs run together) that made rows grow as they
  appeared, and a list scrolled upwards jump, is gone for everything under
  8 KB of HTML. The VoiceOver label no longer needs a task and an actor hop
  per row. Translating a post redraws only that post, and a timeline refresh
  re-evaluates only the rows whose post changed (`StatusRow: Equatable`).
- **Reading column: 680 points.** Timeline rows, threads, profiles and every
  `readerColumn` surface are at most 680 points wide (avatar included), centred,
  on iPad, Mac and Vision — about seventy characters of body text a line. It
  was 820 on iPad, 960 for the iPad's home rows and 760 on Vision. Media sits
  in the same column. Phones and compact windows are unchanged.
- **Detail column from 1000 points.** A post or profile opens beside the list
  in windows from 1000 points wide (was 1100), so a 13-inch iPad upright
  (1032) gets the column: 420 for the post, about 610 for the list with the
  sidebar folded away. An 11-inch upright (834) and an unfolded iPhone Duo stay
  below it and push.
- **Sidebar.** The feeds, Activities, Direct messages, Discover and Search stay
  in view; the ten account and library places are one collapsed **More**
  section. Nothing was removed and each can still be pinned to the tab bar.
- **Reply bar in threads** on iPhone and iPad, as the Mac had: see
  docs/05 §4.
- **Folding an iPhone Duo keeps the feeds.** The shell swap no longer goes
  through `AnyView`, and the feeds' models live in the window's shell
  (`FeedModels`), so a feed rebuilt by the swap has its pages and returns to
  the post that was at the top; Shorts keeps its scope and current short, and
  a short or video player resumes from where it was (`PlaybackHandover`).

Validated: AlohaUI and AlohaHTML package tests (`SmoothReadingTests`,
`ShellLayoutTests`, the rich-text cache suite); iOS Simulator, visionOS and
macOS builds; on an iPad Pro 13-inch (M5) simulator `ReadingTourTests` (reply
bar sends and expands, detail column upright, the folded sidebar),
`DetailColumnTests` and `SidebarTourTests.testEverySidebarRowOpensItsScreen`.
The iPhone Duo simulator's displays (outer 1398 × 2034, inner 2007 × 2853
pixels, both 3x) can be captured from the command line, but the app cannot be
moved between them there — powering a display on or off does not fold the
device — so the fold itself is covered by the model-level tests, not by a
recorded fold.

## Premium polish pass (2026-12-26)

A second look at the iPhone and iPad screens against `-AlohaMockServer`, in
light and dark, after the motion-token and press-feedback work. Every screen
was examined in the simulator before the changes and again after them.

What changed, and why:

- **The opened post shows its actions again.** The provenance line under the
  post wrapped its facts in a custom flow layout, which inside a list row
  measured taller than the row and pushed the five-action strip (reply, boost,
  favourite, bookmark, share, with their counts) below the reply bar — a
  368-point-tall footer with only the date visible. `PostDetailFooter` now lays
  the facts out with `ViewThatFits` (one line, or a short stack at large text)
  and draws a read-only count as an explicit glyph-and-words pair; a `Label`
  with an inflected string had collapsed to the icon alone. The strip is at tap
  size and its glyph and number buttons no longer overlap (26+4+40 = 70 points
  in a 70–74 point cell).
- **Your own posts** are marked by a short accent capsule beside the avatar
  instead of a full-height rule on the screen's edge that looked like the
  scroll indicator.
- **Hints** (`AlohaHint`) are a quiet accent wash with a small glyph, footnote
  copy and a 44-point dismiss target, instead of a second grey banner card at
  the top of Photos and Activities.
- **The search screen** no longer shows a \"Recent\" heading with Clear over an
  empty block; the heading appears only when there is history.
- **Pinned posts on a profile** show their picture with the words laid over a
  soft foot (sensitive pictures stay out under the reading policy); a text-only
  pin is a card that hugs its words. The shelf is no longer empty grey boxes.
- **Activities** draw the post a notification is about beside a quiet rule
  inside one surface instead of a second card inside the card.
- **Tactile undo**: taking a like, boost or bookmark back plays `Senses.Cue
  .unlike`, a soft release clearly quieter than the action it undoes. A post
  going out uses the success notification; a bookmark uses a rigid detent.
- **The composer's tool row** is neutral label-coloured glyphs with the shared
  press look, so only Post wears the accent.
- **Read-only counts under a row** (dislikes on a video, quotes, views) are
  quiet capsules rather than a bare glyph and digit.
- **Design tokens**: `AlohaElevation` (none, card, raised, floating with
  `alohaShadow`), plus `tapTargetMin`, `hairline` and three icon sizes on
  `AlohaMetrics`; tested in `ElevationTests`. Raw ease curves on the spoiler,
  caption, profile tab, timeline refresh and hint dismissal moved to
  `AlohaMotion` tokens.

Checked: iOS Simulator build; `swift test` in AlohaDesign (38 tests, including
the new elevation suite) and AlohaUI (710 tests in 141 suites); the iPhone
screen tour (`ScreenTourTests`, 10 tests) and its captures of the home feed,
thread, composer, search, profile, Activities and Photos; home feed on
iPad Pro 11-inch (M5) in light and dark and on iPhone 17e (skeleton rows were
seen while the dark launch settled; the loaded dark feed was captured again).
The macOS app target builds with the same shared code.

Not verifiable here: how the new haptics feel in the hand (simulators do not
play them), the Mac, visionOS, tvOS and watchOS layouts, and Increase
Contrast or Reduce Transparency on a device. The Mac and other platform
targets still need their own runtime pass.
