# BitChord macOS app map

Inventory of every macOS surface for the redesign. Read-only pass; no source changed.
Paths are relative to `AppleApp/Sources/`. Line numbers are where the item is defined.

**Coverage.** Read in full: `App/BitChordApp.swift` (scenes), `UI/MacShell.swift`, `UI/MacMiniPlayer.swift`, `UI/MacBrowseWindow.swift`, `UI/PlaybackCommands.swift`, `UI/NowPlaying/NowPlayingView+Mac.swift`, the mac parts of `UI/RootView.swift`, `UI/PlaybackPill.swift` (mac pill), `UI/Settings/SettingsView.swift`, `UI/ActionMenus.swift`. Settings rows were read via their `rows.row(...)` declarations and control grep. Other sheets were checked by their control labels (grep), not by reading full bodies. Treat those control lists as complete for labels, not for conditional states.

---

## 1. Scenes and windows

| # | Surface | Defined | How reached | Notes / style |
|---|---|---|---|---|
| W1 | Main window `Window("BitChord", id: "mac-main-window")` | `App/BitChordApp.swift:312` (scene), `:55` (`mainRoot`) | Launch, Dock click, `bitchord://` links | Default 1280×820, `.contentMinSize` resizable. Root = `RootView.macShell`. Min frame 860×600 (`RootView.swift:246`). |
| W2 | Browse window `WindowGroup(id: "mac-browse-window", for: MacBrowseWindowRoute)` | `App/BitChordApp.swift:330`; `UI/MacBrowseWindow.swift:6-41` | "Open in New Window" from search toolbar (`SearchView.swift:762-770`), song/shelf context menus (`ActionMenus.swift:968-972`), grid "open" (`Library/LibraryGridView.swift:110-115`) | 1000×760; min 700×560. Routes: `.detail`, `.search`, `.grid`. Empty route → "Nothing to Show" (`MacBrowseWindow.swift:38`). |
| W3 | Mini Player `Window("Mini Player", id: "mini-player")` | `App/BitChordApp.swift:341`; `UI/MacMiniPlayer.swift:10-167` | ⌥⌘M (Window menu), Mini Player button in menu bar popover (`MacMiniPlayer.swift:88`) | Hidden title bar, floating level, bottom-trailing default, 340 pt wide, not resizable. |
| W4 | Menu bar extra | `App/BitChordApp.swift:356-370` | Status item; shown when `menu_bar_player` is true (Settings ▸ Appearance ▸ Show Player in Menu Bar) | Window style, 300 pt wide, `MiniPlayerView(compact: true)`. Icon: `waveform` when playing, `music.note` otherwise (static, no pulse). |
| W5 | Settings `Settings { }` scene | `App/BitChordApp.swift:373-387` | ⌘, / app menu Settings (SwiftUI default), deep links via `SettingsDeepLinkOpener` (`App/SettingsDeepLink.swift:30-41`) | Unified toolbar style (`UnifiedTitlebar`, `MacShell.swift:277`). Min 560×720, ideal 620 (`Settings/SettingsView.swift:153`). |
| W6 | Dock menu | `UI/MacMiniPlayer.swift:231-245` (`applicationDockMenu`) | Right-click Dock icon | See §6. |

Scene-level modifiers on the main window (`BitChordApp.swift:57-63, 252-256`): `SettingsDeepLinkOpener`, `MacWindowAccountToolbar`, `MacTransportKeys`.

---

## 2. Main window shell (`RootView.swift`, `MacShell.swift`)

### 2.1 Layout

| Item | Defined | Contents / behaviour |
|---|---|---|
| Split view | `RootView.swift:453-504` (`macSplit`), `.navigationSplitViewStyle(.balanced)` | Sidebar column 200–320 pt (`:456`). Detail column hosts the nav stack, inspector and full player. |
| Sidebar | `RootView.swift:524-574` (`macSidebar`) | Scrolling list of `MacSidebarRow`s (translucent pill rows, `:980-1017`). Title "BitChord". |
| Detail | `RootView.swift:612-649` (`macDetail`) | Switch on `MacSide` (§2.3). |
| Pushed pages | `RootView.swift:467-479` | `NavigationStack` over `navigator.path`; `PushRoute` destinations; `.navigationBarBackButtonHidden(true)`. Each pushed page gets `MacPillInset` (`MacShell.swift:54-82`). |
| Inspector column | `RootView.swift:485-490`; `MacShell.swift:391-420` (`MacInspectorPane`) | 340 pt trailing column, shows `.lyrics` or `.queue` (`MacInspectorKind`, `MacShell.swift:21-30`). Dark mesh backdrop. Animated `.move(edge: .trailing)`. |
| Full player | `RootView.swift:499-501` → `NowPlayingView()` | Drawn in detail column when `appModel.nowPlayingPresented`; split-view sidebar collapses to `.detailOnly` (`RootView.swift:425-431`). Stack hidden (opacity 0, not removed) underneath. |
| Playback pill | `MacShell.swift:54-82` (`MacPillInset`), `PlaybackPill.swift:181-300` | Bottom safe-area inset on every page. Width cap 940 pt, 620 pt when window < 900 pt. |
| Compact nav bar | `MacShell.swift:86-126` (`MacCompactNavigationBar`) | Shown only when window < 900 pt, above the pill. Five icon buttons: Home (`house`), Explore (`safari`), Radio, Library (`music.note.list`), Search (`magnifyingglass`). Max width 325. Writes `appModel.requestedTab`. |
| Toast overlay | `RootView.swift:284-289` (`ToastHost`), `Toast.swift:144-230` | Top-level overlay; banner with optional action button; sheets for track log and confirmation (`Toast.swift:164-167`). |

### 2.2 Toolbar (titlebar)

