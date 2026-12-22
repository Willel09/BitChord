# BitChord UI restyle — shared brief for every agent

Goal: restyle BitChord's SwiftUI app (macOS + iOS/iPadOS) into a **streaming-app
look in the style of Spotify's desktop and mobile clients**: layout, density,
hierarchy and interaction patterns. **Functionality must stay exactly as it is.**
Only presentation changes.

## Hard rules
1. **Do not change behaviour.** No changes to models, controllers, networking,
   playback, persistence, settings keys, `@AppStorage`/`@SceneStorage` keys,
   accessibility identifiers, or which actions/menus exist. Every button, menu,
   context menu, sheet, gesture and keyboard shortcut that exists today must still
   exist and do the same thing. You may move it, regroup it, restyle it.
2. **No Spotify trademarks or assets.** No Spotify logo, name in UI, Circular font,
   or copied images. Use SF Symbols, the system font and the existing `bch-*`
   assets. The app is still called BitChord.
3. **Use the design system** in `AppleApp/Sources/UI/DesignSystem.swift` (`DS.Palette`,
   `DS.Typeface`, `DS.Metrics`, `DSPlayButton`, `DSChip`, `DSSectionHeader`,
   `.dsPanel()`, `.dsHover()`, `.dsPageBackground()`, `DS.headerGradient`).
   Do **not** edit DesignSystem.swift. If you need a new shared component, define it
   as `private` or `fileprivate` inside one of your own files.
4. **Only edit the files you own** (listed in your task). If you truly need a
   one-line hook in another file, keep it minimal and say so in your report.
5. Keep `#if os(macOS)` / `#if os(iOS)` structure intact. Keep availability gates
   (`#available(iOS 26, macOS 26, *)`). Deployment targets: iOS 18, macOS 15.
6. Keep Reduce Motion / Reduce Transparency handling (`Motion`, `chromeBackground`).

## The look (reference values)
- Backgrounds: canvas `#000`, page `#121212`, card `#181818`, elevated `#1F1F1F`,
  hover/selected `#2A2A2A`. Text white / subdued `#B3B3B3`. Accent green `#1ED760`
  (also now the asset-catalog AccentColor). Black glyphs on green.
- Type: bold/heavy tight headings (page title 32 heavy, section 22 bold), 15
  semibold card titles, 13 regular subdued subtitles. Left-aligned everything.
- Cards: square artwork (radius 4, round for artists), title + 2-line subtitle
  below, whole card gets `#2A2A2A` on hover (Mac) with a green play button that
  fades/slides in on hover at the art's bottom-right.
- Rows: 56pt, 48pt art, title white (green when it is the playing track),
  subtitle subdued, trailing duration/ellipsis; hover highlight on Mac.
- Chips: pill, grey at rest, green w/ black text selected (`DSChip`).
- Page headers (album/playlist/artist): gradient from artwork tint into `#121212`,
  big art with shadow, "Playlist"/"Album" micro label, huge title, meta line,
  then an action row: big green play button, shuffle, heart/add, download, more.
- Desktop (Mac) shell: black canvas, three rounded `#121212` panels with 8pt gaps
  — left "Your Library" panel, centre content, optional right panel (now playing
  / queue / lyrics) — and a full-width now-playing bar along the bottom
  (art+title+heart left; transport + seek bar centre; queue/lyrics/devices/volume right).
- Mobile (iPhone) shell: dark tab bar with Home / Search / Your Library
  (+ the app's other tabs), a floating rounded mini-player above it tinted by
  the artwork colour with a thin progress line, and a full-screen Now Playing with
  a vertical artwork-colour gradient, big art, title/artist left + heart right,
  scrubber, large transport with a white round play button, and cards
  (lyrics, queue, etc.) as you scroll down.

## Research to read first (in docs/ui-research/ at the repo root)
- `spotify-desktop-spec.md` / `spotify-mobile-spec.md` — layout & interaction spec (values tagged as estimates; use them as targets).
- `app-map-macos.md` / `app-map-ios.md` — inventory of every screen and control. Use it as your checklist: every control listed for your files must still exist after your change.
- `lazy-audit-macos.md` / `lazy-audit-ios.md` — usability/a11y findings. Fix the ones in your files while restyling.

## Must-fix rules from the audits
- **Never white on green.** Anything on `DS.Palette.accent` uses `DS.Palette.onAccent` (black in dark mode). Check `.borderedProminent` buttons, badges, swipe tints in your files — give them `.foregroundStyle(DS.Palette.onAccent)` or a custom style.
- Green as text only on dark surfaces.
- Hit targets ≥ 44pt on iOS, ≥ 32pt on Mac (`.contentShape` + frame).
- Every icon-only button has an `accessibilityLabel`; selected states get `.isSelected`; hover-only controls must also appear on keyboard focus and exist as `accessibilityAction`s.
- Keep Dynamic Type working: prefer `DS.Typeface` for big display text, but for body/row text use `.scaledFont(size:weight:)` from Theme.swift or text styles where practical.
- `.dsHover()` draws *behind* the view: if the view already has an opaque background, pass it as `rest:` instead (`.dsHover(rest: DS.Palette.surface)`), otherwise the hover is invisible.
- White text over bright artwork/colour tiles needs a dark wash or luminance-based colour (≥ 4.5:1).
- New user-visible strings must be localizable (`LocalizedStringKey` / `String(localized:)`) — but do NOT edit `Localizable.xcstrings` (merge conflicts); list every new string in your report and the coordinator adds them.
- iOS keeps all five tabs (Home, Explore, Radio, Library, Search).
- Mac right panel must stay a normal column, NOT `.inspector` (see the comment in the code about a crash loop).

## Building / verifying
Run `scripts/ui-check.sh mac` and `scripts/ui-check.sh ios` from the repo root
(your worktree's root). They compile without signing and print errors only. It
must end with no `error:` lines in **your** files. First build takes several
minutes; later builds are incremental. Run both platforms before reporting.

If an error is in a file you do not own and was not caused by you, mention it and
move on.

## Report
When done, reply with: files changed, what changed visually, any hook you added
outside your files, and the final build result for mac and ios.
Do **not** commit — the coordinator commits and merges.
