# Spotify iOS (2025–26) — layout & interaction build spec for SwiftUI

Goal: reproduce **patterns** (layout, hierarchy, gestures, motion), not branding. No Spotify logo, no Circular font, no copied assets, and no Spotify green as brand identity (pick your own accent).

## 0. Research method and confidence

Web search was unavailable in this run (payment error 402), and `spotify.design` redirects to `open.spotify.com` (404). Fetchable sources were limited. Every number below carries one of these tags:

- **[OFFICIAL]**: stated in Spotify's published guidelines.
- **[OBS]**: recalled from long-standing, widely observed app behavior. Ranges are typical iPhone values at 390–430 pt width, and I did not measure them live.
- **[EST]**: my estimate or recommendation. Verify against a real device with screenshots (side-by-side overlay) before locking values.

Spotify's internal design system (Encore) values are not public. Treat all pt values as targets within ±2 pt.

### Sources actually read

- Spotify for Developers, Design & Branding Guidelines (markdown): https://developer.spotify.com/documentation/design.md. HTML version: https://developer.spotify.com/documentation/design
- Spotify clone (MIT, SwiftUI, visual reference only): https://github.com/denoni/SpotifyClone
- Wikipedia for context only. It has no UI data.

### Sources to check next (could not fetch)

- https://spotify.design (the Spotify Design blog)
- https://newsroom.spotify.com
- Figma Community "Spotify iOS UI kit" files
- App Store screenshots

### [OFFICIAL] facts usable for any playback UI

- **Artwork corners:** 4 px on small and medium devices, 8 px on large ones. Do not crop artwork. Do not put text or controls over artwork. Do not blur it or overlay it.
- **Playback background:** extract the artwork color for the background (Android Palette is cited), with `#191414` as the fallback.
- **Layout capacity:**
  - Playlist/album name: 25 chars
  - Artist name: 18 chars
  - Track name: 23 chars
  - Podcast episode title: 2 lines, then the show name on line 3.
- **Podcasts and audiobooks:** 15 s back/forward seek buttons.
- **Like button:** a "+" icon with an active state. Toasts are "Added to Liked Songs" and "Removed from Liked Songs".
- **Shelves:** at most 20 items per shelf, with a "see more" link at the end.
- **Font fallback:** platform sans-serif first, then Helvetica Neue, Helvetica, Arial. On iOS use SF Pro (system) and do not ship Circular.

---

## 1. Design tokens

### Color (dark theme, the default look)

| Token | Value | Tag |
|---|---|---|
| bg base | `#121212` (pure black `#000` behind the tab bar fade) | [OBS] |
| elevated surface (cards, tiles, chips) | `#1F1F1F` | [OBS] |
| elevated 2 (pressed, sheet rows) | `#282828` | [OBS] |
| chip idle bg | `#2A2A2A` | [OBS] |
| chip selected bg | accent (green in Spotify) with black text | [OBS] |
| text primary | `#FFFFFF` | [OBS] |
| text secondary | `#B3B3B3` (≈ white at 70%) | [OBS] |
| text tertiary / disabled | `#6A6A6A` | [OBS] |
| divider | white at 8–10% | [EST] |
| accent | **your own**. Spotify uses `#1ED760` | [OBS] |

Rule: all colored surfaces (header gradient, mini-player, Now Playing) derive from the artwork's dominant color, **darkened**. Cap lightness around 30–40% and saturation around 60–70%, so white text always passes 4.5:1 contrast. [EST]

### Typography

Use SF Pro with these roles. Spotify's sizes are Circular-based, and SF Pro is slightly wider, so keep these mappings. [OBS/EST]

| Role | Size / weight |
|---|---|
| Large screen title ("Search", "Your Library") | 24 / bold (library) or 28 / bold |
| Playlist hero title | 24–28 / bold, up to 2 lines |
| Shelf header | 22 / bold |
| Row title | 16 / regular or medium (selected or playing: accent color) |
| Row subtitle | 13–14 / regular, secondary color |
| Tile label (quick grid) | 13 / bold, 2 lines max |
| Chip | 14 / medium |
| Mini-player title | 14 / bold, subtitle 12–13 / regular |
| Now Playing title | 22–24 / bold |
| Now Playing artist | 16 / regular, secondary |
| Time labels | 12 / regular, secondary, tabular numerals |
| Tab label | 10–11 / medium |