| Item | Placement | Defined | Contents |
|---|---|---|---|
| History ◀ ▶ | `.navigation`, only when player closed | `RootView.swift:509-513`; `BrowseNavigation.swift:199-230` (`MacHistoryButtons`) | Back (⌘[, disabled when `!canGoBack`), Forward (⌘], disabled when `!canGoForward`). `.controlGroupStyle(.navigation)`. |
| Account | `.primaryAction`, id `bitchord.account` | `MacShell.swift:163-208` (`MacAccountToolbarButton`), `:40-49` (`MacWindowControls`) | Menu with one item: "Account and Profiles" (signed in) or "Sign In". Shows avatar (AsyncImage, 24 pt circle) or initials or `person.crop.circle`. Opens account sheet (see §8). |
| Downloads | `.primaryAction`, id `bitchord.downloads` | `MacShell.swift:337-354` (`MacDownloadsButton`) | `arrow.down.circle`. Toggles popover (420×520) with `DownloadManagerView` (§8). |
| Sidebar toggle | System (`SidebarCommands`) | `BitChordApp.swift:319` | Managed by `MacWindowToolbarView` (`RootView.swift:1031-1140`): hidden while player is up, relocated otherwise. |
| Search field + source switcher | `.primaryAction`, ids `bitchord.searchField`, `bitchord.searchSource` | `SearchView.swift:755-795` | Only on Search page when no page is pushed and player closed. |
| Open in New Window | `.primaryAction` | `SearchView.swift:758-772` | Visible when results exist. Opens `MacBrowseWindowRoute.search`. |
| Back / Full Screen (player) | `.navigation` (macOS 26: glass circles) | `NowPlaying/NowPlayingView+Mac.swift:69-94, 146-160`; `MacShell.swift:295-330` | Chevron-left "Back to Library" (⎋), full-screen toggle ⌃⌘F (`MacShell.swift:307`). |
| Player volume | `.primaryAction` | `NowPlayingView+Mac.swift:96-104` (`ToolbarVolumeSlider`, `PlayerControls.swift:50`) | Hidden when `hideVolumeBar`. |
| AirPlay route picker | `.primaryAction` | `NowPlayingView+Mac.swift:106-116` | `AirPlayRouteButton` (`PlayerControls.swift:107`). |
| Player window controls | `.primaryAction` | `NowPlayingView+Mac.swift:117, 126` | Account + Downloads (`MacWindowControls`). |
| Title | Removed in player (`toolbar(removing: .title)`) | `NowPlayingView+Mac.swift:60-64` | Player uses hidden toolbar background. |

Toolbar item identifiers `bitchord.account`, `bitchord.downloads`, `bitchord.searchField`, `bitchord.searchSource` are used by toolbar customisation and by the AppKit fix-up in `RootView.swift:1081-1130`. Keep them if the toolbar is rebuilt.

### 2.3 Sidebar rows (`RootView.swift:524-574`)

| Section | Row (title, SF Symbol) | Maps to `MacSide` / tab |
|---|---|---|
| (top) | Home (`house`) | `.home` |
| | Explore (`square.grid.2x2`) | `.explore` |
| | Radio (`dot.radiowaves.left.and.right`) | `.radio` |
| | Search (`magnifyingglass`) | `.search` |
| Library | Recently Played (`clock`) | `.recent` |
| | Artists (`music.mic`) | `.artists` |
| | Albums (`square.stack`) | `.albums` |
| | Songs (`music.note`) | `.songs` |
| | Subscriptions (`bell`) | `.subscriptions` |
| | Made for You (`person.crop.square`) | `.madeForYou` |
| | Downloads (`arrow.down.circle`) | `.downloads` |
| | On Device (`music.note.house`) | `.onDevice` |
| | Playlists (`music.note.list`) | `.playlists` |
| | WebDAV (`cloud`), only if `WebDavStore.shared.isConfigured` | `.webdav` |
| Playlists (only if signed in or playlists exist) | Liked Music (artwork, signed-in only) | `.playlist(id: "VLLM")` |
| | One row per user playlist (artwork thumbnail) | `.playlist(id:title:)` |

Header style: `.caption.weight(.semibold)`, secondary. Row: 20 pt icon, `.regular`/`.medium` title, 8 pt corner pill fill (`primary` 11%/6%).

### 2.4 Keyboard transport (window-wide)

`MacTransportKeys` (`MacShell.swift:364-385`), applied at `BitChordApp.swift:255`. Bare keys, no modifiers, ignored while editing text (`MacKeyboardInput.isEditingText`):
- Space → play/pause
- ← → previous / next track

---

## 3. Menu bar (commands)

Defined in `BitChordApp.swift:318-323`: `SidebarCommands()`, `PlaybackCommands`, `MiniPlayerCommands`, `UpdateCommands`. Plus SwiftUI's default Settings item and Window menu.

| Menu | Item | Shortcut | Defined | Action / state |
|---|---|---|---|---|
| App ▸ (after About) | Check for Updates… | — | `UI/MacUpdateManager.swift:41-47` | `MacUpdateManager.shared.checkNow()` |
| Edit | Undo / Redo | removed (`replacing: .undoRedo`) | `PlaybackCommands.swift:44` | Standard Edit kept for text fields. |
| View (after Sidebar) | Show Player | ⇧⌘P | `PlaybackCommands.swift:48-52` | Opens full player. |
| | Show Queue | ⌘U | `:54-58` | Opens player with Queue pane (or inspector if player closed: `RootView.swift:250-253`). |
| | Show Lyrics | ⌘L | `:60-64` | Same, Lyrics pane. |
| | Search | ⌘F | `:68-72` | `requestedTab = .search`, `focusSearch = true`. |
| | Sidebar (system) | ⌃⌘S (system) | `SidebarCommands` | |
| Controls | Play / Pause | ⌘P | `:81-85` | Disabled when no current track. Title flips. |
| | Next Track | ⇧⌘→ | `:87-89` | Disabled `!canPlayNext`. |
| | Previous Track | ⇧⌘← | `:91-93` | Disabled `!canPlayPrevious`. |
| | Seek Forward 10 Seconds | ⌥⌘→ | `:97-101` | Disabled when duration ≤ 0. |
| | Seek Backward 10 Seconds | ⌥⌘← | `:103-107` | Same. |
| | Skip to Best Part | ⇧⌘B | `:111-115` | Disabled `!showsBestPartPill`. |
| | Shuffle (toggle, checkmark) | ⇧⌘S | `:121-125` | |
| | Repeat Off / Repeat All / Repeat One (title = current mode) | ⇧⌘R | `:127-128`, `repeatTitle` `:240-246` | Cycles repeat. |
| | Volume Up | ⌘↑ | `:132-133` | +5 %. |
| | Volume Down | ⌘↓ | `:135-136` | −5 %. |
| Track | Play Next | — | `:149-152` | Current track; toast "Playing next". Hidden with "Nothing Playing" (disabled) if no current. |
| | Add to Queue | — | `:153-156` | Toast "Added to queue". |
| | Start Radio | — | `:157` | |
| | Like / Unlike (title from `SongRatingActions.likeTitle`) | — | `:162-164` | Signed in + has videoId. |
| | Dislike / Undislike | — | `:165-167` | Same. |
| | Add to Playlist… | — | `:168-170` | Opens `appModel.playlistPicker`. |
| | Download / Downloading… / Downloaded | — | `:175-178` | Disabled unless `canDownload`. |
| | Show Downloads | — | `:180` | Opens downloads popover. |
| | Nothing Playing (disabled) | — | `:182` | Empty state. |
| Go | Home | ⌘1 | `:187-188` | `requestedTab` |
| | Explore | ⌘2 | `:189-190` | |
| | Radio | — | `:191` | |
| | Library | ⌘3 | `:192-193` | |
| | Playlists | ⌘4 | `:194-195` | |
| | Downloads | ⌘5 | `:196-197` | |
| | Recently Played | — | `:203` | |
| | Songs / Albums / Artists | — | `:204-206` | |
| | Made for You / Subscriptions / On Device / WebDAV | — | `:207-210` | |
| | Replay | — | `:214` | `appModel.openReplay()` |
| | Listen Together | — | `:215` | `listenTogetherPresented = true` |
| File (after New) | Import from Spotify… | ⇧⌘I | `:221-226` | Switches to Playlists, opens Spotify import. |
| | Import Playlist File… | — | `:228-231` | Opens playlist file import. |

