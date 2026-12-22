# Spotify Desktop Client — Layout & Interaction Build Spec (for a SwiftUI re-implementation)

Scope: reproduce **layout, density, and interaction patterns** only. No Spotify logo, no Circular font, no copied icons/assets. Use SF Symbols / own icons and the system font (SF Pro) or your own typeface.

## 0. Provenance and confidence — read first

The research environment's web-search tool returned HTTP 402 (billing), so search-engine discovery was **not possible**. Only directly fetched pages were used. Every item below is tagged:

- **[V]** verified in a fetched primary or community source (URLs in §14).
- **[M]** from the author's prior knowledge of the client, not re-verified in this session. Treat the number as ±2–4 px / ±10%.
- **[D]** design recommendation for the SwiftUI port, not a Spotify fact.

Fetched sources:
- S1 Spotify keyboard shortcuts: https://support.spotify.com/us/article/keyboard-shortcuts/
- S2 Spicetify **Dribbblish** theme CSS: https://raw.githubusercontent.com/spicetify/spicetify-themes/master/Dribbblish/user.css
- S3 Spicetify **Sleek** theme CSS: https://raw.githubusercontent.com/spicetify/spicetify-themes/master/Sleek/user.css
- S4 Spicetify **Bloom** theme CSS: https://raw.githubusercontent.com/nimsandu/spicetify-bloom/main/src/user.css
- S5 Spotify Your Library support page: https://support.spotify.com/us/article/your-library/
- S6 Spicetify docs: https://spicetify.app/docs/development/spicetify-creator/the-basics

Not reachable (404): spotify.design article URLs I guessed, newsroom 2023 library post. Anything that would normally come from those is **[M]**.

Because themes override Spotify's CSS, S2–S4 give **element names, DOM structure, and grid areas** reliably, but their pixel values are often *theme overrides*, not Spotify defaults. I note where that applies.

---

## 1. Shell

### 1.1 Structure [V]
Spotify's root is a CSS grid, `.Root__top-container`, with named areas (S2):

```
"left-sidebar  main-view        right-sidebar"
"left-sidebar  now-playing-bar  now-playing-bar"   (default: bar spans full width at the bottom)
```
Newer builds add a global-nav row (S2, `.global-nav`):
```
"top-banner  top-banner  top-banner"
"global-nav  global-nav  global-nav"
"left-sidebar main-view right-sidebar"
"now-playing-bar now-playing-bar now-playing-bar"
```
Rows: `auto auto 1fr auto`. So: **top bar (global nav) is a full-width row above the panels**; the library, main view, and right sidebar are three columns; the now-playing bar is a full-width bottom row.

### 1.2 Look [M unless noted]
- Window canvas: pure/near-black `#000000`. Panels float on it as rounded cards.
- Panel fill: `#121212` (main view and library). Right sidebar same `#121212`.
- Panel corner radius: **8 px** [M]. (Theme overrides: Dribbblish 10 px S2, Bloom 12 px S4.)
- Gap between panels and window edge: **8 px** [M]. Dribbblish exposes this as `--main-gap: 10px` [V, theme default].
- Now-playing bar height: **~72 px content / 90 px incl. padding in older builds** (Dribbblish `--bar-height: 90px` [V]; Bloom `5.625rem` = 90 px [V]). Current client ≈ 72–80 px plus 8 px margins [M].
- Cover art in the bar: 56 px square, radius 4 px [M]; Dribbblish overrides to 40 px.
- Scrollbars: overlay, thin; Dribbblish 10 px, Bloom 4–6 px [V theme]. Real client ≈ 12 px, thumb appears on hover [M].

### 1.3 Panel widths [M]
| Panel | Default | Min | Max | Behaviour |
|---|---|---|---|---|
| Your Library (expanded) | ~280–420 px, user-dragged | 280 | ~ 40–50% window / 420 | Drag handle on the right edge; snaps |
| Your Library (collapsed) | 72 px (icon-only) | — | — | Dribbblish `.left-sidebar-collapsed .Root__nav-bar {width: 72px}` and `--left-sidebar-width: 72` [V] |
| Main view | flex | ~ 372 | — | Content reflows its card columns |
| Right sidebar (Now Playing / Queue / Connect / Friend) | 280–420 | 280 | 420 | Opens/closes via bar buttons; one right panel visible at a time |

Library also has an "expand" (wider) toggle that enlarges it to take most of the window (grid of large items); collapse toggles to 72 px. Library toggle shortcut: `Alt+Shift+L`; Now Playing view toggle: `Alt+Shift+R` [V S1].

### 1.4 Z-order / chrome [V]
- macOS: traffic lights sit on the black canvas row; bloom adds 80 px start padding for them (`spotify__os--is-macos .main-topBar-container {padding-inline-start: 80px}`) [V S4].
- Top bar is a drag region (`-webkit-app-region: drag`), controls are no-drag [V S4].