### Spacing and radius

| Item | Value |
|---|---|
| Screen horizontal padding | 16 pt (Now Playing: 24 pt) [OBS] |
| Section spacing (between shelves) | 24–32 pt [OBS] |
| Shelf item gap | 12–16 pt [OBS] |
| Artwork radius | **4 pt** small and medium thumbnails, 8 pt for large covers [OFFICIAL] |
| Artist and profile images | full circle [OBS] |
| Quick-grid tile radius | 4 pt [OBS] |
| Chip | capsule [OBS] |
| Mini-player radius | 8 pt [OBS] |
| Bottom sheet top radius | 12–16 pt [OBS] |
| Browse tile radius | 8 pt [OBS] |

---

## 2. App shell: tab bar and floating mini-player

### Tab bar

- Four tabs: **Home, Search, Your Library, Create (+)**. Create opens a bottom sheet with "Playlist", "Blend", "Jam" and similar items, and it is **not** a destination screen. [OBS]
- Height is about 49 pt plus the home-indicator safe area (≈ 83 pt total on Face ID phones). [OBS]
- Icons are about 24 pt SF-Symbol-like glyphs. The inactive state is outline in `#B3B3B3` (white at 70%). The active state is filled in white, and the label turns white. Labels are 10–11 pt medium. [OBS]
- Background is **a vertical gradient fade**, not a hard bar and not a material blur: transparent at the top to near-black (`#000` at about 90–95%) at the bottom. The fade zone is about 60–80 pt tall, so content scrolls under it and dims. [OBS]
- No top border or divider.
- Tapping the active tab pops to root or scrolls to top. [OBS]
- Tab switching has no cross-fade animation. [OBS]

```swift
.safeAreaInset(edge: .bottom) {
    VStack(spacing: 0) {
        MiniPlayer()                 // 56 pt, 8 pt side/bottom gaps
        TabBar()                     // 49 pt + safe area
    }
    .background(LinearGradient(colors: [.clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
}
```

Use a custom bar rather than the system `TabView`, because the system bar is a different look.

### Floating mini-player (docked above the tab bar)

- It is a **floating card**, inset 8 pt from the left and right edges, about 56 pt tall, with an 8 pt radius. [OBS]
- It sits about 8 pt above the tab bar and is not attached to it. Total stack: card (56) + gap (≈ 8) + tab bar. [OBS]
- Background is the artwork's dominant color (darkened) and changes with a short cross-fade of about 0.3–0.4 s on track change. [OBS/EST]
- Contents, left to right: [OBS]
  - 40×40 artwork, 4 pt radius, 8 pt leading padding. This sits inside the card, so the card edge is the radius reference.
  - Text column: title 14 bold (white, one line, marquee on overflow), then artist 12–13 in 70% white.
  - Trailing: **devices glyph** (Connect), **heart/add (+)** button at 24 pt, and **play/pause** at 24–32 pt with no circle (a bare glyph).
- **Progress line:** a 2 pt line along the **bottom edge** of the card. White at about 30% track and white fill. It is not interactive and is clipped by the card radius. [OBS]
- **Gestures:** [OBS]
  - Tap anywhere, except the buttons, expands to Now Playing.
  - Horizontal swipe **left = next, right = previous**. The title/artwork row follows the finger, and the next track's card slides in from the side (a carousel feel). Release past about 40% of the width or past a velocity threshold commits the skip, otherwise it springs back.
  - Swipe up works like tap, which begins an interactive expand.
- **Expand animation:** [OBS/EST]
  - The artwork is a matched-geometry transition: the 40 pt thumbnail grows to about 76% of screen width.
  - The card background grows into the full-screen gradient, and the corner radius animates from 8 to about 40 (the device screen corner).
  - Use `spring(response: 0.45, dampingFraction: 0.85)`, or about 0.4–0.5 s.
  - It is interactive and interruptible: a drag-down on Now Playing collapses with the same geometry.
  - The tab bar slides down and fades during expansion.