Mini Player (Window menu, after Window Arrangement): **Mini Player** ⌥⌘M (`MiniPlayerCommands`, `MacMiniPlayer.swift:174-183`).

---

## 4. Playback pill (mac) — `UI/PlaybackPill.swift`

Mac pill body `macOSPill` at `:181-300`. Glass rounded rect 18 pt, shadow. Thresholds on measured width: `tight` < 760 pt, `compact` < 860 pt (`:184-185`).

| Order | Control | Defined | Behaviour / state |
|---|---|---|---|
| 1 | Shuffle | `:188-191` | Accent when on. Toggles shuffle. |
| 2 | Previous | `:193-196` | Disabled `!canPlayPrevious`. |
| 3 | Play / Pause (or buffering spinner) | `:198-219` | Spinner while buffering, tap pauses; "Pause playback while loading". Disabled when no current. |
| 4 | Next | `:221-224` | Disabled `!canPlayNext`. |
| 5 | Repeat (cycles off/all/one; `repeat.1` icon in one mode) | `:226-239` | Accent when not off. |
| 6 | Party (listen together) | `:241` → `partyButton` `:528-561` | Person glyph; count badge when >1 member. In party → opens Party Members sheet; else opens Listen Together. |
| 7 | Now-playing slot | `:245-249` → `MacNowPlayingSlot` `:945-1010` | Artwork + title/artist. Tap opens full player (`:973`). Hover shows elapsed/remaining and scrub line (`SlotSeekLine` `:1012-1042`). |
| 8 | Like (star) | `:255` (hidden when `compact`) → `likeButton` `:603-615` | Disabled when no current. |
| 9 | Track actions (…) | `:257` → `playerActionsButton` `:574-584` | Native menu, `SongActionButtons` (§9). Disabled when no current. |
| 10 | Lyrics inspector toggle | `:260` → `inspectorToggle` `:302-319` | Icon `.bchLyrics`; accent when open; help "Show/Hide Lyrics". |
| 11 | Queue inspector toggle | `:261` | Icon `.bchQueue`; help "Show/Hide Queue". |
| 12 | Connect devices | `:262-267` (hidden when `tight`) → `connectButton` `:620-632` | Phone glyph; popover `ConnectDevicesSheet`. Accent when connected. |
| 13 | Volume | `:268-270` (hidden when `controller.hideVolumeBar`) → `volumeButton` `:358-396` | Hover or click opens popover (`volumePopoverContent` `:398-430`): mute toggle + `PillSlider` (120 pt). Click pins open. |
| 14 | AirPlay | `:271-275` | `AirPlayRouteButton`. |

Mac pill has no context menu (the long-press menu is iOS-only, `PlaybackPill.swift:102`).

---

## 5. Full player (macOS) — `NowPlaying/NowPlayingView*.swift`

Entered from: pill art/slot tap, ⇧⌘P, ⌘U, ⌘L, `bitchord://open-player`, pushing an artist/album from player credits.
Exit: chevron-left toolbar button (⎋), `appModel.nowPlayingPresented = false`.

| Item | Defined | Contents |
|---|---|---|
| Mac body | `NowPlayingView+Mac.swift:19-66` | Mesh backdrop; `CanvasBackdrop` (lyrics pane) or `FullArtworkBlurBackdrop`; landscape → `twoColumnPlayer`, else `portraitPlayer`. Forced dark scheme. |
| Landscape layout | `NowPlayingView+Layouts.swift:186-232` (`twoColumnPlayer`), `:234-338` (`wideTwoColumnPlayer`, mac constants at `:235-239`) | Left: artwork stage, credits row, sung-line strip (when lyrics pane closed), position controls, transport, action pill, output caption (iOS only). Right: Up Next (`UpNextPane`) or lyrics (`desktopLyricsPane`) when a pane is open. |
| Pane switcher | `Layouts.swift:340-356` | Two toggle glyphs, bottom-trailing: Lyrics (`.bchLyrics`), Up Next (`.bchQueue`). Tapping the open pane returns to main. |
| Lyrics options | `Layouts.swift:358-371` (button `wand.and.stars`, "Lyrics options", top-trailing when lyrics open) | Opens `lyricsToolsSheet` (`:373-406`, 350×280): Change Lyrics Source, Adjust Lyrics Timing, Backdrop section (Animated Backdrop toggle, Backdrop Blur slider 0–60, only if canvas URL exists), Done. |
| Transport | `NowPlayingView+Transport.swift:182-243` | Previous, Play/Pause, Next; repeat/shuffle in action pill. |
| Position controls | `NowPlayingView+Transport.swift:16` (`positionControls`) | Seek bar, times (toggle total/remaining via `show_total_duration`). |
| More (…) | `NowPlayingView+Transport.swift:254-279` → `NowPlayingMorePopover` (`ActionMenus.swift:198`) | Popover, see §9. |
| Action pill | `NowPlayingView+Pills.swift:89` (`actionRowPill`) | Pane-dependent pill: queue modes (shuffle, repeat, autoplay, automix) in Queue pane; output/party/mixing/music-video/automix toggles elsewhere. Shared with iOS. |
| Credits row | `NowPlayingView+Pills.swift:17` (`creditsRow`) | Title (crawls if long), artist credits (tap to open artist), album (tap to open album). Like button `:66-74`. |
| Lyrics pane | `NowPlaying/LyricsPane.swift` (`desktopLyricsPane` in `Stage.swift:43`) | Synced lines; context menu "Add/Remove from Share" (`LyricsPane.swift:198`); "Choose a Source…", "Retry" alignment; share-card format menu (Standard / Story 9:16), "Save to Photos", "Export a timed lyric video". |
| Up Next pane | `NowPlaying/UpNextPane.swift:16` | Queue rows (drag reorder via `QueueReorderDelegate` `:1015`), search (`Search queue` `:772`), Select All / Done / Select / Add all to playlist / Find Music (`:80-131`), Undo (`:408`), per-row context menu (`:580-599`), section expand. Empty state "Find Music" (`:131`). |
| Output / Pipeline / Speed sheets | `NowPlayingView.swift:135-200` | See §8. |
| Keep awake | `NowPlayingView.swift:134`, `KeepAwakeModifier` `:421` | IOKit power assertion while `keep_screen_on`. |