---

## 2. Top bar (global nav) [V structure, M numbers]

Order left → right: **[traffic lights] [back] [forward] … centre cluster [Home circle button] [Search field (with browse icon on its right)] … right cluster [Install App / What's New / Friend Activity / Profile avatar]**.

Dimensions:
- Bar height: **64 px** [M] (Bloom sets `top: 64px !important` for sticky things under `.global-nav` [V]; its own custom bar is 2.5 rem = 40 px [V, override]).
- Back/forward: 32 px circular buttons, translucent black (`rgba(0,0,0,.7)`), disabled at ~40% opacity [M].
- Home button: **48 px circle**, `#1f1f1f`; icon swaps outline→filled when active [M]. Bloom restyles to 32 px [V override].
- Search field: pill, **height 48 px**, radius 500 px, fill `#1f1f1f`, hover `#2a2a2a`, focus 2 px white outline [M]. Max width ≈ 364 px [M]. Left: magnifier (24 px). Placeholder "What do you want to play?". Right: browse icon (square-grid) separated by 1 px divider. Bloom's override: 36 px / radius 18 / min-width 340 [V].
- Clear (✕) button appears when text present [V S4 `x-searchInput-searchInputClearButton`].
- Search is a **global, always-visible field**; typing navigates the main view to Search results with autocomplete [M].
- Profile: 32 px avatar inside a 48 px circle `#000000` hit area [M].

Keyboard: `Cmd+K` focuses search; `Cmd+Shift+L` (Mac) go to search page [V S1]. The 2025 build ships a `Ctrl/Cmd+K` hint chip in the search field [V S4 `Ctrl+K hint`].

macOS mapping: back/forward map to a native toolbar's navigation buttons; search maps to `.searchable` / NSSearchToolbarItem (see §12).

---

## 3. Your Library (left panel)

### 3.1 Header [V names / M numbers]
- Title row: library icon + "Your Library" (Bold 16 px, `#b3b3b3` → white on hover) on the left; **"+" create button** (32 px, circle, hover `#1a1a1a`) and **expand (→ ←) arrow** on the right [M]. Collapse toggles by clicking the title/icon (`main-yourLibraryX-collapseButton` [V S4]).
- Under header: **filter chips** row: `Playlists · Artists · Albums · Podcasts & Shows` (+ Downloaded etc.). Chip: height 32 px, radius 16 px (pill), padding 0 12 px, text 14 px, fill `#2a2a2a`, hover `#333`, **selected = white fill (`#fff`) with black text** [M; selected inversion confirmed in Bloom `ChipInnerComponent-selected` using text/card swap, S4]. Selecting a chip shows an "✕" at left to deselect; other chips hide (single-select) [M].
- Under chips: row with **search (magnifier icon expands into an input)** at left and **Sort dropdown "Recents ⌄"** at right, which opens the menu: Sort by: Recents · Recently Added · Alphabetical · Creator; View as: Compact · List · Grid [M]. Class names `x-filterBox-*`, `x-sortBox-sortDropdown` [V S2/S3].

### 3.2 List items [M]
- **List mode (default)**: row height **64 px** (Dribbblish says `minBlockSize_56px-padding_8px` → 56 px min-height in the CSS class name [V]); art **48 × 48 px** (radius 4 px; circle for artists); title 16 px/400 white (green `#1ed760` when playing); subtitle 14 px `#b3b3b3`, format `Playlist · Owner`; row padding 8 px; hover bg `#1a1a1a`; selected/active bg `#232323`/`#2a2a2a` [M].
- **Compact mode**: row ≈ 32–40 px, title only, no art [M].
- **Grid mode**: 2–N columns, items = square art with title/subtitle under; art radius 4 (circle for artists); item width ≈ 130–190 px [M].
- **Pinned items**: pin glyph (green) before subtitle (Bloom colours `main-yourLibraryX-listRowSubtitleLeadingWrapper svg` with accent [V S4]); pinned items sort first.
- **Playing indicator**: green speaker/equalizer glyph in the subtitle line and green title [V S2 `CCeu9OfW…` speaker icon; M].
- **Liked Songs** first-class entry: gradient square (purple→light-blue-ish `#450af5 → #c4efd9`) with white heart; subtitle "Playlist · N songs" [M].
- **Collapsed (72 px)** mode: icon-only column, each item = 48 px art centred, tooltip on hover; filter chips hidden [V S2].
- **Scroll shadow**: when scrolled, header gets a bottom shadow (`main-yourLibraryX-isScrolled`) [V S2/S3].
- Header nav entries (Home / Search) were moved into the global top bar in 2025; the library panel now starts at "Your Library" [V by `.global-nav` structure S2].

Drag & drop: reorder pinned/ playlists, drop tracks onto library items to add (class `main-useDropTarget-base` [V S4]).

---

## 4. Home view [M with V names]

- Background: top 332 px has a **tinted gradient** from the colour of the hovered quick-access tile (or the default `#535353` → `#121212`) fading down to `#121212`. Class `main-home-homeHeader` [V]. Transition ~ 250–500 ms ease.
- **Filter chips row** (sticky at top of scroll area): `All · Music · Podcasts` (`main-home-filterChipsSection/Container` [V S2, S4]). Same chip style as library; selected = white-fill/black-text.
- **"Good morning/afternoon/evening"** H1: 32 px Bold (Circular Black in Spotify). This heading has been removed from newer builds in favour of chips + grid (it was visible in 2023–24 builds) [M].
- **Quick access grid** (`view-homeShortcutsGrid-*` [V]): **8 tiles, 2 rows × 4 columns** at wide widths (2×… responsive down to 2 columns × 4 rows). Tile height **48 px** (compact variant) or **64 px** (2023 version) [M]; art flush left, square, full tile height, radius 4 px on the left; title 16 px Bold white, vertically centred; tile fill `rgba(255,255,255,.07)` → hover `rgba(255,255,255,.2)` (Sleek: `rgba(main-secondary, .5)` → solid on hover [V S3]). On hover a **green 48 px circular play button** fades in at the right, 8 px inset (`view-homeShortcutsGrid-PlayButtonContainer` [V S2]). Gap 8 px.
- **Shelves**: each shelf = header row (title 24 px Bold, "Show all" link 14 px Bold `#b3b3b3` on right) + horizontal grid of cards (`main-shelf-shelf`, `main-shelf-shelfGrid`, `main-seeAll-link` [V S4]). Number of cards = fits width (column min 180 px, gap 24 px) [M]; extra cards are hidden (no horizontal scroll), "Show all" opens a full grid page.
- **Card** (`main-card-card` [V]): padding 16 px, radius 8 px, fill `#181818`, hover `#282828`; art 1:1 with radius 4 px (circle for artists), 16 px below art, title 16 px Bold, subtitle 14 px `#a7a7a7` up to 2 lines. Card hover: **play button 48 px green circle slides up 8 px and fades in (opacity 0→1, translateY 8→0, 300 ms)** at art's bottom-right with drop shadow `0 8px 8px rgba(0,0,0,.3)` [M; container `main-card-PlayButtonContainer` V S2/S4]. Play button hover scale 1.04; press 0.96 [M]. Bloom adds `translateY(-3px)` on card hover (override, not Spotify) [V].

---

## 5. Search / Browse [M with V names]

- Empty-query state = **"Browse all"** page: H2 "Browse all" 24 px, then a responsive grid of **category tiles**.
- Tile (`x-categoryCard-CategoryCard`, `x-categoryCard-image`, `x-categoryCard-title` [V S3/S4]): aspect ≈ 1.8:1 (min ~ 180 × 100 px), radius 8 px, flat saturated background colour per category (e.g. `#dc148c`, `#006450`, `#8d67ab`, `#1e3264`, `#e8115b`, `#477d95`), title 24 px Bold white top-left with 16 px inset, **art square (~ 100 px) tilted +25° (rotate) at bottom-right, partially clipped**, drop shadow `0 2px 4px rgba(0,0,0,.2)`.
- Tiles are 4–7 per row depending on width; gap 24 px.
- Hero tiles at top ("Start browsing", "Podcasts", "Made for You"…) use larger variant `x-heroCategoryCard-HeroCategoryCard` [V S3].
- Search results page: top chips row (`All · Songs · Artists · Albums · Playlists · Podcasts & Shows · Profiles…`) sticky (`search-searchCategory-SearchCategory` [V S3/S4]); "Top result" big card (≈ 400 px wide, art 92 px, name 32 px Bold, type pill) next to "Songs" list of 4 rows; then shelves for Artists / Albums / Playlists.
- Autocomplete dropdown below field (2025): suggestions list; Enter goes to full results [M].

---

## 6. Entity pages — playlist / album / artist

### 6.1 Header [V names / M numbers]
- Container `main-entityHeader-container` with `main-entityHeader-backgroundColor` and `main-entityHeader-overlay` [V S2–S4]: **solid colour extracted from the cover art** (`backgroundColor`) with an **overlay gradient from transparent → #121212** (`linear-gradient(transparent 0, rgba(0,0,0,.5) 100%)` over the colour; Bloom reproduces it as `linear-gradient(to bottom, rgb(39 39 39 / 0%), main)` [V S4]).
- Header height ≈ 232–340 px; content bottom-aligned, padding 24 px (horizontal 32 px; Dribbblish artist uses 64 px override [V]).
- Cover 232 × 232 px (min 128 px, scales with width), radius 4 px, shadow `0 4px 60px rgba(0,0,0,.5)` (`main-entityHeader-shadow` [V S3]).
- Text block: "Playlist"/"Album"/"Song" label 14 px Bold; **title 96 px Bold, tight letter-spacing -0.04em, shrinks stepwise to 72 / 48 px as it gets long** (Dribbblish forces artist name to 120 px [V]); metadata row: owner avatar 24 px + name Bold, ` · year · N songs, 2 hr 30 min` 14 px, `#ffffffb3`.
- Artist header: full-bleed hero image (height 40 vh in Dribbblish override [V]; default ≈ 340 px [M]), verified badge, name 96 px, "N monthly listeners" 16 px.

### 6.2 Sticky top bar [V names]
- `main-topBar-*` overlay: when scrolled past the title (≈ 200–300 px) a **top bar fades in** with the header colour, containing the green **play button 48 px** (Dribbblish topbar override 32 px [V]) and the playlist **title 24 px Bold**. Opacity tied to scroll offset (0 → 1 over ~ 30 px) [M].
- The **tracklist header row** then becomes sticky below it (`main-trackList-trackListHeaderStuck` [V S3/S4]; Bloom shows `top: 64px` under the global nav [V]); when stuck it gets background `#121212` and a 1 px bottom border `rgba(255,255,255,.1)`.

### 6.3 Action row [V names]
`main-actionBar-ActionBar/ActionBarRow` [V]: **Play** green circle **56 px** (Sleek: 42 px Home / 30 px glyph in action bar [V override]; `#1ed760`, black glyph 24 px, hover scale 1.04, press scale 1), then **Shuffle**, **Add/Follow/“Saved” (+)**, **Download** (`x-downloadButton-button` [V S3]), **More (···)** (`main-moreButton-button` [V S3]) — each 32 px icon button, `#b3b3b3`, hover white; right side: **Search-in-playlist** magnifier (`x-filterBox-expandButton`, expands to input) and **Sort/“Custom order ⌄”** (`x-sortBox-sortDropdown` [V S3]) plus **List/Compact** view toggle. Spacing between buttons 24 px (Sleek override 40 px after play [V]). Action bar background has the same colour tint that fades (`main-actionBarBackground-background` [V]).

### 6.4 Track table [V names / M numbers]
Grid `main-trackList-trackListRow` with `aria-colindex`; columns at normal width [M]:

| col | content | width |
|---|---|---|
| 1 | `#` index (right-aligned 16 px, `#b3b3b3`) / play button on hover / equalizer when playing | 16–40 px fixed |
| 2 | Title block: art 40 px (radius 4, optional), title 16 px white, below it artist 14 px `#b3b3b3` (+ **E** explicit tag 16 px square `#b3b3b3`, 10 px black text — class `main-tag-container` [V]) | `6fr` (min 120) |
| 3 | Album (14 px `#b3b3b3`, link hover underline) | `4fr` (min 120) — hidden < ~ 780 px |
| 4 | Date added (relative "3 days ago" / absolute) | `3fr` (min 120) — hidden < ~ 1100 px |
| 5 | Heart (add to Liked, appears on hover or if saved: green filled) | 16–32 px |
| 6 | Duration `m:ss` 14 px `#b3b3b3` | 60 px, right-aligned |
| 7 | "···" more button (visible on hover/selected) | 32 px |

Layout: `grid-template-columns: [index] 16px [first] 6fr [var1] 4fr [var2] 3fr [last] minmax(120px,1fr)` [M]. Row height **56 px** (with art, "List") or **32 px** (Compact), horizontal row padding 16 px, radius 4 px [M]. Header row 36 px, uppercase-less 14 px `#b3b3b3`, bottom border 1 px `rgba(255,255,255,.1)`, columns sortable by clicking (arrow glyph).

Row states [V from S3 + M]:
- hover (`:hover`, `:focus-within`): bg `rgba(255,255,255,.1)`; index → play triangle; title white; heart + ··· appear.
- selected (`main-trackList-selected`): bg `rgba(255,255,255,.3)` (Sleek uses `main-secondary` solid [V]).
- **playing** (`main-trackList-active`): title, index, and duration/sub text turn green `#1ed760` ([V] Sleek recolours `.main-trackList-active .main-trackList-rowTitle…` with `--spice-button`); the index shows the **animated equalizer glyph** (`main-trackList-playingIcon`) — 4 bars, each 4 units wide in a 22×24 viewBox, 6 px spacing, `transform-origin: bottom`, `scaleY` keyframes cycling 1 → .125 → .67 → 1 in **0.9 s infinite**, bar phase offsets **0, −0.15 s, −0.51 s, −0.75 s** [V S2 SVG data-URI]. Pause → bars freeze at low height (Spotify swaps to static) [M].
- disabled / unavailable: 50% opacity, no play.
- Double-click row = play from there; Enter = play; click selects; Shift/Cmd-click multi-select; right-click context menu (§9).
- Loading placeholder: grey skeleton rows (`main-trackList-placeholder` [V S3]).

Album pages add a disc header ("Disc 1") and omit Album/Date columns; artist page "Popular" shows top 5 rows with plays count column ("Plays" column `main-trackList-playsHeader` [V S4]) and "Show more".

### 6.5 Artist page extras [M]
Sections: Popular (5 tracks + "See more"), "Artist's Pick" card, Discography (chips: Popular releases · Albums · Singles and EPs · Compilations), Fans also like, Appears On, About (bio card with monthly listeners and background image), on-tour listing (`artist-artistOnTour-*` [V S2]), Merch. Header play + Follow outline pill button (radius 4 px / pill, 1 px `#7c7c7c` border, hover border white, Bold 14) [M].

---

## 7. Right sidebar

### 7.1 Now Playing view (NPV) [V names / M numbers]
Class `main-nowPlayingView-*` [V]. Width 280–420 px; header row: track context title ("Playlist name", Bold 16 px link) left; "···" and close ✕ right [M]. Content scrolls in a column of **cards**, each radius 8 px:
1. **Cover art** full width square (radius 8), below it: **title** (Bold 24 px, link, marquee when overflow) + **artist** (16 px `#b3b3b3`), + "add to library" (+/✓) and "···" on the same row [M].
2. **Artist card** "About the artist": hero image 1:1, "N monthly listeners", **Follow** pill, 3-line bio + "Show more"/modal (`artist-artistOnTour-timeAndVenue` etc [V]) fill `#1f1f1f`/`#242424` [M].
3. **Credits** card (`main-nowPlayingView-creditsSource` [V S2]): lead performers, composer, producer; "Show all" opens `main-trackCreditsModal-*` modal [V S4].
4. **Next in queue** card with next track row and "Open queue" link (`main-nowPlayingView-playNext*` [V S2]).
5. Optional: Canvas/video loop at top replacing static cover (9:16, top-aligned) [M]; **Lyrics** card with colour-matched background (`lyrics-lyrics-container`, `lyrics-lyrics-background`, `--lyrics-color-active/inactive/passed/messaging` [V S2–S4]).
Backgrounds: the NPV panel shows a **colour tint from the cover** fading to `#121212` (`npv-background-color` [V S4]).

### 7.2 Queue panel [M]
Tabs "Queue · Recently played" (`queue-tabBar-header` [V S4]). Sections "Now playing" (row, green title), "Next in queue" (draggable rows 56 px, hover shows ✕), "Next from: <context>" + "Clear queue" text button top right. Right-click row → Remove from queue, Add to playlist. Drag to reorder.

### 7.3 Lyrics [V names, M behaviour]
Full-page "Lyrics" view (also inside NPV). Text 32 px Bold left-aligned; **active line white, passed lines 80% white, upcoming 35% white** (Bloom's `rgba(255,255,255,.35)/.8` values in `--lyrics-color-inactive/passed` [V S4]), auto-scroll to keep active line ~ 1/3 from top; line transition colour 100–400 ms; tap line = seek; background = solid colour from artwork (`lyrics-lyrics-background` [V]). Font size ctrl and "Lyrics not available" message (`.lyrics-lyricsContent-*` [V]).

### 7.4 Connect devices and friend activity
Connect device picker is a **popover** anchored to the bar button (list: This computer, other devices, green when active, volume slider per device) [M]; Friend Activity = right panel list with avatar 48 px, user, track, context, timestamp (`main-buddyFeed-*` [V S2/S3]).

---

## 8. Now-playing bar (bottom) [V names / M numbers]

Three flex columns (`main-nowPlayingBar-left/center/right` [V S2]): left `30%` (min 180 px), centre `40%` (max 722 px), right `30%` (min 180 px), padding 0 16 px; bar fill black `#000` (on-canvas, no panel card in 2025: it spans the full width on the canvas) [M].

**Left**: cover 56 px (radius 4; hover shows ⌃ "expand" button top-right — expanded cover popover 250 × 250 `main-coverSlotExpanded-container` [V S2]); title 14 px white (hover underline, marquee), artist 11–12 px `#b3b3b3`; then **"+" (add to Liked, 16 px, turns green check)** and optional **picture-in-picture** icon [M].

**Centre**:
- Control row (height 32), gap 16 px: **Shuffle** (16 px) · **Previous** (16) · **Play/Pause 32 px white circle with black glyph** (hover scale 1.06) · **Next** · **Repeat** (cycles off → all → one (shows "1")). Active shuffle/repeat: glyph turns green `#1ed760` with a 4 px green dot underneath [M]. Classes `main-shuffleButton-button`, `main-skipBackButton-button`, `main-playPauseButton-button`, `main-skipForwardButton-button`, `main-repeatButton-button` [V S2]. Dribbblish sizes: 14 px small glyphs, 32 px play glyph [V override].
- Progress row (height 17): elapsed time `0:00` (11 px `#a7a7a7`, tabular, right-aligned in 40 px) · **slider** (flex, track height **4 px**, radius 2, bg `#4d4d4d`, fill white → **green `#1db954/#1ed760` and thumb 12 px circle white appears on hover**) · duration (left-aligned 40 px). Classes `playback-bar`, `x-progressBar-*`, `progress-bar__slider`, `--progress-bar-height`, `--progress-bar-radius` [V S2/S3]. Fill animates `transform 1s linear` per second tick; **instant (≈0 s) while dragging** (`progress-bar--isDragging` / `:active` [V S2/S3]). Hover tooltip shows time (Dribbblish `prog-tooltip` [V]). Click/drag seeks; arrow keys when focused ±5 s [M].

**Right** (`main-nowPlayingBar-extraControls` [V S3]), right-aligned, gap 8–16 px, icons 16 px `#b3b3b3`, active = green with dot: **Now Playing view** · **Lyrics (mic-quote)** · **Queue** · **Connect to a device** · **Volume** (speaker icon swaps by level; click = mute; slider width 93 px, same style as progress; thumb on hover) · **Mini player** (opens a floating window; ≈ 300 px wide, always-on-top option) · **Fullscreen** (expand arrows). Tooltips on all (dark `#282828`, 12 px, 4 px radius, delay ~ 500 ms) [M]. Connect bar variant: when playing on another device, a **green strip 24 px** appears beneath the bar with "Listening on …" (`main-connectBar-connectBar`; `.connected` shifts overlays by 24 px [V S2]).

Keyboard to bar: `Space` play/pause; `Alt+S` shuffle; `Alt+R` repeat [V S1 for Mac]; `M` mute [V]; Up/Down = Previous/Next *as listed on Spotify support page* (and Cmd+Up/Down volume per in-app help [M]) — see §10.

---

## 9. Fullscreen, mini player, context menus, empty states, toasts

### 9.1 Fullscreen mode [V names]
`npv-*` classes [V S2–S4]: `npv-main-container`, `npv-background-color`, `npv-background-image__overlay`, `npv-track-metadata`, `npv-up-next`, `npv-exitFullScreenButton-button`, `npv-lyrics__*`. Layout: **entire window replaced by a full-bleed artwork-tinted gradient / blurred artwork background** (overlay `rgba(0,0,0,.5)` [V S4]), large cover (≈ 40% height) bottom-left with title 32 px Bold and artist 16 px; top-right "Exit fullscreen" and device/lyrics toggles; bottom: same controls/progress as bar but larger (play glyph 32 px [V S3 `html.fullscreen .main-playPauseButton-button svg 32px`]); "Up next" card bottom-right (`npv-up-next` [V]); controls auto-hide after ~ 3 s idle [M]. Lyrics variant: huge centred lyrics over colour wash, same progressive opacities. Esc exits.

### 9.2 Context menu [V names]
`main-contextMenu-*` [V S3]: menu width 196–280 px, fill `#282828`, radius 4 px, padding 4 px, shadow `0 16px 24px rgba(0,0,0,.3), 0 6px 8px rgba(0,0,0,.2)`; item height 36–40 px, padding 0 12 px, font 14 px, hover `#ffffff1a` (Sleek overrides to black .2 [V]); icon 16 px left optional; submenu chevron (›) right with flyout; dividers between groups (`main-contextMenu-dividerBefore` [V] — 1 px `#ffffff1a`); disabled items 50% opacity (`main-contextMenu-disabled` [V]); selected/expanded parent item highlighted (`aria-expanded="true"` [V]). Typical track menu: Add to queue · Go to song radio · Go to artist · Go to album · Show credits · Save to your Liked Songs · Add to playlist ▸ · Share ▸ · Open in Desktop app. Keyboard open: `Alt+J` [V S1].
Sizes: appears at pointer, flips to stay in window, closes on Esc/click-away.

### 9.3 Mini player [M]
Separate window ~ 300 × 400 minimum resizable; cover art fills, controls overlay on hover, "Always on top" toggle; opened from bar's mini-player icon.

### 9.4 Empty states [M]
Centred column in main view: 24 px Bold headline ("Let's find some podcasts to follow", "Create your first playlist" in library), 14 px subtitle `#b3b3b3`, **white pill button** "Browse podcasts"/"Create playlist" (height 32–48, Bold 14, hover scale 1.04). In library: card `#242424` radius 8, padding 16, headline 16 Bold + 14 sub + white pill. Search empty: 'No results found for "xyz"' + "Please make sure your words are spelled correctly, or use fewer or different keywords." Tracklist empty: "Let's find something for your playlist" with inline search field (`playlist-inlineSearchBox-searchIcon` [V S3]) and Recommended section.

### 9.5 Toasts [M]
Black/`#121212`-ish *or* white rounded banner (`#fff` text black on light; newer: dark `#2a2a2a`) bottom-centre above the now-playing bar (≈ 16 px above it), height 40–48, radius 4–8 px, padding 0 16, text 14 Bold; content "Added to Liked Songs", "Added to queue", "Link copied to clipboard", "Removed from your Library"; auto-dismiss ≈ 3–5 s; fade + translateY 8 px, 150–250 ms. Optional "Undo"/"Change" text action. Errors use red `#e91429` background [M]. Confirm dialogs (`main-confirmDialog-container` [V S2]): centred modal 480 px, fill `#282828`, radius 8, backdrop `rgba(0,0,0,.7)`, buttons "Cancel" (text) + "Delete" (white pill).

---

## 10. Keyboard shortcuts [V S1 unless noted]

| Action | macOS | Windows/Linux |
|---|---|---|
| Play / Pause | `Space` | `Space` |
| Next / Previous | Cmd+→ / Cmd+← [M] (support page lists ↑/↓ for "Go to Previous/Next" in lists) | Ctrl+→ / Ctrl+← [M] |
| Shuffle | `Alt+S` | `Ctrl+S` |
| Repeat | `Alt+R` | `Ctrl+R` |
| Like/Dislike song | `Alt+Shift+B` | same |
| Add to library / Add to queue | `←` / `→` on selection | same |
| Search focus | `Cmd+K` | `Ctrl+K` |
| Go to search page | `Cmd+Shift+L` | `Ctrl+L` |
| Filter | `Cmd+F` | `Ctrl+F` |
| Select all | `Cmd+A` | `Ctrl+A` |
| Mute | `M` | `M` |
| Preferences | `Cmd+,` | `Ctrl+,` |
| Help / shortcuts list | `Cmd+/` or `Cmd+?` | `Ctrl+/` |
| Toggle Your Library sidebar | `Alt+Shift+L` | same |
| Toggle Now Playing view | `Alt+Shift+R` | same |
| Go to Home / Library / Playlists / Podcasts / Artists / Albums / Audiobooks | `Alt+Shift+H / 0 / 1 / 2 / 3 / 4 / 5` | same |
| Now Playing / Liked Songs / Made For You / New Releases / Charts / Queue | `Alt+Shift+J / S / M / N / C / Q` | same |
| Open context menu | `Alt+J` | same |
| Log out | `Alt+Shift+F6` | same |
| Volume up / down | `Cmd+↑ / Cmd+↓` [M] | `Ctrl+↑ / Ctrl+↓` [M] |
| Seek | `Shift+←/→` ±5 s [M] | same |
| Back / Forward | `Cmd+[` / `Cmd+]` or `Alt+←/→` [M] | `Alt+←/→` |
| Zoom | `Cmd+= / - / 0` [M] | `Ctrl+= / - / 0` |

Note: Spotify uses **Option+Shift** combos on Mac, which collide with typing characters; prefer Cmd-based native equivalents in the port (see §12).

---

## 11. Motion & timing cheat sheet

| Interaction | Value | Source |
|---|---|---|
| Card hover play button reveal | 300 ms ease, opacity 0→1, translateY 8→0 | [M] |
| Play button hover | scale 1.04, 33 ms feel (instant) | [M] |
| Row hover bg | immediate / ≤ 100 ms | [M] |
| Equalizer bars | 0.9 s loop, 4 bars, offsets 0 / −0.15 / −0.51 / −0.75 s | [V S2] |
| Progress fill | `transform 1s linear` between ticks; ~0 s on drag | [V S2/S3] |
| Nav icon "bounce" (Bloom, not Spotify) | 175 ms ease-out | [V S4] |
| Card lift (Bloom, not Spotify) | 400 ms `cubic-bezier(.1,.9,.2,1)` | [V S4] |
| Header colour fade on sticky bar | linked to scroll offset | [M] |
| Home gradient tint on tile hover | ~ 250–500 ms ease | [M] |
| Toast | 150–250 ms in/out, 3–5 s dwell | [M] |
| Tooltip delay | ~ 500 ms | [M] |
| Lyrics line colour | 50–400 ms | [V S4] |

---

## 12. Design tokens (suggested, [D] derived from [M])

```
canvas        #000000
panel         #121212
panelRaised   #181818   (cards)
panelHover    #282828
fillSubtle    rgba(255,255,255,.07)   (quick-access tile)
fillHover     rgba(255,255,255,.10)
fillSelected  rgba(255,255,255,.30)
chip          #2a2a2a  chipHover #333  chipSelected #ffffff / text #000
textPrimary   #ffffff
textSecondary #b3b3b3 (a7a7a7 on cards)
textDisabled  #6a6a6a
accent        pick your own (Spotify green is #1ed760 — do not reuse for branding; use a distinct accent)
radius        4 (art, rows, menus) · 8 (panels, cards) · 16/pill (chips) · full (play buttons)
gap           panels 8 · card grid 24 · quick-access 8
type scale    11 · 12 · 14 · 16 · 24 · 32 · 48 · 72 · 96   (weights 400/700/900-ish)
```

---

## 13. macOS idiom fit

**Maps well to native macOS / SwiftUI**
- Back/forward in a toolbar, `NavigationStack`/`NavigationSplitView` history, `Cmd+[` / `Cmd+]`.
- Global search field in toolbar (`.searchable`, `Cmd+F` focus) with suggestions.
- Three-column `NavigationSplitView` (library | content | inspector); library collapse and right-panel toggle via `Toggle Sidebar` (`Cmd+Opt+S`) and `.inspector`.
- Table with sortable, resizable columns → SwiftUI `Table` (columns #, Title, Album, Date Added, Time); multi-selection, double-click-to-play via `primaryAction`, context menus via `.contextMenu`.
- Context menus (native NSMenu), tooltips (`.help`), drag-and-drop reorder / drop targets, `Transferable`.
- Media keys / Now Playing (`MPRemoteCommandCenter`, `MPNowPlayingInfoCenter`), mini player as secondary `Window`/`NSPanel`, fullscreen via window `toggleFullScreen`.
- Filter chips ≈ native segmented/tokens; sort menu ≈ `Menu`.
- Dark appearance, vibrancy materials for the bar/sidebar (`.regularMaterial`) — better than flat `#121212`.
- Progress/volume sliders: `Slider` with custom style.

**Maps poorly / needs custom work**
- **Floating rounded panels on black canvas with 8 px gutters** — fights `NavigationSplitView` chrome and translucency; requires custom `HStack` layout, `.windowStyle(.hiddenTitleBar)`/`fullSizeContentView`, and manual traffic-light inset (~ 80 px as Bloom does [V S4]).
- **Full-width bottom player bar** instead of a toolbar/status — custom `safeAreaInset(edge: .bottom)` view; fine, but not a standard control.
- **Artwork-colour gradient headers** with scroll-linked sticky bar — need colour extraction (e.g. dominant colour via Core Image `CIAreaAverage`) and `ScrollView` offset tracking (`onScrollGeometryChange` macOS 15).
- **Hover-revealed controls everywhere** (play buttons on cards, index→play in rows) — fine on macOS pointer, but need keyboard/VoiceOver parity.
- **Circular large buttons, pill chips, tilted-art tiles** — custom shapes, not standard controls.
- **`Alt+Shift+…` navigation shortcuts** — conflict with macOS typing/menu conventions; use `Cmd+1…n` for sections, `Cmd+,` prefs, `Cmd+L`/`Cmd+F` for search instead.
- **Single-select filter-chip row in sidebar** — non-native; consider `Picker(.segmented)` or tokens, or custom.
- **Collapsible 72 px icon rail** — native sidebars collapse fully rather than to a rail; implement custom width states.
- **Marquee text, animated equalizer, per-second linear progress animation** — use `TimelineView`/`Canvas`; prefer `Reduce Motion` fallbacks.
- **Always-on-top mini player** — doable with `NSPanel` level `.floating`.

---

## 14. Source list

- Spotify support — Keyboard shortcuts: https://support.spotify.com/us/article/keyboard-shortcuts/
- Spotify support — Your Library: https://support.spotify.com/us/article/your-library/
- Spicetify docs: https://spicetify.app/docs/development/spicetify-creator/the-basics
- Spicetify themes repo (Dribbblish, Sleek): https://github.com/spicetify/spicetify-themes
- Spicetify Bloom theme: https://github.com/nimsandu/spicetify-bloom
- Spotify Design (not fetched successfully; recommended for follow-up): https://spotify.design

## 15. Recommended follow-up to raise [M] → [V]

1. Open the real client with Spicetify DevTools (`spicetify enable-devtools`) and inspect computed styles for: `.Root__top-container` gaps, `.Root__nav-bar` widths, `.main-trackList-trackListRow` grid-template-columns, `.main-nowPlayingBar-*` flex-basis, `.x-progressBar-*` heights, `.main-card-card` padding/radius.
2. Re-run web search once billing is fixed for: Spotify Design blog on "Your Library X" (2023), the 2025 global-nav desktop redesign, and Spotify's Encore design-system colour tokens.
3. Screenshot-diff the port at 1280×800, 1440×900, 1920×1080 against the real client for column hiding breakpoints.