- Visible only when something is loaded. Tapping devices opens the Connect picker sheet. Play/pause has a light haptic. [OBS]

SwiftUI hint: use `matchedGeometryEffect` with a namespace for artwork, title and background. A `fullScreenCover` kills the interactive dismissal feel, so build the expandable view as an overlay with a `DragGesture` that drives a 0…1 progress value.

---

## 3. Home

Top to bottom: [OBS]

1. **Header row** (top safe area + 8 pt, 16 pt side padding):
   - 32 pt circular **avatar** (profile initial or photo) on the left, which opens the profile/settings menu.
   - Then **filter chips** in a horizontal scroll: "All", "Music", "Podcasts" and sometimes "Audiobooks" or "Playlists".
   - Chip: height 32–36 pt, 12–16 pt horizontal padding, capsule, 14 medium. Idle `#2A2A2A` with white text, selected accent with black text.
   - Chip gap is 8 pt. Selecting a chip filters the feed, and the first chip becomes a close "×". [OBS/EST]
   - A fading/blur gradient sits behind the sticky header. The header does not scroll away on iOS.
2. **Quick-access grid** (2 columns × up to 4 rows = 8 tiles):
   - Tile height is **56 pt**, with 8 pt gaps horizontally and vertically. Width is (screen − 32 − 8) / 2 ≈ 175 pt on a 390 pt screen. [OBS]
   - Background `#2A2A2A` with 4 pt radius. The left side is a 56×56 square artwork flush to the tile edge (rounded only on the outer corners), followed by a 8–12 pt gap and a 13 bold label of up to 2 lines.
   - Tile press: scale to 0.97 and darken slightly. Tap plays or opens the item.
   - The Liked Songs tile uses a gradient square with a heart glyph.
3. **Shelves** (repeating):
   - Header: 22 bold, optionally with a 40 pt circular artist avatar and an "overline" ("More like", "Made for you"). A "Show all" link on the right.
   - Cards: 140–150 pt square (artwork at 4 pt radius, artist at circle) with a 2-line caption below in 13–14 pt secondary. Horizontal scroll with paging-free, 16 pt leading inset.
   - Common shelves: "Jump back in", "Made for you" (Daily Mix 1…6 with colored tint strips), "Recently played", "Your top mixes", "New releases", "Recommended for today".
4. **Pull-to-refresh:** standard system refresh control. [OBS]
5. Large autoplay video/podcast promo cards are optional and are not needed for a first pass.

---

## 4. Search

- Large title "Search" (24–28 bold). On the right sits a **camera/scan icon** (Spotify codes). [OBS]
- **Search field:** full-width, 44–48 pt tall, **white** fill (`#FFFFFF`) with black text and a black magnifier, 8 pt radius. It is a light pill on a dark screen, which is highly distinctive. Placeholder "What do you want to listen to?". [OBS]
- Below it: "Start browsing" and "Browse all" headings (16–20 bold).
- **Browse all grid:** 2 columns, 16 pt side padding, 12–16 pt gaps, tile height about 100–104 pt, 8 pt radius. [OBS]
  - Each tile has a **saturated solid color** (one per category), a 16–20 bold title in the top-left (20 pt inset), and square artwork in the **bottom-right**, rotated about 25° and clipped by the tile (about 70 pt art, offset about −10 pt right and bottom). [OBS]
  - A tile with a podcast, music or genre label uses a different random hue per category (stable, not random per launch).
- **Active search:** cancel replaces the field's trailing area, and the keyboard is up. Before typing, show a **Recent searches** list. Each row has 56 pt artwork and title/subtitle with a trailing ✕. A "Clear recent searches" button is at the bottom (a white outlined capsule). [OBS]
- **Results:** top result card, then filter chips (Artists, Songs, Playlists, Albums, Podcasts, Profiles), then mixed rows. [OBS]

---

## 5. Your Library