---

## 6. Mini player, menu bar extra, Dock menu — `UI/MacMiniPlayer.swift`

### 6.1 `MiniPlayerView` (`:10-167`), used by W3 (`compact: false`, 340 pt) and W4 (`compact: true`, 300 pt)

| Control | Defined | Visible in | Notes |
|---|---|---|---|
| Artwork (56 pt) | `:104-124` | both | Tap → activate app, open full player. Placeholder `music.note` when nothing playing. |
| Title + explicit mark | `:22-30` | both | "Not Playing" when empty. |
| Artist | `:31-34` | both | "Pick something to play" when empty. |
| Like (star / star.fill) | `:38-45` | both | Only when a track is current. Help "Like"/"Remove from Liked". |
| Now-singing line | `:53-68` | compact only | Lyric line under title, `TimelineView` at 0.25 s. Accessibility "Now singing". |
| Progress slider | `:126-148` | both | Mini slider, seek; elapsed left, −remaining right. Disabled when duration ≤ 0. |
| Previous / Play-Pause / Next | `:71-79`, `transportButton` `:150-160` | both | Play glyph is pause while playing or buffering. Disabled when no track and empty queue. |
| Open BitChord | `:83-86` | compact only | Activates and brings main window front. |
| Mini Player | `:88` | compact only | `openWindow(id: "mini-player")`. |
| Window Behavior ▸ "Keep BitChord open when windows close" (toggle, `mac.closeToTray`) | `:92-96` | compact only | `macwindow` menu. |

### 6.2 Menu bar extra
Hosts `MiniPlayerView(compact: true)` (`BitChordApp.swift:356-370`). Icon is static `waveform` / `music.note`.

### 6.3 Dock menu (`MacAppDelegate.applicationDockMenu`, `:231-245`)
Track title — artist (disabled, only if current) · separator · Play/Pause · Next · Previous.

### 6.4 App delegate behaviour (`:186-229`)
- Close last window: terminates only if `mac.closeToTray` is off.
- On main-window close: pauses if `stop_music_on_close` (excludes mini player and any window titled "Settings").
- Dock click: re-shows the first main-capable window.

---

## 7. Browse window (`UI/MacBrowseWindow.swift`)

`MacBrowseWindowView` (`:16-41`) wraps a `NavigationStack` with a `PushRoute` destination.

| Route | Renders | Source |
|---|---|---|
| `.detail(browseId, title)` | `DetailView` (album/artist/playlist page) | `ActionMenus.swift:968-972`, `DetailView` |
| `.search(query, scope, source)` | `SearchView` | `SearchView.swift:762-770` |
| `.grid(title, items)` | `LibraryGridView` | `Library/LibraryGridView.swift:110-115` |
| `nil` | "Nothing to Show" (`ContentUnavailableView`, `macwindow` icon) | `MacBrowseWindow.swift:37-38` |

The browse window does not add `MacPillInset` or the playback pill; its pages share the same environment objects (controller, app model, auth, toast, party) as the main window.

---

## 8. Sheets, popovers, alerts and confirmation dialogs (mac-reachable)

### 8.1 Presented from the main window root (`RootView.swift`)

| Surface | Trigger (state) | Defined | Controls |
|---|---|---|---|
| Onboarding | first run (`onboardingPresented`) | `RootView.swift:103` → `OnboardingView.swift` | Onboarding steps (sheet on Mac). |
| YT Music login | `auth.loginPresented` | `RootView.swift:115-133` → `YtMusicLoginView.swift` | Frame 720×640. Close; "Use This Session"/"Use This Profile"; "Sign in another way"; "Choose another profile"; "Review Profile on Google". |
| Playlist picker | `appModel.playlistPicker` | `RootView.swift:134` → `ActionMenus.swift:1130` | Privacy picker (Private/Unlisted/Public), Create, search, select rows, Cancel, Add / Add to N. |
| Replay | `appModel.replayPresented` | `RootView.swift:148` → `ReplayView.swift` | Replay stories; share sheet (`ReplayView.swift:197`). |
| Listen Together | `appModel.listenTogetherPresented` | `RootView.swift:157` → `ListenTogetherView.swift` | See §8.3. |
| Party members | `appModel.partyMembersPresented` | `RootView.swift:163` → `PartyMembersSheet.swift` | Done, Leave, Manage party. |
| Automix models offer | `automixModelsPresented` | `RootView.swift:173` → `AutomixModelsSheet.swift` | Not Now, Download Models. |
| Detail page sheet | `appModel.pendingDetail` | `RootView.swift:179-196` | `DetailView`, Close (cancellation). Frame 720×640. |
| Alert: "Only 5 playlists can be pinned" | `pinLimitAlert` | `RootView.swift:197-202` | OK. |
| Alert: Rename Playlist | `appModel.playlistRename` | `RootView.swift:203-208` → `RenamePlaylistAlert` (`ActionMenus.swift:1307`) | Save, Cancel. |
| What's New | `whatsNew.entries` non-empty | `RootView.swift:228-233` → `ReleaseHistory.swift:73` | Done. |
| Toast track log / confirmation | `ToastHost` | `Toast.swift:164-167` | `TrackLogSheet` (`ActionMenus.swift:1407`: Close, Copy); `ConfirmationDialog` (`ActionMenus.swift:1333`: confirm + Cancel). |

The iOS-only update alert and sheet (`RootView.swift:209-227`) are not presented on Mac; Mac updates use `MacUpdateManager`.

### 8.2 Player-level sheets (`NowPlayingView.swift:135-200`)

| Surface | Defined | Controls |
|---|---|---|
| Audio Pipeline | `:135` → `AudioPipelineSheet.swift` | Close; Playback Diagnostics; AirPlay / Audio Output / Volume rows. Diagnostics sheet at `AudioPipelineSheet.swift:165` (→ `DiagnosticReportsView`). |
| Audio Output | `:149` → `OutputDeviceSheet` (`UI/AudioPipelineSheet.swift:840`) | Output device list. |
| Listen Together | `:173` | See §8.3. |
| Lyrics Options | `:176`, sheet `lyricsToolsSheet` (`Layouts.swift:373`) | See §5. |
| Lyrics Offset | `:187` → `LyricsOffsetSheet.swift` | Lyrics offset: minus, plus, Reset, Done. |
| Lyrics Provider | `:191` → `LyricsProviderSheet.swift` | Per-track provider list: Found / Nothing found / Searching / Waiting / In use / "Provider blocks third-party apps"; Search again; Done. |
| Speed & Pitch | `:197` → `SpeedPitchSheet.swift` | Speed and Pitch steppers (minus/plus), Reset, Done. |
| Sing / vocal reduction | `NowPlayingView+Lyrics.swift:67` → `SingControlSheet` (`UI/SingControlSheet.swift:10`) | Vocal-reduction control, Done (`:70`). |
| Lyric video export | `LyricsPane.swift:487` → `LyricShareVideoExportView.swift` | Save video, Try Again, Cancel. Alert "Save Video" (`:111`). |
| Share card save alert | `LyricsPane.swift:388` | OK. |

### 8.3 Listen Together (`ListenTogetherView.swift`, `ListenTogetherSheets.swift`)
Controls: Done, Sign in, Join existing, Party code field, Party server editor (Save, Remove server), Party size (increase/decrease), Nickname, Invite (Share invite, Copy code, QR code), Leave the party, Remove participant, Not now. Sheets at `ListenTogetherView.swift:113, 149, 168`.

### 8.4 Settings-level sheets
- Discord login `Settings/SettingsView.swift:213` → `DiscordLoginView.swift`: Close, Done.
- Automix models `:218` → `AutomixModelsSheet.swift`: Download Models, Verify, Retry, Remove, Discard, Continue in Background, Download anyway, Done, Close.
- Login `:212` (shares `YtMusicLoginView`).
- Account sheet: `MacShell.swift:217` → `AccountProfileSheet.swift:11` (frame 420×520). Sign In, Sign Out (confirm), Switch Channel, Listening as this channel, Refresh Channels, Add Another Account, Account & Settings, Settings.
- Profiles sheet `AccountProfileSheet.swift:447`; sub-sheet `:544`.
- Audio pipeline `AudioSettingsPageView.swift:76`; Spotify import `SpotifyLibraryView.swift:41`; Connect devices popover `PlaybackPill.swift:264`, sheet `:926` (iOS).
- Updates page release sheet `UpdatesSettingsPage.swift:59` → `ReleaseHistory`/`UpdateSheet`: What's New, Open Mac Updater, Download DMG, Copy source URL.
- Diagnostic reports `DiagnosticReportsView.swift`: Show in Finder, Clear Diagnostic History.

### 8.5 Library and source sheets
| Surface | Defined | Controls |
|---|---|---|
| Downloads manager popover (420×520) | `MacShell.swift:337-354` → `DownloadManagerView.swift` | Refresh, Cancel All, Clear finished jobs, Clear Stream Cache, Clear downloads on this device, Retry All Failed, per-job Retry / Cancel / Remove / Delete, search field. |
| Downloads: delete all | `Library/DownloadsView.swift:163`, `:685` (confirm), alert `:696` (WebDAV upload summary) | Confirm / Cancel. |
| Clear local library | `Library/OnDeviceView.swift:63` (confirm) | Confirm / Cancel. |
| Clear song cache | `CachedSongsView.swift:54` (confirm) | Clear All; per-row Remove from Cache. |
| Playlist privacy | `DetailView.swift:130` (confirm) | Private / Unlisted / Public / Cancel. |
| Rename playlist | `DetailView.swift:121` (alert) | Title field, Save, Cancel. |
| Playlist import alert | `Library/SavedPlaylistsView.swift:280` | OK. |
| Delete playlist | `Library/SavedPlaylistsView.swift:385-395` (context menu) | Delete Playlist (destructive). |
| Spotify import | `Library/LibraryView.swift:132`, `Library/SavedPlaylistsView.swift:248` → `SpotifyImportSheet.swift` | Cancel, Load Playlist, Language picker, Save on This Device Instead. |
| Playlist file import | `Library/SavedPlaylistsView.swift:258` (`importDraft` sheet) | Import. |
| Home customise | `Library/HomeView.swift:52` → `HomeLayoutEditor.swift` | Cancel, Done/Save layout. |
| Source editor | `SourcesView.swift:154` → `SourceEditorSheet.swift` | Cancel, Protocol picker, Address, Route picker (Direct / Custom proxy / Use app proxy), Allow local network sources, Automatically renew temporary URLs, Test, Save. |
| WebDAV editor | `SourcesView.swift:157` → `WebDavSettingsSheet.swift` | Test Connection, Save, Disconnect, Close, Cancel. |
| Global proxy | `SourcesView.swift:160` → `GlobalProxySheet.swift` | Enable global proxy, Protocol (HTTP only), Save, Cancel. |
| Sources alert/confirm | `SourcesView.swift:163-176` | Alert and confirmation dialog for source changes (labels: Remove addon, Enable …, Cancel). |
| WebDAV conflict | `WebDavLibraryView.swift:129` | Conflict sheet (buttons not read). |
| SMB | `SMBLibraryView.swift` (toolbar only) | |
| Song info | `SongInfoSheet.swift` (`songInfoSheetHost`, `:47`) | Close, Retry; credits list. |
| Track log | `ActionMenus.swift:1407` | Close, Copy. |
| Speed & Pitch, Lyrics Offset, etc. | §8.2 | |

### 8.6 Popovers on Mac
| Popover | Anchor | Defined |
|---|---|---|
| Volume | Pill volume button | `PlaybackPill.swift:387` |
| Connect devices | Pill Connect button | `PlaybackPill.swift:264` → `ConnectDevicesSheet.swift:9` |
| Downloads | Titlebar Downloads button | `MacShell.swift:349` |
| More (…) in player | Transport more button | `NowPlayingView+Transport.swift:267` → `ActionMenus.swift:198` |

---

## 9. Context menus and action menus