- **Header:** 32 pt avatar plus the title "Your Library" (bold 22–24) at the left, and **search** and **+ (create)** icons at the right. [OBS]
- **Chips row:** "Playlists", "Artists", "Albums", "Podcasts & Shows", "Downloaded". Same chip style as Home. A selected chip gets an "×" prefix chip to clear. [OBS]
- **Sort and view row:** a left-aligned "↕ Recents" button (opens a sort bottom sheet: Recents, Recently added, Alphabetical, Creator, Custom order), and a right-aligned **grid/list toggle** glyph (list → compact grid → large grid). [OBS]
- **List row:** 64 pt artwork (4 pt radius, circle for artists), title 16 pt, and a subtitle line made of **pin glyph** (accent green, only if pinned) + **download-arrow glyph** (filled accent circle with a down arrow, only if downloaded) + type "Playlist · Owner". Row height is about 72 pt, 16 pt side padding. [OBS]
- **Grid layout:** compact grid is 3 columns (about 110 pt cards); large grid is 2 columns (about 175 pt cards) with a caption below. [OBS]
- Long-press a row for the context menu (Section 11). Pinned items stay at the top. Add "Your Episodes" and "Liked Songs" as the first rows (Liked Songs uses a gradient square with a heart). [OBS]
- There are no section headings, only one flat list.

---

## 6. Playlist, album and artist pages

### Collapsing header (playlist/album)

- **Background:** a vertical gradient from the artwork's dominant color (top, about 55–65% darkened) to `#121212` over about 340–400 pt, fixed behind the scroll. [OBS]
- **Nav bar:** transparent. A back chevron (circular dark scrim, 32 pt) sits at the left and a "…" at the right. The title is **hidden** at first. [OBS]
- **Cover:** centered, about 232–250 pt square (≈ 60–64% of screen width), 4–8 pt radius, with a soft drop shadow (black 40%, blur 24–30, y 8–12). [OBS]
- **Below the cover, left-aligned, 16 pt padding:**
  - Title 22–24 bold, up to 2 lines.
  - Description in secondary 13 pt.
  - Meta row: a small circular creator avatar plus the creator name (bold) with Spotify-ish tags like "Made for you".
  - Stats "likes · 3 hr 12 min" in secondary 13 pt.
- **Action row** (16 pt padding, 56 pt tall): [OBS]
  - Left: a small 32 pt cover thumbnail (for the "album" form), then a **download** glyph (circle with down arrow, 24–28 pt), an **add/check** glyph, and a **"…" more** glyph. Icon gap is about 20–24 pt, in secondary or white color.
  - Right: **shuffle** glyph (green when active, 24–28 pt) and a **big accent play button** (56 pt circle, accent fill, black play glyph at 24–28 pt). The play button turns into a pause glyph when this context is playing.