| Menu | Defined | Surfaces | Actions |
|---|---|---|---|
| `SongActionButtons` | `ActionMenus.swift:6-196` | Song rows, pill track-actions menu (`PlaybackPill.swift:587`), queue row "…" (`UpNextPane.swift:965`), shelf card (`ActionMenus.swift:931`) | Play, Play Next, Add to Queue, Start Radio, Like/Unlike, Dislike/Undislike (signed in), Add to Playlist…, Remove from Playlist (in playlist), Convert to Audio, Revert to Original, Upgrade Quality, Upload to WebDAV, Open Album, Song Info…, Sleep timer submenu (`SleepTimerMenu` `:1278`), Track Log…, download row (Cancel / Retry / Delete / Download). |
| `NowPlayingMorePopover` | `ActionMenus.swift:198-550` | Mac player More (…) popover | Like/Unlike, Dislike, Share, Upgrade Quality, Convert to Audio, Revert to Original, Play Next, Add to Queue, Start Radio, Add to Playlist…, Remove from Cache, Open Album, Open <credit>, Open Artist, Song Info…, Skip to Best Part, Track Log…, Sleep timer (15/30/45/60 min, Stop after this track, Cancel timer), Speed & Pitch…, Lyrics Offset…, Audio Output…, Audio Pipeline…. |
| `NowPlayingMoreMenuContent` | `ActionMenus.swift:551-` | iOS Menu variant; not instantiated on Mac (`NowPlayingView+Transport.swift:281`). | Same set. |
| `BrowseActionButtons` | `ActionMenus.swift:946-1025` | Album/artist/playlist cards | Play, Play Next, Add to Queue, Open in New Window, Open, Shuffle, Pin / Unpin, Rename Playlist…, Save to Library. |
| `ShelfCardActionButtons` | `ActionMenus.swift:931` | Shelf cards | Song actions or browse actions. |
| `CollectionDownloadActions` | `ActionMenus.swift:1067` | Album/playlist pages | Download, Cancel, Delete Download. |
| Up Next row | `UpNextPane.swift:580-599` | Queue rows | Select / Deselect, Move Earlier, Move Later, Remove. |
| Lyrics line | `LyricsPane.swift:198-199` | Lyric rows | Add to Share / Remove from Share. |
| Playlist row (Playlists page) | `Library/SavedPlaylistsView.swift:385-395` | Playlist rows | Delete Playlist. |
| Account row | `AccountProfileSheet.swift:381-` | Channel rows | Switch Channel, Remove, etc. |
| Saved accounts | `Settings/ManageAccountsView.swift:40` | Account rows | Remove from This Device. |
| Cached songs | `CachedSongsView.swift:93-` | Cache rows | Remove from Cache, Reorder. |
| Detail page actions menu | `DetailView.swift:330-` (`detailActionsMenu`) | Playlist/album/artist page toolbar `...` | Share, Open in YouTube Music (artist), Pin / Unpin to Library, Rename Playlist (owned playlists), Playlist Privacy… (`:369-380`), further items not read. |
| Dock menu | `MacMiniPlayer.swift:231-245` | Dock icon | See §6.3. |
| Mini player window behavior | `MacMiniPlayer.swift:92-96` | Menu bar popover | Keep BitChord open when windows close. |

Note: the pill long-press context menu (`PlaybackPill.swift:102`, quick queue) is iOS-only.

---

## 10. Settings (`UI/Settings/`) — Mac window

Window: `SettingsView.swift:125-150` (`regularSplitView`, unified titlebar, history back/forward). Search field (`searchable`) at `:610-613` (Mac uses placement default). Sidebar is `SettingsSplitView.swift` (sections list + detail). Empty state "No Settings" (`SettingsSplitView.swift:62`). Footer links: GitHub, Developer, Discord, Licenses (`SettingsView.swift:512-540`). Section enum `:305-337`.

Search results header "N results" and "Nothing matches" (`ContentUnavailableView.search`, `:596`).

Alerts on the screen: High refresh rate warning (`:155-160`, Cancel / Turn On), Clear Song Cache (`:161-171`, Cancel / Clear Cache), Clear Image Cache (`:172-180`, Cancel / Clear Cache). Local folder picker: `fileImporter` on iOS (`:181`); on Mac `LocalLibrary.chooseFolder()` (`Settings/SettingsView+Storage.swift:58-63`).

### 10.1 Sections and rows

Mac-only rows are marked **[mac]**. iOS-only rows are marked **[ios]**. Everything else is shared.

| Section (`SettingsView.swift:305`) | Rows (defined at) | Control / destination |
|---|---|---|
| **Sources** | Sources (`SettingsView.swift:457`) | PushLink → `SourcesView`: Add Source…, Manage, Enable, Edit source, Move Up/Down, Remove addon, Set Up, Check again, Try again, Copy Share Link, Global Proxy, WebDAV, Track Length Tolerance, Reorder. |
| **Account & Integrations** | Account & Integrations (`Settings/SettingsView+Account.swift:13`) | PushLink → `AccountIntegrationsView`: Sign Out (confirm), Rich Presence toggle, Lead with the song, Customise the card, Status picker (Online/Idle/DND/Invisible), Activity type (Listening/Playing/Watching/Competing), Swap title/artist, First/Second button toggles, Dismiss info, Scrobble Tracks, Now Playing, Sign Out of Last.fm, Authorise Last.fm, Track artist / Album artist picker. |
| | Manage accounts (`ManageAccountsView.swift`) | Remove from This Device (context & button, confirm), Refresh Channels, Sign in. |
| | Resonance (`ResonanceSettingsView.swift`) | Verify, Disconnect Resonance (confirm). |
| | Listen together (`SettingsView+About.swift:126`) | PushLink → `ListenTogetherView` (party server, Sign in). |
| | Spotify Canvas (`:141`) | PushLink → `SpotifyCanvasSettingsView` (`ActionMenus.swift:1479`): sp_dc cookie field, Auto-hide motion art toggle, Prefer Spotify catalogue toggle. |
| **Sound & Quality** | Pages (`SettingsView+AudioQuality.swift:20-44`): Source Quality, Sound Processing, Current Output, Technical Audio & DAC | PushLink → `AudioSettingsPageView`. Controls per item in `AudioSettingsCatalog.swift:26-85`: Sources, On Wi-Fi, On Mobile Data (quality picker), YouTube Music Codec, Sound Mode, Clarity Preset, Clarity Mix, Loudness Normalization, BitChord spatial effect, Equalizer, Dolby Atmos, Requested Quality, Decoded Audio, Output Device, Active Processing, Audio Pipeline (sheet `AudioSettingsPageView.swift:76`), Output Precision **[mac]: PCM 16 + Float 32; [ios]: Float 32 only** (`AudioSettingsPageView.swift:241-260`), Match Source Sample Rate, Bit-perfect Output **[mac]** (`:260-265`), Prefer USB DAC. |
| | Download over Wi-Fi Only (`SettingsView+AudioQuality.swift:57`) | Toggle. |
| | Export Compatible Downloads (`:65`) | Toggle. |
| | Quality pickers (On Wi-Fi, On Mobile Data, Download quality) (`:20-44`, generic row builder `:93-110`) | Mac branch uses an inline `Picker` (`:94-100`); iOS branch not read. |
| **Downloads & Storage** | Folder (`Settings/SettingsView+Storage.swift:12-30`) | Choose / Change folder button → on Mac `LocalLibrary.chooseFolder()` (`:58-63`). |
| | Forget Folder (`:31`) | Button. |
| | Filter Non-Music Audio (`:47`) | Toggle. |
| | Song Cache Limit (`:88`) | Cache-size control (type not read); Unlimited toggle (`:111-112`). |
| | Show Cached Songs in Library (`:123`) | Toggle. |
| | Clear Song Cache (`:131`) | Button → alert. Shown under "Free Storage" section. |
| | Clear Image Cache (`:145`) | Button → alert. |
| | Download section (`SettingsView+AudioQuality.swift:47-110`) | Download over Wi-Fi Only, Export Compatible Downloads, quality row. |
| **Playback** | Single-Click to Play **[mac]** (`SettingsView+Playback.swift:14-24`) | Toggle `mac_single_click_play`. |
| | Crossfade (`:31`) | Slider. |
| | Automix (`:45`) | Toggle. |
| | Phrase Length (child, `:54`) | Picker. |
| | Smart Sequencing (child, `:68`) | Toggle. |
| | Mix on Skip (child, `:77`) | Toggle. |
| | LoopMix (child, `:88`) | Toggle. |
| | Skip Silence (`:109`) | Toggle. |
| | Trim Leading and Trailing Silence (`:118`) | Toggle. |
| | Skip Non-Music Segments (`:126`) | Toggle. |
| | Non-music Segments (child, `:133`) | Picker. |
| | Show Music Videos (`:140`) | Toggle. |
| | Play Music Videos over Cellular (child, `:148`) | Toggle. |
| | Diagnostic Reports (`:152`) | PushLink → `DiagnosticReportsView`. |
| | Playback Speed (`:155`) | Slider. |
| | Best Part (`:166`) | Toggle. |
| | Play Alongside Other Apps **[ios]** (`:177-189`) | Toggle. |
| | Show Stats for Nerds (`:190`) | Toggle. |
| | Stop Converting Video Songs to Audio (`:198`) | Toggle. |
| | Prefer Music Only (`:209`) | Toggle. |
| | Offline Playback (`:217`) | Toggle. |
| | Automix Performance (`:281`) | PushLink picker. |
| | Automix Models (`:295`) | PushLink → `AutomixModelsSheet` page. |
| | Misc: Play Next on Swipe (`SettingsView+About.swift:56`), Don't Repeat Songs in Current Session (`:66`), Show Queue History (`:100`), **Stop When Backgrounded [mac]** (`:108-116`), **Stop Music on Close [mac]** (`:117-125`) | Toggles. |
| **Appearance** | App icon (`SettingsView+Appearance.swift:13`) | PushLink → `AppIconPicker` (grid of icon options; **[mac]** sets Dock icon, `AppIconPicker.swift:34-115`). |
| | Appearance (`:17-30`) | Picker: System / Light / Dark. |
| | Reduce Animation (`:31`) | Toggle. |
| | Reduce Dynamic Blur (`:39`) | Toggle. |
| | Full-Screen Cover Art (`:48`) | Toggle. |
| | Legacy Mesh Gradient (`:56`) | Toggle. |
| | Animated Cover Art (`:64`), child Play Animated Cover over Cellular (`:73`) | Toggles. |
| | Artist Signatures (`:77`) | Toggle + Wikimedia URL field. |
| | Synced Lyrics (`:108`) | Toggle. |
| | Lyrics on Player (`:116`) | Toggle. |
| | Hide Lyrics Preview (`:124`) | Toggle. |
| | Keep Screen Awake (`:135`) | Toggle. |
| | Show Total Duration (`:146`) | Toggle. |
| | Blur Unfocused Lyrics (`:158`) | Toggle. |
| | Translation Language (`:162`) | PushLink → `LyricsLanguageSheet`. |
| | Prefer Word-Synced Lyrics (`:170`) | Toggle. |
| | Lyrics Sources (`:178`) | PushLink → `LyricsSourcesView` (Remove Key, Reset to Default, reorder). |
| | Show Player in Menu Bar **[mac]** (`:193`) | Toggle `menu_bar_player`. |
| | Hide Volume Bar, Hide Song Status, Hide Status Bar in Player, App Language (`SettingsView+About.swift:74-154`) | Toggles / picker. |
| | **Performance** (`:201-232`): High Performance Mode (`:202`, warning alert), Refresh Rate picker (`:225-228`). |
| **Your Data & Backup** | Replay (`SettingsView+About.swift:13`) | Toggle / open. |
| | Work Out Genres (`:27`) | Button. |
| | Backup & Restore (`:37-40`) | PushLink → `BackupSettingsView` (`Sources/Backup/BackupSettingsView.swift:21`); controls not read. |
| **Advanced Options** | Smart Version Alignment (`SettingsView+About.swift:177`) | Toggle. |
| | Automix Performance / Automix Models (`SettingsView+Playback.swift:280-300`) | As above. |
| | Performance (see Appearance) | |
| **About & Updates** | Version & Updates (`SettingsView+About.swift:207-209`) | PushLink → `UpdatesSettingsPage`: Check for Updates, Update Channel picker, What's New, Open Mac Updater; **[mac]** `MacUpdateSettings` (`MacUpdateManager.swift:49-`): Check for updates automatically, Download and install updates automatically. |
| | Open-source licenses (`:192-196`) | PushLink → `LicenseAcknowledgementsView`. |
| | Footer (`SettingsView.swift:512-540`) | Version text; links GitHub, Developer, Discord; Licenses. |

Also a "Stop Music on Close" and "Stop When Backgrounded" pair exists only on Mac (see above).

---

## 11. Empty, loading and error states

Shared helpers: `EmptyStateView` (`UI/Common.swift:452`, icon + title + subtitle + optional button), skeletons (`Common.swift:367-450`, `FeedViews.swift:490/532/1006`, `Library/HomeView.swift:249/557`, `Library/ExploreView.swift:224`, `RadioView.swift:477`, `DetailView.swift:1689`), `RadioMessageState` (`RadioView.swift:491`), `ContentUnavailableView` (5 uses below).