- **Track list:** rows 56–64 pt. Left: title 16 (white, or accent when it's the current track) with an optional explicit "E" badge (16 pt, secondary), then artist 13–14 secondary with an optional download-done accent circle icon. Playlists show a 48–56 pt artwork to the left. Albums omit art and may show a track number. Right: a **"…" (three-dot) icon** (24 pt, secondary, with a 44 pt touch area). Tap anywhere on the row plays the track, and the current playing track shows an animated equalizer glyph in accent color. [OBS]
- **Scroll behavior:** [OBS]
  1. Scrolling up: the cover **shrinks and fades** (scale ≈ 0.7–0.9, opacity → 0) between y offset 0 and about 160 pt, and it stays pinned for a moment (parallax: it moves slower than the content).
  2. The gradient stays behind and slides up with the content, fading to base color.
  3. When the **play button row reaches the top**, the nav bar becomes opaque with the **dominant color** (darkened) and the **title fades in** (16 bold, centered). The big play button **sticks** under the nav bar, or a mini play button appears at the right of the nav bar. [OBS/EST]
  4. Pull-down overscroll: the cover **scales up** (stretchy header) and the gradient stretches. [OBS]
- Title collapse threshold: show the title when the real title label's bottom edge goes behind the nav bar. [EST]
- SwiftUI: use `ScrollView` + `GeometryReader` in a `coordinateSpace` for offsets (or `onScrollGeometryChange` on iOS 18), and a `PreferenceKey` for older targets.

### Artist page

- A full-bleed hero image, about 400–450 pt tall, extended under the status bar, with a bottom gradient to base color. The artist name is **very large** (40–48 bold, bottom-left, 16 pt inset) and collapses into the nav bar on scroll (the image fades, the bar becomes solid). [OBS]
- Under the name: "12.3M monthly listeners" in secondary 13–14 pt.
- An action row similar to the playlist page: a Follow capsule (outlined, 32 pt tall, 16 pt horizontal padding, white 1 pt stroke), "…", and shuffle plus the big play button on the right. [OBS]
- Sections: **Popular** (5 rows with number, art and plays, "See more"), **Popular releases** (cards with year), "Fans also like" (circle avatars), About (image with bio text), "Artist's pick"/"Merch" optional. [OBS]

---

## 7. Full-screen Now Playing

Presented as an expandable sheet (see mini-player expand), with a tall-shape layout. 24 pt side padding. [OBS]

1. **Background:** a vertical gradient from the dominant color (about 60% darkened) at the top to near-black `#121212` at the bottom (about 70% height). It cross-fades on track change (0.4–0.5 s). Once the user scrolls, the gradient scrolls with the page. [OBS]
2. **Header** (below the safe area, 44 pt): a chevron-down button (24 pt, left), center two-line label ("PLAYING FROM PLAYLIST" 11 pt, caps, secondary, 0.5–1 pt tracking, and the playlist name 13 bold below), and "…" on the right. [OBS]
3. **Artwork:** square, the full content width (screen − 48 ≈ 342 pt on a 390 pt phone), 8 pt radius, with a shadow. Spotify "Canvas" (a 3–8 s looping vertical video, 9:16) replaces the art as a **full-width tall (about 1.2–1.5× width) card** when available, with the track info overlaid below or on its lower part. Spotify's own terms forbid overlaying text on artwork, which is why Canvas is a separate surface. [OBS]
   - **Artwork press/pause behavior:** while paused, the art scales down to about 0.85–0.9 and returns to 1.0 on play, with a spring animation. [OBS]
   - Swipe left/right on the artwork changes tracks with a carousel slide. [OBS]
4. **Title row** (32–40 pt below art):
   - Left column: title 22–24 bold (one line, marquee when it overflows) and artist 16 regular in secondary (tappable, opens the artist page).
   - Right: **add/check circle** (the Like "+" that becomes an accent-colored check), 28 pt. [OBS][OFFICIAL]
5. **Scrubber** (16 pt below): [OBS]
   - 4 pt track, white fill and white at 30% for the remainder. **No thumb** at rest. A **12–14 pt thumb** appears on touch and the track thickens a little. The elapsed time `0:00` is on the left and `-3:32` remaining on the right, 12 pt, secondary, below the track at 8 pt.
6. **Transport row** (24 pt below), five buttons spread evenly: [OBS]
   - **Shuffle** (24 pt, accent when on, with a dot below), **Previous** (32 pt glyph), **Play/Pause** as a **64 pt white circle** with a black glyph (≈ 28 pt), **Next** (32 pt glyph), and **Repeat** (24 pt, accent when on, a "1" badge for repeat-one).
   - Play/pause has a scale-press 0.94 spring, and the glyph cross-fades.
7. **Bottom utility row** (16–24 pt below): devices glyph (left), then **share** and **queue** glyphs (right), at 22–24 pt, secondary. The device label turns accent-colored when connected to another device, with text like "Living Room". [OBS]
8. **Scrollable cards below** (the page scrolls vertically): [OBS]
   - **Lyrics card:** background is a darker/more saturated variation of the dominant color, 8–16 pt radius, with the header "Lyrics" (bold) and a "More" button. The preview shows 4–5 lines at 20–24 pt bold with the current line in white and the others dimmed. Tap opens the full lyrics view.
   - **About the artist:** image card (the header image with a gradient), the name, listeners, a Follow capsule and a 3-line bio.
   - **Credits:** a card with the "Show all" link and rows for Performer, Composer and Producer.
   - **On tour / Merch / Related videos** cards optional.
   - **Next in queue:** a card with the next track and a "Open queue" button.
9. **Swipe down** from the top area to collapse (interactive, with the matched-geometry transition in reverse). [OBS]

---

## 8. Queue

- Opened via the queue glyph, as a full-screen sheet or push, with an opaque dark background and a nav bar title "Queue" (centered), a chevron/back on the left and "Clear" on the right. [OBS]
- Sections: **Now playing** (one row with an equalizer glyph), **Next in queue** (the user-added tracks, with the label "Next in queue"), and **Next from: {playlist name}** (context tracks), with 16 bold headers. [OBS]
- Row: 48–56 pt art, title/artist, and a trailing **drag handle** (three horizontal lines, 20 pt) for reorder. Edit mode adds selection circles. Swipe left on a row removes it. Tapping jumps to that track. [OBS]
- A footer has a pair of buttons: "Shuffle" and "Repeat" capsules, plus **Connect/devices** at the very bottom. A sticky mini-player is not shown. [OBS]

---

## 9. Lyrics (full screen)

- Triggered from the lyrics card in Now Playing, or the bottom lyrics button.
- Background is a **solid dominant color** (more saturated than the Now Playing gradient), and it fills the screen. [OBS]
- Content is **large bold text** (28–32 pt, leading about 1.25), left-aligned with 24 pt padding. [OBS]
  - The **active line** is white at 100%, past lines are white at about 50%, and upcoming lines are dim, about 35–40%.
  - Lines **auto-scroll** to keep the active line near 35% of the screen height, with an easing animation of about 0.35–0.5 s. When the user scrolls manually, auto-follow pauses and then resumes about 3 s after release. [OBS/EST]
  - Tap a line to **seek** to its timestamp. [OBS]
- A **sticky bottom bar** shows a compact scrubber, transport (play/pause) and a **Share** button, plus a "…" for lyrics settings (text size, translate). A close button (✕ or chevron-down) at the top. [OBS]
- Do not use blur over the artwork. Use a flat color or gradient only (and also to stay consistent with the guideline "no overlays on artwork"). [OFFICIAL]

---

## 10. Toasts and snackbars

- A small **pill** (about 40–48 pt tall, 8 pt radius, white or `#2A2A2A` background) floats just **above the mini-player**, centered, with 16 pt side margin, and shows for about 3 s. Content examples: "Added to Liked Songs", "Removed from Liked Songs", "Added to queue", "Download complete". [OBS]
- Entry: fade + slide up of about 8–12 pt over 0.25 s. Exit: fade over 0.2 s. A trailing action link such as "Change" or "Undo" is optional. [EST]
- The **Like icon states** (from the guidelines): "+" → accent-colored check, plus a toast with the exact text above. [OFFICIAL]
- Use a short rising pulse on the like button (scale 1 → 1.2 → 1, 0.25 s spring) plus a light haptic. [OBS/EST]

---

## 11. Context menu / bottom sheet

- Opened by "…" on rows, covers, the playlist page or the Now Playing header. Presented as a **bottom sheet** (full-width, about 85–100% of the height for long menus, with a drag indicator), not a popover. Background is the dominant color gradient (or `#282828`). [OBS]
- **Header:** 64–72 pt artwork (4–8 pt radius), title 16 bold and subtitle 13 secondary, with a hairline divider below. For playing items the art may be large and centered (Now Playing menu). [OBS]
- **Actions:** list rows 56 pt tall, 16 pt side padding, a 24 pt leading glyph in secondary or white, and a 16 pt title. Order (track): Like/Add to playlist, Add to queue, Share, Go to radio, View artist, View album, Show credits, Sleep timer, Report. Destructive actions are **not** red in Spotify's version (they just say "Remove from this playlist"), but you can choose red. [OBS]
- Dismiss by drag-down or by tapping the dimmed backdrop (black at 50–60%). Use `presentationDetents([.medium, .large])` with a custom background and corner radius of about 12–16. A 5×36 pt grabber is OK. [EST]
- A **long press** on a row is another route to the same sheet, with a medium haptic. [OBS]
- Alternative: use `contextMenu` with a preview for an iOS-native feel, but the sheet is the pattern to copy.

---

## 12. Haptics and micro-interactions

| Action | Haptic | Tag |
|---|---|---|
| Play/pause tap | `.impactOccurred(.light)` | [OBS] |
| Skip next/prev (button or swipe commit) | light impact | [OBS] |
| Like toggle | light or medium impact + success notification on add | [OBS/EST] |
| Long-press to open the context sheet | medium impact | [OBS] |
| Scrubber start/end | light impact (none while dragging) | [EST] |
| Chip select | selection feedback | [EST] |
| Pull-to-refresh trigger | system | [OBS] |
| Tab change | none (or selection) | [OBS] |
| Queue reorder lift/drop | medium impact | [OBS] |

- **Press state:** all tappable cards use a 0.96–0.98 scale for 0.1 s with a darker overlay.
- **Equalizer glyph:** 3 bars animating in accent color for the current playing row.
- **Marquee:** text that overflows scrolls horizontally after a 1–2 s delay on the mini-player and Now Playing title.
- **Reduce Motion:** replace the matched-geometry expand with a cross-fade, and disable the Canvas/Lottie loops.

---

## 13. iPad

Not documented in anything I could fetch. This is a recommended layout, tagged [EST]/[OBS].

- Spotify iPad is a **two-pane layout** like the desktop app: a 280–320 pt left sidebar (Home, Search, Library with its chips and list), then the content area. A **persistent bottom Now Playing bar** (about 72–80 pt, full-width, with a progress bar and volume) replaces the floating mini-player, and a **right-hand "Now Playing view"** panel (about 320 pt) is available. [OBS]
- In portrait on a smaller iPad: a collapsible sidebar. Quick grid goes to 4 columns × 2 rows. Shelves show more cards per row (about 160–180 pt). Playlist headers become a horizontal layout (cover at the left, about 232 pt, title/meta at the right) instead of a centered cover. [OBS/EST]
- Use `NavigationSplitView` with a custom sidebar style, and an `.inspector` for the Now Playing panel.
- Artwork radius moves to **8 pt** on large devices. [OFFICIAL]

---

## 14. SwiftUI build checklist

1. Tokens file with colors, fonts and radii from section 1, with no brand colors.
2. `DominantColor` helper: downsample the artwork to about 40×40 px, compute average or k-means, then clamp lightness 0.25–0.4 and saturation ≤ 0.65. Cache by artwork URL. Fallback `#191414`-like (`#1A1A1A`). [OFFICIAL for the fallback idea]
3. Custom tab bar with the gradient fade (section 2).
4. Floating mini-player (56 pt, 8 pt radius, 2 pt progress, swipe to skip) and the expandable Now Playing (matched geometry with a drag-driven progress value).
5. Home: the avatar + chips header, the 2-column 56 pt tile grid, shelves of 140–150 pt cards.
6. Search: white field, 2-column Browse tiles with a rotated art corner, recent searches.
7. Library: chips, sort and layout toggle, rows with pin and download glyphs.
8. Playlist page with a collapsing header (scroll offset → cover scale/opacity, nav title and sticky play).
9. Queue, Lyrics (synced scroll and tap-to-seek), the bottom context sheet and the toast pill.
10. Verify with a visual diff: take real Spotify screenshots (own device) and overlay them against your build at 390×844 and 430×932. Adjust numbers marked [OBS] and [EST].

## 15. Legal and brand hygiene

- The layout and interaction patterns above are not protected, but the name, logo, green-and-black brand pairing, the Circular typeface and the imagery are. Choose your own accent color, typeface (SF Pro) and iconography (SF Symbols or your own).
- The guidelines in section 0 are for apps integrating the Spotify service, and they are cited here as a reference for the artwork and color rules. They are not a license for a clone, and this app doesn't use Spotify content.