| Screen | State | Text / control | Defined |
|---|---|---|---|
| Home | Loading | skeleton | `Library/HomeView.swift:249` |
| Home | Error | "Your feed couldn't load" + Retry | `Library/HomeView.swift:172-176, 214` |
| Explore | Empty | "Nothing to explore right now" | `Library/ExploreView.swift:43-47` |
| Explore | Error | Retry | `ExploreView.swift:47` |
| Explore | Loading | `MoodTileSkeleton` | `ExploreView.swift:224` |
| Radio | Loading | `RadioLoading` | `RadioView.swift:477` |
| Radio | Error | "Retry" (RadioMessageState) | `RadioView.swift:60` |
| Library Recently Played | Error | Retry | `Library/LibraryLandingView.swift:96-100` |
| Local music (Downloads page) | Empty | "No local music", "Scan a folder to see your own files here.", button "Scan a Folder" | `Library/DownloadsView.swift:583-589` |
| Library Albums/Artists | Error / Empty | Retry; EmptyStateView ×3 | `Library/UnifiedAlbumsView.swift:48-52, 188-201`, `Library/UnifiedArtistsView.swift:48-52, 188-202` |
| Made for You | Empty / Error | EmptyStateView + Retry | `Library/MadeForYouView.swift:44-78` |
| Downloads | Empty | EmptyStateView | `Library/DownloadsView.swift:583` |
| On Device | Empty | "No local music" | `Library/OnDeviceView.swift` |
| Home chips / shelves | Error / Empty | "Couldn't load" + Retry; "Nothing here yet" | `Library/HomeChips.swift:235-247, 278` |
| Playlists | Empty | EmptyStateView ("This playlist is empty") | `DetailView.swift:245-253` |
| Playlist / album detail | Error | "Couldn't load" + Retry | `DetailView.swift:101` |
| Detail | Skeleton | `DetailSkeleton` | `DetailView.swift:1689` |
| Search | Empty (no query) | "Search your library" | `SearchView.swift:1059-1066` |
| Search | No results | "No results" "Nothing found for …" | `SearchView.swift:881` |
| Search | Unavailable | "Search unavailable" (`searchError`) | `SearchView.swift:883` |
| Search (library scope) | No results | "Nothing in your library for …" | `SearchView.swift:1082` |
| Search (sources) | Unavailable / No addons / No results | "Sources unavailable", "No addons yet", "Nothing in your sources for …" | `SearchView.swift:1229-1254` |
| Search categories | Retry | Retry | `SearchView.swift:1830` |
| Search | Loading | `FeedSkeleton` / SkeletonGrid | `FeedViews.swift:1006`, `:490` |
| Search results (paged) | Load-more failure | Retry (context not read) | `SearchView.swift:2212` |
| Downloads manager | Empty / search | "No downloads match …" | `DownloadManagerView.swift` |
| Download job | Failed | Retry | `DownloadManagerView.swift:75, 205` |
| Now Playing lyrics | Loading / no source / retry | "Choose a Source…", "Retry" | `NowPlaying/LyricsPane.swift:249-267` |
| Song info | Loading / error | "Loading song info…", "YouTube did not answer for this track.", Retry | `SongInfoSheet.swift:82-100` |
| Track log | Empty | "The engine has not logged anything…" | `ActionMenus.swift:1416-1419` |
| Mac browse window | Nil route | "Nothing to Show" | `MacBrowseWindow.swift:38` |
| Settings | No results | "No Settings" / `ContentUnavailableView.search` | `Settings/SettingsSplitView.swift:62`, `SettingsView.swift:596` |
| Manage accounts | Empty | "Sign in to add a Google account." | `Settings/ManageAccountsView.swift:31-34` |
| Pill | Buffering | spinner replaces Play/Pause | `PlaybackPill.swift:198-209` |
| Pill / Mini | Nothing playing | "Not Playing", "Music you start appears here", "Pick something to play" | `PlaybackPill.swift:490, 500`; `MacMiniPlayer.swift:24, 31` |
| Toast | Playback error | Toast banner from `controller.lastError` | `RootView.swift:300-303` |
| Accounts | Signed out | "Sign In" label | `MacShell.swift:178` |

---

## 12. Mac-only code gates (`#if os(macOS)` / `#else` on Mac)

Files with a Mac branch (non-exhaustive for imports-only gates):
- `App/BitChordApp.swift` (scenes, commands, delegate, toolbars)
- `App/SettingsDeepLink.swift`, `App/InnertubeStreamResolver.swift`
- `UI/RootView.swift` (macShell, MacSide, MacSidebarRow, MacWindowToolbar)
- `UI/MacShell.swift` (whole file), `UI/MacMiniPlayer.swift` (whole file), `UI/MacBrowseWindow.swift` (whole file), `UI/MacUpdateManager.swift`, `UI/MacKeyboardInput.swift`
- `UI/PlaybackPill.swift` (macOSPill, MacNowPlayingSlot, volume popover, SlotSeekLine)
- `UI/NowPlaying/NowPlayingView.swift` (macOS body, sizes), `NowPlayingView+Mac.swift` (whole), `NowPlayingView+Layouts.swift:235-240, 403`, `NowPlayingView+Transport.swift:255` (moreMenu popover)
- `UI/Settings/SettingsView.swift` (mac settings window, `:26-29, 119-154, 673-727`), `SettingsView+Appearance.swift:192` (menu bar toggle), `SettingsView+About.swift:108-125` (stop-when options), `:227`, `SettingsView+Playback.swift:14-24` (single-click), `SettingsView+Storage.swift:58` (folder picker), `SettingsView+AudioQuality.swift:94` (picker), `AudioSettingsPageView.swift:241-265` (PCM 16, bit-perfect), `AppIconPicker.swift:34-115` (Dock icon)
- `UI/ActionMenus.swift`, `UI/Library/*`, `UI/SearchView.swift:755-795` (macToolbar), `UI/DetailView.swift` (shared, toolbar placement)

`PlaybackCommands.swift` has no `#if`, but is only used under the macOS `.commands` (`BitChordApp.swift:320`).

---

## 13. Redesign risk notes

1. **Toolbar identifiers and fix-up.** `RootView.swift:1022-1140` (`MacWindowToolbarView`) reconfigures NSToolbar items by identifier (`bitchord.account`, `bitchord.downloads`, sidebar toggle). Changing the titlebar layout needs this updated.
2. **Bare-key shortcuts.** Space and ← → are handled on the window (`MacShell.swift:364-385`), not as menu keys, so text fields keep typing. Preserve that.
3. **Close behaviour.** `MacAppDelegate.mainWindowWillClose` (`MacMiniPlayer.swift:205-214`) identifies the main window by `canBecomeMain` and by title containing "Settings". A retitle or a new window type can break it.
4. **Player is in the same window.** Full player = `NowPlayingView` inside the detail column; the split view's sidebar is collapsed while open (`RootView.swift:425-431`). Its toolbar items are separate (`NowPlayingView+Mac.swift:69-127`).
5. **Menu-only features.** Replay, Listen Together, Import, Show Queue/Lyrics are reachable only from the Go/File/View menus and from the pill; keep those paths when moving controls.
6. **Mac-only Settings rows.** Single-Click to Play, Stop When Backgrounded, Stop Music on Close, Show Player in Menu Bar, PCM 16, Bit-perfect Output, App icon (Dock). Check any redesign still exposes these on Mac.
7. **Not verified in this pass.** Full bodies of: `AccountProfileSheet`, `ListenTogetherView`/`Sheets`, `SourcesView`, `SourceEditorSheet`, `AudioPipelineSheet`, `DetailView` toolbar, `HomeView`/`ExploreView`/`RadioView` content, `SearchView` results internals, `LyricsPane` internals, `UpNextPane` internals, `OnboardingView`, `ReplayView`. Their control lists above come from label grep and may miss conditional or icon-only controls.
