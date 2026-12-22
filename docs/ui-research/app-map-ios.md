# BitChord iPhone / iPad UI map

Read-only inventory of the iOS/iPadOS SwiftUI UI, produced to guarantee no functionality is lost in a redesign. Source root: `AppleApp/Sources/`. macOS-only branches (`#if os(macOS)`) and `Mac*.swift` files are excluded.

Columns: **Item** (type or visible name), **file:line** (declaration), **Reached via** (trigger, navigation value, or binding), **Controls / actions** (labels as written in code, and what they call), **Visual style** (one line).

Coverage: RootView (iOS), IPadSidebar, BitChordApp, onboarding, welcome wall, sign-in capture, PlaybackPill, PlayerLayout, ActionMenus, sheets, toasts, Common helpers, NowPlaying/*, NowPlayingActivityAttributes, Widget, Library/*, Search, Detail, shelves, Spotify import/library, Settings/*, sources (WebDAV/SMB), downloads, diagnostics, sign-in/login screens, Listen Together and party, feed, radio, replay and recap, video theater.

Line numbers reflect the tree at the time of mapping (branch `spotify-style-ui`).

## Tabs (iPhone, compact width)

Declared at `RootView.swift:789-805` (`tabShell`, `else` branch of `sizeClass == .regular`). Style `.sidebarAdaptable` (807); system tab bar; on iOS 26 `.tabBarMinimizeBehavior(.onScrollDown)` (1175).

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Home tab | RootView.swift:790-792 | Tab selection (`tabBinding` to `RootPage.tab(.home)`); `HomeView(feed: homeFeed)` | Tap selects; re-tap has no action | System tab bar; `house.fill` |
| Explore tab | RootView.swift:793-795 | Tab selection; `ExploreView()` | Tap selects | System tab bar; `square.grid.2x2.fill` |
| Radio tab | RootView.swift:796-798 | Tab selection; `RadioView()` | Tap selects | System tab bar; `dot.radiowaves.left.and.right` |
| Library tab | RootView.swift:799-801 | Tab selection; `LibraryView()` (no locked section) | Tap selects; `libraryPlaylists`/`library` raw values fold here via `resolvedTab` (899-912) | System tab bar; `square.stack.fill` |
| Search tab (`role: .search`) | RootView.swift:802-804 | Tab selection; `SearchView()`; re-tap bumps `searchFocusTrigger` (894-896) | Tap selects; re-tap on Search focuses field; arriving on Search (phone) sets `focusSearch` (239) | Trailing search tab, system bar; `magnifyingglass` |

## iPad sidebar (regular width)

Declared at `RootView.swift:698-788` (`.tabViewStyle(.sidebarAdaptable)`, 807; `.tabViewCustomization`, 808). Sidebar row labels built by `sidebarLabel` (688-694): `SidebarSymbols.pair` (IPadSidebar.swift:243), idle outline 0.85 alpha label, active filled tint `Theme.accentPlatformColor`, rendered 28pt, symbol point 20 regular, original rendering; system sidebar.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Sidebar Home row | RootView.swift:703-709 | Sidebar selection; `HomeView(feed:)` + `historyStack` + `iPadPlaybackChrome` | Select row | `house.fill` sidebar row, system sidebar |
| Sidebar Explore row | RootView.swift:710-716 | Sidebar selection; `ExploreView()` | Select row | `square.grid.2x2.fill` |
| Sidebar Radio row | RootView.swift:717-723 | Sidebar selection; `RadioView()` | Select row | `dot.radiowaves.left.and.right` |
| Library group (sidebar-only overview) | RootView.swift:724-739 | `TabSection("Library")`; programmatic destination via `openLibraryShelf` env (729-732); sidebar-only, hidden by default | Group button; `sidebarGuard.onLibrary` resets Library history on tap when sidebar collapsed (811-814, 852-855) | System section header "Library" |
| Recently Played row | RootView.swift:741-747 (`librarySections`, 397) | Sidebar selection; `librarySection(.libraryYouTube)` = `LibraryView(lockedSection: .youtube)` | Select row | `clock` |
| Artists row | RootView.swift:398 | Sidebar selection; `LibraryView(lockedSection: .artists)` | Select row | `music.mic` |
| Albums row | RootView.swift:399 | Sidebar selection; `LibraryView(lockedSection: .albums)` | Select row | `square.stack` |
| Songs row | RootView.swift:400 | Sidebar selection; `LibraryView(lockedSection: .songs)` | Select row | `music.note` |
| Subscriptions row | RootView.swift:401 | Sidebar selection; `LibraryView(lockedSection: .subscriptions)` | Select row | `bell` |
| Made for You row | RootView.swift:402 | Sidebar selection; `LibraryView(lockedSection: .madeForYou)` | Select row | `person.crop.square` |
| Downloads row | RootView.swift:403 | Sidebar selection; `LibraryView(lockedSection: .downloads)` | Select row | `arrow.down.circle` |
| On Device row | RootView.swift:404 | Sidebar selection; `LibraryView(lockedSection: .ondevice)` | Select row | `music.note.house` |
| Library > Playlists row | RootView.swift:405 | Sidebar selection; `LibraryView(lockedSection: .playlists)` | Select row | `music.note.list` |
| WebDAV row (only if `WebDavStore.shared.isConfigured`) | RootView.swift:748-754 | Sidebar selection; `librarySection(.libraryWebDav)` | Select row | `cloud` |
| Search row (`role: .search`) | RootView.swift:756-762 | Sidebar selection; `SearchView()`; the search role places it in the bar | Select row | `magnifyingglass`; system search role |
| Playlists section (dynamic rows) | RootView.swift:766-787 | `TabSection("Playlists")`; one row per `sidebarPlaylists` (loaded 351-369); rows are `.tabPlacement(.sidebarOnly)`; selection refused by guard and routed to `openSidebarPlaylist` (865-871) | Select a playlist row: pushes `DetailView` on Library > Playlists; each row shows its own artwork | Artwork 26pt rounded (SidebarArtwork.side 26, r5); Liked Music tile gradient + `hand.thumbsup.fill`; fallback `music.note.list` |
| Sidebar footer | IPadSidebar.swift:72-97; mounted RootView.swift:822 | `.tabViewSidebarBottomBar` | `TopBarAccountButton()`; name text "Account"/"Not signed in" (non-interactive); gear button sets `appModel.settingsPresented = true` (IPadSidebar.swift:84-86), accessibility label "Settings" | Row HStack spacing 10; gear `gearshape` 17 medium, 36x36 `ProfileCircleButtonStyle`; name subheadline medium, primary when signed in, secondary otherwise |

## Sheets, covers and alerts (root, `RootView.body`)

All attached in `RootView.swift:79-289`. Presentation is by `Binding` to `AppModel` or `AuthController` flags; defaults unless noted.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Onboarding (first run) | RootView.swift:99-101 (`fullScreenCover`) | `onboardingPresented`, set 700 ms after launch when not yet done, not signed in and queue empty (87-97); `onDismiss` calls `onboardingDismissed` (67-71) | `OnboardingView { loginAfterOnboarding = true }`; not swipe-dismissable | Full-screen, forced dark |
| YouTube Music login | RootView.swift:115-133 (`sheet`, NavigationStack) | `auth.loginPresented` (set by onboarding and Settings) | `YtMusicLoginView` (defined elsewhere, not read); `onCaptured` calls `auth.accept`, `onDismiss` clears flag | Default sheet |
| Playlist picker | RootView.swift:134-139 (`sheet(item:)`) | `appModel.playlistPicker` | `PlaylistPickerView(request:)` (defined elsewhere) | Default sheet |
| Download manager (iOS) | RootView.swift:141-146 | `appModel.downloadManagerPresented` | `DownloadManagerView()` | Default sheet |
| Replay | RootView.swift:148-153 | `appModel.replayPresented` (via `openReplay`) | `ReplayView()` | Default sheet |
| Listen Together | RootView.swift:157-162 | `appModel.listenTogetherPresented` (also set by invite link, BitChordApp.swift:284-287) | `ListenTogetherView()` inside NavigationStack | Default sheet |
| Party members | RootView.swift:163-169 | `appModel.partyMembersPresented` (set from player) | `PartyMembersSheet()` with `PartyStore.shared` | Default sheet |
| Automix models offer (first run) | RootView.swift:173-178 | `appModel.automixModelsPresented` (set by `offerAutomixModelsIfNeeded`, BitChordApp.swift:526-536) | `AutomixModelsSheet(onDecline:)`; decline calls `appModel.declineAutomixModels()` (persists "not now") | Default sheet |
| Pending detail page | RootView.swift:179-196 (`sheet(item:)`, NavigationStack) | `appModel.pendingDetail` (deep links, artist/album from player on Mac, cold-start link) | Toolbar "Close" (cancellation action, 187-189) sets `pendingDetail = nil`; `DetailView(browseId:initialTitle:)` | Default sheet |
| Pin-limit alert | RootView.swift:197-202 (`alert`) | `appModel.pinLimitAlert` | Button "OK" (cancel role) | System alert, title "Only 5 playlists can be pinned" |
| Rename playlist alert | RootView.swift:203-208 (`alert`) | `appModel.playlistRename != nil` | `RenamePlaylistAlert()` (defined elsewhere) | System alert, title "Rename Playlist" |
| App update alert (iOS) | RootView.swift:210-225 (`alert(presenting:)`) | `updateChecker.available != nil`; set by `UpdateChecker.pollOnce` (BitChordApp.swift:139, 242) | Button "Update with \<signer\>" (only if `IOSUpdateLink.url` resolves) opens URL, else falls to details; "View Update" sets `updateDetails`; "Later" (cancel) dismisses. Message: "BitChord \<label\> is available. Use the same signing team and bundle ID to keep your data." | System alert |
| Update details sheet (iOS) | RootView.swift:226 (`sheet(item:)`) | `updateDetails` set by "View Update" or failed open | `UpdateSheet(release:)` (defined elsewhere) | Default sheet |
| What's New sheet | RootView.swift:228-233 | `!whatsNew.entries.isEmpty` (`WhatsNewCenter.checkAfterLaunch`, BitChordApp.swift:137); dismiss clears entries | `WhatsNewSheet(entries:)` (defined elsewhere) | Default sheet |
| Settings (cover, not a sheet) | RootView.swift:328-349 (`contentStack`; ZStack swap, no modal) | `appModel.settingsPresented`: from iPad footer gear (IPadSidebar.swift:85), from `settings` deep link (BitChordApp.swift:258-261); tab shell fades to opacity 0 and hit testing off (333-334) | NavigationStack with `SettingsView(embedded: true)`; toolbar "Back" button (340-344) sets `settingsPresented = false` | Covers the whole shell in place; no sheet chrome |
| Now Playing (player cover) | RootView.swift:317-323 (`NowPlayingTakeover`, 1498-1508, `fullScreenCover`) | `appModel.nowPlayingPresented`; zoom transition from `NowPlayingZoom.sourceID` ("now-playing") in `nowPlayingZoom` namespace | `PlayerNavigationStack` (1512-1529) wrapping `NowPlayingView()` (defined elsewhere); `songInfoSheetHost` attached (RootView.swift:82; 1519) | Full-screen zoom transition; navigation bar hidden (1520) |
| Toast host | RootView.swift:284-289 (`overlay`) | Always mounted; `ToastCenter` shows `controller.lastError` as `.failure` (300-303) | Not interactive per se; shows notices | Overlay at the top of the tree |

## Navigation destinations (page stacks)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Pushed iPad page (`PushRoute`) | IPadSidebar.swift:29-48 (`PageHistoryStack`, `.navigationDestination(for: PushRoute.self)` at 36-43) | Any `historyStack` tab root; `PathNavigator` path; shows `TopBarLeadingItems` (42) and hides the bar's back button (41) | Back is via top-bar history controls and edge swipe (UINavigationController gesture delegate, IPadSidebar.swift:59-67) | Standard navigation bar; `.id(route.id)` |
| Player's pushed detail page | RootView.swift:1521-1525 (in `PlayerNavigationStack`) | `BrowseDestination.detail` from `appModel.playerPath` (`showPageFromPlayer`, BitChordApp.swift:601-612); artist credit and album title in player | System back returns to the player; `DetailView(browseId:initialTitle:)` | Standard navigation bar, nav bar hidden at root only |
| Library > Playlists sidebar push | RootView.swift:865-871 (`openSidebarPlaylist`) | Playlist sidebar row tap | Pushes `DetailView` onto Library > Playlists history; selection set to `libraryPlaylists` | Standard pushed page |

## Toolbar items (iOS)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Settings back | RootView.swift:339-345 | Inside the Settings cover | `Button` with `Label("Back", systemImage: "chevron.left")` (topBarLeading) sets `settingsPresented = false` | Leading nav bar chevron |
| Detail "Close" | RootView.swift:186-190 | Pending detail sheet | "Close" (cancellationAction) sets `pendingDetail = nil` | Text button in sheet nav bar |
| iPad search expanded (tab bar hidden) | RootView.swift:1475 (`iPadPlaybackChrome`) | `appModel.iPadSearchExpanded` | No control; hides the tab bar while the search pill is open (`toolbar(.hidden, for: .tabBar)`) | Tab bar removed |

## Playback pill and mini player hooks (iOS)

The pill itself (`PlaybackPill`, `PlaybackAccessory`'s content) is defined elsewhere; these are the mounts. The iOS app has no mini-player window (the `MiniPlayerWindow` and `MenuBarExtra` are macOS-only, BitChordApp.swift:341-371). Mounted once on the shell at RootView.swift:823 (`PlaybackPillMount`).

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| `PlaybackPillMount` (dispatcher) | RootView.swift:1144-1210 | `.modifier(PlaybackPillMount())` at RootView.swift:823 | Picks mount per size class and iOS version | Per mount below |
| iPhone bottom accessory (iOS 26+) | RootView.swift:1171-1201, 1268-1278 (`tabViewBottomAccessory`; `isEnabled: !keyboardUp` on 26.1+), content `PlaybackAccessory` 1455-1461 | Always on iPhone iOS 26+; tab bar minimizes on scroll down (1175) | Pill controls are defined in `PlaybackPill` (elsewhere); placement `.inline` when minimized | System tab-bar accessory (Liquid Glass), full width |
| Keyboard-up pill | RootView.swift:1245-1261 | Shown when keyboard is up and `KeyboardPillPlacement` is not `.suppressed` (1246); rides above the field when stacked | Pill controls (elsewhere); `chromeGlass(in: Capsule())`; horizontal padding 10, bottom 8 plus lift | Capsule glass; move-from-bottom plus opacity transition, 0.25 s smooth |
| iOS < 26 fallback pill | RootView.swift:1280-1290 (`fallbackMount`) | iPhone on iOS before 26 | Pill controls (elsewhere) | `safeAreaInset(.bottom)`; max width 720; padding 10 h, 8 bottom |
| iPad per-tab pill | RootView.swift:1467-1494 (`iPadPlaybackChrome`) | Every tab root on iPad via `.modifier(iPadPlaybackChrome())` | Pill controls (elsewhere); no toggle here | `safeAreaInset(.bottom)`; content-sized max 620 pt, padding 10 h, 8 bottom |
| Native search field probe | RootView.swift:1306-1448 (`NativeSearchFieldProbe`, `UIViewRepresentable`) | Overlaid with pill on iPhone iOS 26+ (1177-1192) | No controls; `allowsHitTesting(false)`; reports focused `UISearchTextField` frame | Invisible (clear, not opaque) |
| Keyboard pill placement logic | KeyboardPillPlacement.swift:18-55 (`resolve`) | Consumed by `keyboardPillPlacement` (RootView.swift:1219-1230) | Returns `.rest`, `.stacked(lift:)` (spacing 6, top margin 8), or `.suppressed` | Lifts pill above a bottom-anchored search field; stands down when no room |

## Context menus and swipe actions

None in the scope files. The iOS pieces in scope (`RootView`, `IPadSidebar`, `BitChordApp`, `OnboardingView`, `WelcomeArtworkWall`, `SignInNavigation`, `SignInCapture`, `KeyboardPillPlacement`) declare no `contextMenu` or `swipeActions`. Row menus live in feature views outside this scope.

## Onboarding (first run)

`OnboardingView.swift`, presented as the `fullScreenCover` at RootView.swift:99. Two steps, `step` 0 and 1 (line 21). Forced dark scheme (78); interactive dismiss disabled (79). Compact layout is a scrolling column at max width 480 (87-105); wide (width at least 700) is a leading hero beside a black 0.54 glass panel with radius 28 and white 0.16 stroke (110-138). Rose accent `#FA2D57` / `#FF6F86` (41-44).

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| OnboardingView (root) | OnboardingView.swift:15-80 | First-run gate (RootView.swift:87-97); `requestLogin` closure from RootView | Hosts both steps; `finish()` sets `done` and dismisses (370-373) | Full-bleed; scrim black 0.29 (wide) / 0.16 (compact) (55) |
| Artwork wall backdrop | OnboardingView.swift:52 (`WelcomeArtworkWall()`) | Always, behind content | None (hidden from accessibility, hit testing off; WelcomeArtworkWall.swift:95-97) | Full-bleed album-art wall, tilted, drifting; see WelcomeArtworkWall section |
| Bottom shade | OnboardingView.swift:297-311 | Always | None (accessibility hidden) | Gradient clear to rose 0.12 to rose 0.50 to black 0.86 to black 0.95 |
| Hero header | OnboardingView.swift:146-168 | Both steps and both layouts | None | Wordmark `bchLogo` 40x27 plus "BitChord" title2 bold; heading largeTitle bold white with shadow |
| Step 0: name page | OnboardingView.swift:189-229 (`namePage`) | `step == 0` (default) | `TextField("Your name (optional)")`; submit label `.next` calls `saveNameAndContinue` (218-219); live "Hello, \<name\>" line (191-199); footnote "Friends see this when you Listen Together. You can change it later in Settings." | 16 pt vertical padding; white 14% fill, radius 16; stroke white 28%, becomes 65% 2 pt when focused |
| Step 0 controls | OnboardingView.swift:257-264 | `step == 0` | "Continue" (`saveNameAndContinue`: sets party nickname if non-empty, `step = 1`); "Skip" (clears name, `step = 1`), hint "Continue without a name" | Primary white capsule; Skip plain, white 72%, callout |
| Step 1: connect page | OnboardingView.swift:233-247 (`connectPage`) | `step != 0` | Copy only: "Connect your YouTube Music account" and "Bring your library, playlists and mixes with you, and start a Listen Together party with friends." | Title2 bold white; body white 82% |
| Step 1 controls, signed in | OnboardingView.swift:266-267 | `step == 1` and `auth.signedIn` | "Start Listening" (`finish`) | Primary white capsule |
| Step 1 controls, signed out | OnboardingView.swift:268-285 | `step == 1` and not signed in | "Sign in with Google" (`requestLogin()` then `finish()`; RootView then opens the login sheet); "Continue as Guest" (`finish`), hint "You can sign in later from Settings"; "Back" (`step = 0`) | Primary capsule; Guest plain white 72% callout; Back plain white 50% callout |
| Primary button | OnboardingView.swift:316-327 (`primaryButton`) | Used by all primary actions | Runs the closure passed in | White capsule (`.white`), headline rose `#FA2D57` text, padding 15 v, shadow black 25% r14 y6; press scale 0.97 (331-337) |
| Page dots | OnboardingView.swift:339-350 | Always | None; accessibility label "Step X of 2" | Capsules: active 20x7 white, inactive 7x7 white 35% |

## Sign-in prompts and states

`SignInNavigation.swift` and `SignInCapture.swift` hold no views; they feed the YouTube Music login sheet (`YtMusicLoginView`, defined elsewhere, not read). Their user-visible text is listed here.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Login prompt (state-driven) | SignInCapture.swift:226-236 (`LoginFlow.prompt`) | Shown when `captureFailedMessage`, `refusal`, Music origin or off-origin host is set (`navigating`, 192-202) | Strings: "Choose your profile using the avatar, then tap Use This Profile to finish signing in to BitChord." / "Finish signing in and selecting your profile, then tap Use This Profile." | Prompt line in the login sheet (styling in YtMusicLoginView, not read) |
| Refused-navigation message | SignInNavigation.swift:81-88 (`Refusal.summary`) | Non-web scheme (`notAWebPage`) or unreadable URL (`unusable`) | "That link opens another app. It is blocked, so your sign-in keeps its place here." / "That link could not be read, so it is blocked." | Same prompt line |
| Off-sign-in host advice | SignInNavigation.swift:142-145 (`offSignInHostAdvice`) | Page loaded on a host outside Google's sign-in (`signInDomains`, 120) | "**\<host\>** is not part of Google's sign-in. Go back to keep signing in." (or "This page is not part of Google's sign-in." when no host) | Same prompt line; markdown bold host |

## Launch and deep-link triggers (`BitChordApp.swift`)

Declared in `BitChordApp.swift:325-327` (`WindowGroup { mainRoot }`). `mainRoot` is `RootView()` with environment injection (55-65). These are the triggers that reach UI above; no controls of their own.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Launch task | BitChordApp.swift:69-213 | Scene `.task` on first appear | Starts update poll (139), What's New check (137), Automix offer after 1 s (186-189), Discord connect; onboarding gate lives in RootView (87-97) | None (no UI) |
| Deep links (`onOpenURL`) | BitChordApp.swift:257-290 | Any `bitchord://` URL | `settings` link opens Settings (258-261); `open-player` shows player, `screen=lyrics` opens lyrics (270-277); invite link opens Listen Together with `pendingPartyInvite` (284-287); music links play, open page, or search (288-289) | None |
| Scene phase | BitChordApp.swift:214-251 | `scenePhase` changes | Background: stops playback if the setting is on; foreground: update poll, flush scrobbles | None |
| Handoff continue | BitChordApp.swift:304-307 | `onContinueUserActivity` for playback handoff | None; resumes playback | None |
| Automix models offer | BitChordApp.swift:526-536; triggered from 186-189 | Once per install unless declined (`automix_models_prompt_dismissed_v2`) | Presents RootView sheet (173-178) | None |
| What's New | BitChordApp.swift:137; RootView.swift:228-233 | `WhatsNewCenter.checkAfterLaunch` | Presents sheet | None |

## Empty, loading and error states (in scope)

No `ContentUnavailableView`, `ProgressView` or retry button exists in the scope files. The states below are the ones present.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Sidebar playlist artwork placeholder | RootView.swift:776-780 | Playlist row before its artwork loads (`loadSidebarPlaylists`, 351-369) | None | Generic `music.note.list` symbol in the 26 pt slot |
| Sidebar playlists cleared | RootView.swift:352-355 | Not signed in or not regular width | None; the Playlists section is empty | Section not shown |
| Playback error | RootView.swift:300-303 | `controller.lastError` non-empty | No retry; toast only | Toast at top (ToastHost, 288) with `.failure` kind |
| Update without install link | RootView.swift:214-221 | `IOSUpdateLink.url` returns nil | Only "View Update" and "Later" offered; no install button | System alert |
| Artwork wall offline or loading | WelcomeArtworkWall.swift:440-606 (`RecordSleeveArtwork`); 293-296 (`image(for:)`) | Chart feed unreachable or tile still downloading | None; generated record sleeves show in place of artwork, no spinner | Procedural sleeves (vinyl, bauhaus, duotone, sunburst, rings, equalizer) over 8 palettes; cross-fade 0.45 s when a cover arrives |

## Decorative artwork wall (onboarding background)

`WelcomeArtworkWall.swift:62-102`. Purely decorative; accessibility hidden; hit testing off. Feed comes from Apple's public top-songs chart (`fetchChartArtwork`, 375-386). No controls.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Artwork wall | WelcomeArtworkWall.swift:62-102 | Inside `OnboardingView` (OnboardingView.swift:52) | None | 1.45x by 1.55x oversize grid, rotated 9 degrees 3D plus -6 degrees, columns drift 16 to 28 pt/s; column count 3 to 7 by width (112-157); tile radius 0.23 of side; Reduce Motion stops drift |


# iPhone/iPad UI inventory: pill, sheets, menus, shared helpers (fragment 2)

Scope: iOS branches only. `#if os(macOS)` blocks are skipped. Paths are under `AppleApp/Sources/UI/`. Where a presenter lives outside this file set, "host outside scope" is noted.

## Mini player / playback pill

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| PlaybackPill (root view) | PlaybackPill.swift:15 | Mounted by root layout (host outside scope); `inline` flag (line 18) selects the iOS 26 tab-bar-minimized variant | Delegates to `iOSPill`; `connectPresented` state (line 29) drives the iPad Connect sheet | Container only; see rows below |
| iOSPill mini player bar | PlaybackPill.swift:67-165 | Body on iOS (line 35) | Whole bar: tap, vertical pull, horizontal swipe, long press, transport buttons | HStack 12pt spacing; 12h/8v padding (4v inline); 8h/4v inline; `.contentShape(.rect)` |
| Tap target: open Now Playing | PlaybackPill.swift:73-85 | Button tap; a11y label from `miniPlayerAccessibilityLabel` (508), hint "Opens Now Playing" | Sets `appModel.nowPlayingPresented = true`; label is title, artist, plus "Starred"/"Not starred" | `.buttonStyle(.plain)`; 10pt spacing (8 inline) |
| Swipe / pull gesture | PlaybackPill.swift:115-164 | `DragGesture(minimumDistance: 10)`; axis locked after 10pt | Vertical up past 36pt held or flicked: haptic `.tap` and opens Now Playing. Horizontal 72pt+: left = Next (`.skipNext`, `controller.next()`), right = Previous (`.skipPrevious`, `controller.previous()`). Both blocked by `PartyStore.controlsLocked` (haptic `.tap` only) and by `canPlayNext`/`canPlayPrevious` | Pill follows finger at half rate (`pillPullLift`, max 72pt, line 62); springs back (0.38 / 0.86) |
| Long-press quick queue menu | PlaybackPill.swift:102; `quickQueueMenu` 747-805 | `.contextMenu` on the pill | Up to 4 upcoming rows "Title — Artist" (calls `controller.playQueueItem(at:)`); "Nothing Queued" (disabled, when empty); "Clear Up Next" (destructive, `controller.clearUpcoming()`); "Skip to Best Part" (flame.fill, when `showsBestPartPill`); "Queue" (list.bullet, sets `last_player_screen` QUEUE and opens player); "Lyrics" (quote.bubble, sets LYRICS); "Open Player" (arrow.up.left.and.arrow.down.right) | System context menu |
| Compact transport (iPhone) | PlaybackPill.swift:807-845 (`buttons`) | Inline in the pill when width is compact | Play/Pause (`togglePlayPause`, `.pause`/`.resume` haptic; a11y "Pause"/"Play"; spinner while buffering); Next (a11y "Next"; disabled when `controlsLocked`); party button (not when inline) | Play icon `scaledFont` 20 semibold, 40x40 (34 inline); Next 19 semibold; `.buttonStyle(.plain)`; Next dims to primary 0.3 when locked |
| Regular-width leading transport (iPad) | PlaybackPill.swift:847-900 (`padLeadingTransport`) | Used when `horizontalSizeClass == .regular` | Previous "backward.fill" (a11y "Previous"); Play/Pause (spinner when buffering); Next "forward.fill" (a11y "Next") | 15/18/15pt semibold glyphs in 34x34 frames; primary foreground |
| Regular-width trailing controls (iPad) | PlaybackPill.swift:902-937 (`padTrailingControls`) | iPad only | Like (`likeButton`); ellipsis Menu (`playerActionsButton`); Lyrics (bchLyrics; sets LYRICS, opens player); Queue (`queueButton`, sets QUEUE); Connect (`connectButton`, sheet `ConnectDevicesSheet()` at line 926); AirPlay (`AirPlayRouteButton`, a11y "AirPlay"); party button | 6pt spacing; 15pt icons in 32x32; secondary foreground; AirPlay 22pt inside 32 frame |
| Party (listen together) button | PlaybackPill.swift:528-561 (`partyButton`); `partyHelp` 565-569 | Pill button (compact: not inline; iPad: trailing) | In a party: sets `appModel.partyMembersPresented` (member list). Not in one: sets `appModel.listenTogetherPresented`. Badge shows member count when >1 | `person.2.fill` 15 semibold in 32x32; accent when in party, else secondary; count badge: 9pt bold white in accent capsule, offset (4,-2) |
| Playback actions menu (ellipsis) | PlaybackPill.swift:574-599 (`playerActionsButton`, `playerActionItems`, `playerActionLabel`) | Menu tap; disabled when `controller.current == nil` | Menu body is `SongActionButtons(entry: current, showSleepTimer: false)` (see ActionMenus rows) | `ellipsis` 15 semibold, 32x32, secondary, `contentShape(Circle())` |
| Like (star) button | PlaybackPill.swift:603-615 (`likeButton`) | iPad trailing cluster; also used by SongRow context | Toggles `controller.toggleLike()`; a11y "Like"/"Remove from Liked"; disabled with no current track | `star`/`star.fill` 15 semibold, 32x32; accent when liked, else secondary |
| Connect devices button | PlaybackPill.swift:620-632 (`connectButton`) | iPad trailing; sheet at 925-928 | Sets `connectPresented`, which presents `ConnectDevicesSheet()` (defined outside scope) | `iphone` / `iphone.radiowaves.left.and.right` (connected) 15 semibold; accent when connected |
| Queue button | PlaybackPill.swift:634-650 (`queueButton`) | iPad trailing | Sets `last_player_screen` QUEUE; opens Now Playing | bchQueue 16pt in 32x32; secondary |
| Artwork / placeholder | PlaybackPill.swift:459-485 (`artworkOrPlaceholder`) | Left of pill | Display only; tap is the parent button | 40pt (30 inline), 8pt continuous corner, white 0.10 0.5pt stroke; `VideoSurface` wrapper; placeholder = quaternary 0.6 fill with bchMusicNote |
| Title/artist text | PlaybackPill.swift:487-506 (`info`) | Next to artwork | Display. Title callout semibold (or "Not Playing"), explicit mark, artist subheadline secondary (hidden inline; placeholder "Music you start appears here") | Title `.primary`; "Not Playing" state uses secondary; `lineLimit(1)` |
| Pill surface (chrome) | PlaybackPill.swift:665-679 (`chromeFill`); `MiniPlayerChrome` 702-735 | Background of the pill | Display. Reduce Transparency or `reduce_dynamic_blur` gives primary 0.12 fill. iOS 27 compact: no chrome (system accessory glass). iOS 26 compact: clear. Else `.ultraThinMaterial`. iPad regular: systemBackground 0.55 plus regularMaterial, capsule, white 0.12 stroke, shadow 12/5 at 0.18 | Capsule shape |
| Progress hairline | PlaybackPill.swift:682-693 (`progressHairline`) | Overlay at bottom of pill | Display only (no hit testing). Progress = position / duration | 2pt tall capsule, `.tertiary` fill |
| Now Playing zoom source | PlaybackPill.swift:1101-1113 (`NowPlayingZoomSource`) | Modifier on pill | No UI. Sets the `matchedTransitionSource` for Now Playing zoom | n/a |
| Empty / nothing playing state | PlaybackPill.swift:460-506 | Shown whenever `controller.current == nil` | Title "Not Playing" (secondary), artist "Music you start appears here", placeholder art, play button disabled unless buffering | Same pill; secondary text |

## Player layout (shape rules)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| PlayerLayout enum | PlayerLayout.swift:21-163 | Used by Now Playing layout code (host outside scope) | No UI. Constants and predicates only: landscape min width 560, compact height 440, max widths 1100/1280/1440, gutters 30/20, portrait artwork fitting, full-bleed rules | n/a |

## Song actions, context menus, and the more menu (ActionMenus.swift)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SongActionButtons (track menu) | ActionMenus.swift:6-191 | `songContextMenu` on SongRow (liftPreview); pill ellipsis menu (PlaybackPill:589, showSleepTimer false) | "Play" (play.fill, `controller.play([entry], at:0)`); "Play Next" (toast "Playing next:"); "Add to Queue" (toast "Added to queue:"); "Start Radio" (`playRadio`). Signed in with videoId: "Like"/"Remove Like" (star); "Dislike"/"Undo Dislike" (hand.thumbsdown); "Add to Playlist…" (sets `appModel.playlistPicker`); "Remove from Playlist" (destructive, only when `playlistOwned`) opens confirmation. Current track only: "Convert to Audio" (`playSongVersion`), "Revert to Original", "Upgrade Quality" (arrow.up.to.line). Non-local: download row. WebDAV: "Upload to WebDAV" (arrow.up.doc; toast progress and result). "Open Album" (square.stack). `OpenArtistAction`. "Song Info…" (info.circle; when supported). `ShareLink` "Share" (music.youtube.com URL). `SleepTimerMenu` (when shown). "Track Log…" (debug only) | System context menu; SF Symbol icons; dividers between groups |
| Remove from Playlist confirmation | ActionMenus.swift:42-62 | Destructive menu row | `toast.requestConfirmation`: title "Remove from playlist?", confirm "Remove from Playlist"; runs `LibraryActions.removeFromPlaylist`; failure or success toast | Rendered by ToastHost sheet (see Toast rows) |
| Download row (track) | ActionMenus.swift:143-190 (`downloadRow`) | Inside SongActionButtons, non-local tracks | State-dependent: "Cancel Download" (xmark.circle; while queued/running); "Retry Download" (arrow.clockwise; failed; Wi-Fi-only refusal toast); "Delete Download" (trash, destructive; confirmation "Delete the download?" / "Delete Download"); "Download" (arrow.down.to.line; `SongRatingActions.startDownload`) | Menu rows |
| NowPlayingMoreMenuContent | ActionMenus.swift:551-750 | Inside a SwiftUI `Menu` in Now Playing (host outside scope); cross-platform | Top ControlGroup (signed in with videoId): Like/Remove Like (star), Dislike/Undo Dislike (hand.thumbsdown), Share (icon-only). Otherwise "Share". Current track: "Upgrade Quality" (sparkles), "Convert to Audio" (music.note), "Revert to Original" (arrow.uturn.backward). "Play Next", "Add to Queue", "Start Radio", "Add to Playlist…" (signed in), download row, "Remove from Cache" (trash, destructive; cached only). "Open Album", `OpenArtistAction`, "Song Info…". "Skip to Best Part" (forward.end; current track with best part). "Track Log…" (info.circle). `SleepTimerMenu`. "Speed & Pitch…" (gauge.with.needle), "Lyrics Offset…" (text.quote; when lyrics shown), "Audio Output…" (headphones), "Audio Pipeline…" (waveform.path.ecg). Sheet rows set state after `DispatchQueue.main.async` | Native floating Menu card; ControlGroup icon strip on top |
| ContextMenuPreview (lift card) | ActionMenus.swift:827-882 | `liftPreview` preview for song, shelf card | Display: artwork 248pt square (circle for artists), 12pt continuous corner, shadow 14/6 at 0.28; title headline (2 lines); subtitle subheadline secondary | 280pt wide, 16pt padding |
| Context-menu modifiers | ActionMenus.swift:884-926 (`liftPreview`, `songContextMenu`, `shelfCardContextMenu`) | Applied to SongRow and shelf cards | No controls. Attach menu plus lift preview on iOS | n/a |
| ShelfCardActionButtons | ActionMenus.swift:931-944 | Shelf card context menu | Track card (has videoId): SongActionButtons. Otherwise BrowseActionButtons | Menu |
| BrowseActionButtons (collection/channel menu) | ActionMenus.swift:946-1059 | Shelf card context menu for non-track cards | Track card: "Play" (radio), "Play Next", "Add to Queue". Channel (UC…): "Open" (arrow.up.right.square). Collections: "Open", "Play" (fetch and play), "Shuffle", "Pin"/"Unpin" (pin / pin.slash; playlists only; limit 5 sets `appModel.pinLimitAlert`), "Rename Playlist…" (pencil; signed in, VL/PL), "Save to Library" (plus.app; signed in, VL/MPRE/OLAK), download row, "Share" (ShareLink; playlists and albums) | Menu rows |
| CollectionDownloadActions | ActionMenus.swift:1067-1122 | BrowseActionButtons and release page overflow | "Download All" (arrow.down.to.line) with state label "Waiting" or "Downloaded"; "Delete Download" (trash, destructive; confirm "Delete the download?") | Label row with trailing secondary state text |
| PlaylistPickerView (Add to Playlist sheet) | ActionMenus.swift:1130-1276 | Sheet bound to `appModel.playlistPicker` (host outside scope) | Caption "Adding “title”". Section "New playlist": TextField "Title"; Picker Private/Unlisted/Public; "Create" (disabled when empty). Section "Your playlists": search field "Find a playlist" with clear button (a11y "Clear playlist search"); empty-match text "No playlists match …"; multi-select rows (checkmark.circle.fill / circle). Error section (red). Toolbar: "Cancel"; "Add" / "Add to N" (disabled when none selected or adding). Loading: no spinner, list fills in on `.task` | Insetgrouped List in NavigationStack; title "Add to Playlist"; error in red text |
| SleepTimerMenu | ActionMenus.swift:1278-1299 | Inside SongActionButtons and NowPlayingMoreMenuContent | Menu "Sleep timer" (label shows "Sleep timer · status" when set; moon.zzz). Items: "Sleep 15 min", "Sleep 30 min", "Sleep 45 min", "Sleep 60 min", "Stop after this track", "Cancel timer" (destructive, when active) | Menu |
| RenamePlaylistAlert | ActionMenus.swift:1307-1323 | Alert content (host outside scope); reads `appModel.playlistRename` | TextField "Title" (prefilled); "Save" (`LibraryActions.renamePlaylist`); "Cancel" (role cancel) | System alert |
| ConfirmationDialog (destructive confirm) | ActionMenus.swift:1333-1399 | Sheet from ToastHost (Toast.swift:167-175) via `toast.requestConfirmation` | Title headline; message subheadline secondary; confirm button (borderedProminent, red when destructive, label from caller) runs `onConfirm` then dismisses; "Cancel" (role cancel). Nav title "Confirm" | Sheet with 20pt padding; full-width buttons |
| TrackLogSheet | ActionMenus.swift:1407-1469 | Sheet from ToastHost (Toast.swift:164-166) via `toast.showTrackLog` | Toolbar "Close" (cancellation); "Copy" (primary; copies lines and toasts "Track log copied"). Lines are a selectable monospaced caption list; empty state ContentUnavailableView "No log lines for this track" (doc.text.magnifyingglass) with description "The engine has not logged anything about “…” yet." | Plain List; title "Track Log"; detents default |
| SpotifyCanvasSettingsView | ActionMenus.swift:1479-1524 | Settings navigation (host outside scope) | SecureField "sp_dc cookie" (password type). Toggle "Auto-hide motion art"; Toggle "Prefer Spotify catalogue". Footers explain each | `.formStyle(.grouped)` Form; title "Spotify Canvas" |

## Playback commands (keyboard and menu bar)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| PlaybackCommands (Commands struct) | PlaybackCommands.swift:33-233 | Applied at app scene level (host outside scope). No `#if os(macOS)` guard in this file; menu bar commands are the Mac surface, so iPad is only reached via hardware keyboard shortcut menus if the host applies them | Groups listed below. Undo/Redo group replaced with empty group (line 44) | Menu bar and keyboard shortcuts |
| View menu additions (after .sidebar) | PlaybackCommands.swift:48-73 | Menu bar | "Show Player" (⇧⌘P); "Show Queue" (⌘U); "Show Lyrics" (⌘L); "Search" (⌘F; switches to search tab and focuses it) | Standard menu items; divider before Search |
| Controls menu | PlaybackCommands.swift:75-137 | Menu bar "Controls" | "Play"/"Pause" (⌘P; disabled without current track); "Next Track" (⇧⌘→); "Previous Track" (⇧⌘←); "Seek Forward 10 Seconds" (⌥⌘→); "Seek Backward 10 Seconds" (⌥⌘←); "Skip to Best Part" (⇧⌘B); Toggle "Shuffle" (⇧⌘S, checkmark); "Repeat Off"/"Repeat All"/"Repeat One" (⇧⌘R; label names current mode); "Volume Up" (⌘↑, +0.05); "Volume Down" (⌘↓, −0.05) | Menu items with dividers |
| Track menu | PlaybackCommands.swift:144-184 | Menu bar "Track" | With current track: "Play Next", "Add to Queue", "Start Radio"; if signed in with videoId: like/dislike titles, "Add to Playlist…"; "Downloaded"/"Downloading…"/"Download" (disabled unless plain Download); "Show Downloads". Without track: "Nothing Playing" (disabled) | Menu items with dividers |
| Go menu | PlaybackCommands.swift:186-216 | Menu bar "Go" | "Home" (⌘1), "Explore" (⌘2), "Radio", "Library" (⌘3), "Playlists" (⌘4), "Downloads" (⌘5), "Recently Played", "Songs", "Albums", "Artists", "Made for You", "Subscriptions", "On Device", "WebDAV", "Replay" (`openReplay`), "Listen Together" (sets `listenTogetherPresented`) | Menu items with dividers |
| File menu import items | PlaybackCommands.swift:221-232 | Menu bar, after `.newItem` | "Import from Spotify…" (⇧⌘I; switches to Playlists and opens import); "Import Playlist File…" (switches to Playlists and opens file import) | Menu items |

## Toast, notices, and confirmation host

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| ToastHost | Toast.swift:144-197 | Once at root (`RootView`, per comment) | Bottom banner overlay (above pill; bottom clearance 8pt on iOS). Hosts two sheets: TrackLogSheet (164-166) and ConfirmationDialog (167-175). Hit testing only while a notice shows | Spring 0.36 / 0.86 transition; banner moves in from bottom with opacity |
| ToastBanner (notice) | Toast.swift:199-259 | Driven by `ToastCenter.current` (show, queueNotice, dismiss) | Icon: checkmark.circle.fill (success, green), exclamationmark.triangle.fill (failure, orange), info.circle.fill (info, accent). Message (never truncated). Optional action button (plain, callout semibold) runs action then dismisses. Notice dwell 3s (show) or 2s (queueNotice); long failure text scales up to 10s | regularMaterial; separator stroke 0.5 at 0.5 opacity; shadow 12/4 at 0.18; max width 420; corner 22 (18 when message over 48 chars) |

## Song info sheet

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| songInfoSheetHost modifier | SongInfoSheet.swift:47-54 | Applied by a screen that hosts song menus (host outside scope); driven by `SongInfoPresenter.shared.entry` | No controls. Presents SongInfoSheet with `sheet(item:)` | n/a |
| SongInfoSheet | SongInfoSheet.swift:61-176 | Sheet from `SongInfoPresenter.show(entry)` (song menus) | Toolbar "Close" (cancellation; a11y "Close song info"); "Retry" (primary; shown when loaded but failed or empty; a11y "Retry loading song info"). Content: List sections "Title"/"Artist"; "Release" with "Album" and "Released"; "This upload" with "Views", "Likes", "Comments"; "Credits" rows (role subheadline semibold, names callout secondary, text selectable); footer note "Some of this information could not be loaded." | `.listStyle(.insetGrouped)` on iOS; `LabeledContent` rows; title "Song Info" inline |
| SongInfoSheet loading state | SongInfoSheet.swift:71-78 | While `loading` | ProgressView plus "Loading song info…" (callout, secondary) | Centered, full frame |
| SongInfoSheet error state | SongInfoSheet.swift:81-87 | Load returned nothing | ContentUnavailableView "Couldn't load song info" (info.circle); description "YouTube did not answer for this track." | System content-unavailable style |

## Speed & Pitch sheet

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SpeedPitchSheet | SpeedPitchSheet.swift:6-90 | Sheet from NowPlayingMoreMenuContent (`showSpeedPitch`, host outside scope) | Toolbar "Done" (confirmation). "Reset" button (shown when not neutral and not bypassed) resets speed and pitch. Bypass explanation text when DSP is bypassed (disables both sections) | `.presentationDetents([.height(480)])`, drag indicator; title "Speed & Pitch" inline; centered VStack |
| Speed section | SpeedPitchSheet.swift:94-128 | Inside SpeedPitchSheet | Big value "%.2fx" (rounded 44pt bold). Step button "minus" a11y "Slower" (disabled at 0.5x); Slider 0.5-2.0, step 0.05, a11y "Playback speed"; step button "plus" a11y "Faster" (disabled at 2.0x). Caption "Speed" | Step buttons: 44pt circle, quaternary fill, 17pt bold icon, opacity 0.35 when disabled; 28pt side padding |
| Pitch section | SpeedPitchSheet.swift:132-166 | Inside SpeedPitchSheet | Big value "+N st" / "0 st" (rounded 44pt bold). Step buttons a11y "Down one semitone" and "Up one semitone" (disabled at ±12); Slider −12 to 12, step 1, a11y "Pitch shift" | Same styling as speed section |

## Sing (vocal reduction) sheet

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SingControlSheet | SingControlSheet.swift:10-79 | Sheet, presenter outside scope | Toolbar "Done"; "Reset" button (when on and not bypassed); step buttons a11y "Less reduction" / "More reduction" (±0.1, disabled at 0 and 100%); Slider 0-1 step 0.05 a11y "Vocal reduction level"; bypass explanation text | `.presentationDetents([.height(380)])`; big value "Off" or "N%" (rounded 44pt bold); caption "Vocal Reduction"; title "Sing" |

## Equalizer page

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| EqualizerView | EqualizerView.swift:65-136 | Pushed page, title "Equalizer" (navigation host outside scope) | Toggle "Equalizer" (headline; on change persists and applies). Notes: bypass reason; or "Your EQ settings are saved. Choose Enhanced in Sound Processing…" when Transparent or Dynamic. Segmented Picker "Mode": Dynamic / Manual. Body dims to 0.4 opacity and disables when EQ is off | Segmented picker with horizontal padding; footnote secondary notes |
| Manual preset chips | EqualizerView.swift:140-170 (`presetRow`) | Mode = Manual | "Preset" subheadline semibold; horizontal scroll of 16 capsule buttons (Flat, Acoustic, Bass Boost, Bass Cut, Vocal, Treble Boost, Treble Cut, Loudness, Spoken Word, Electronic, Rock, Hip Hop, Jazz, Classical, Small Speakers, Late Night). Tapping applies the gains | Selected: accent fill, white text. Other: secondary 0.15 fill, primary text. Caption "Seven-band parametric EQ…" |
| Manual bands | EqualizerView.swift:172-197 (`manualBands`) | Mode = Manual | Seven vertical sliders (60, 150, 400, 1k, 2.5k, 6k, 14k Hz), range −12 to 12, step 0.5, rotated −90°. Gain label above each (accent when non-zero). "Reset" button sets Flat | Slider frame 120x28 rotated; row height 200; default button style |
| Balance control | EqualizerView.swift:199-215 (`balanceControl`) | Both modes, bottom of scroll | "Balance" subheadline semibold; "L" and "R" captions; Slider −1 to 1, step 0.01 | Caption monospaced secondary |
| DynamicEQPad | EqualizerView.swift:255-357 | Mode = Dynamic | Drag a puck on a 230pt dot grid (Canvas): sideways = Tilt (warm to bright, −5 to 5), up/down = Contour (mids, −5 to 5). Light haptic on step change. Label "Tilt ±n" (waveform), "Contour ±n" (chart.line.uptrend.xyaxis). Segmented Picker "Width": Broad / Focused. Caption explains the chosen width | Dot grid secondary; puck accent with soft shadow rings; 20pt side padding; disabled when EQ off |

## Lyrics: language and translation

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LyricsTranslateControl | LyricsLanguageSheet.swift:161-230 | Lyrics pane (host outside scope); `onShowOriginal` / `onShowTranslated` callbacks | "Show Original" (bordered small; when translated). Romanize menu (only when `canRomanize`): icon menu. Translate menu: when a preferred target exists, "Translate to <language>" runs at once and "Choose Language…" opens the sheet; otherwise one item opens the sheet. Spinner while working. Sheet at 189-198 | Borderless icon menus, no backing; help text and a11y labels per mode |
| LyricsLanguageSheet | LyricsLanguageSheet.swift:9-154 | `.sheet(item:)` from LyricsTranslateControl | Searchable List. "Follow App Default" row (translate mode; shows target name; clears saved language and runs translate). Sections grouped by first letter of each language; rows run translation and dismiss, with code caption when it differs. Empty result: ContentUnavailableView.search. Toolbar "Cancel" | Title = mode title; inline nav title; `.searchable` field; `.task` loads languages |
| LyricsTranslationNote | LyricsLanguageSheet.swift:233-267 | Under lyrics after a run (host outside scope) | Display only. "<Language> · already translated", "Already in Latin script", "Already in <language>", or "Could not translate this lyric" | Caption semibold, white 0.7 text on white 0.10 capsule (dark backdrop) |

## Lyrics sources

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LyricsSourcesSheet | LyricsLanguageSheet.swift:281-433 | Caller presents (comment says Now Playing more menu; host outside scope) | Toggles per source in priority order (label + detail); the last enabled source cannot be turned off. Section for "PaxSeniX Key" (SecureField "API key"; shown when a PaxSeniX source is enabled). Section for "SpicyLyrics Key" (SecureField "API key (sl_sk_…)"; "Remove Key" destructive). Toggle "Prefer Word-Synced Lyrics"; "Reset to Default". Toolbar "Done". Bottom inset "Search again for this track" (arrow.clockwise, when `onSearchAgain` given; dismisses then calls it) | List with section footers; borderedProminent full-width button in bottom inset with 16pt padding; title "Lyrics Sources" |

## Lyrics offset sheet

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LyricsOffsetSheet | LyricsOffsetSheet.swift:20-139 | Sheet from NowPlayingMoreMenuContent "Lyrics Offset…" (ActionMenus.swift:682-684) | Large offset value (rounded 44pt bold; "Positive values show lyrics later"). Step button "Earlier" (minus), Slider 0-1 mapped to offset (a11y "Lyrics offset"), step button "Later" (plus). "Reset" button when offset is not 0. Toolbar "Done". Footer explains the setting is global | Step buttons 44pt quaternary circles, opacity 0.35 at limits; `.presentationDetents([.height(340)])` |

## Lyrics provider sheet

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LyricsProviderSheet | LyricsProviderSheet.swift:9-125 | Sheet, presenter outside scope | List of enabled sources in saved order. Tapping a found, non-current row switches provider and dismisses. Bottom inset "Search again for this track" (arrow.clockwise) runs `controller.refetchLyrics()` and dismisses. Toolbar "Done" | List; borderedProminent full-width button; title "Lyrics source" inline |
| Provider row states | LyricsProviderSheet.swift:60-124 (`providerRow`, `stateGlyph`) | Each row | "In use" caption (tint) on current source; "Provider blocks third-party apps" caption when blocked. Trailing glyphs: spinner "Searching"; checkmark.circle.fill "Found" (tint); xmark.circle "Nothing found" (tertiary); hand.raised.circle "Blocked" (secondary); circle.dotted "Waiting" (tertiary) | Missed and blocked rows use secondary text |

## Audio pipeline and output

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| AudioPipelineSheet | AudioPipelineSheet.swift:19-173 | Pushed from OutputDeviceSheet's NavigationLink (840-921), or sheet (host outside scope) | Button "Playback Diagnostics" (waveform.path.ecg; chevron) opens PlaybackDiagnosticsSheet (165-172). Read-only stage rows. On iOS, appearing sets detent to `.large` | Dark: black 0.4 background, white text (0.45 to 0.9 opacity); title "Audio Pipeline" inline; 20h/16v padding |
| Pipeline stage component | AudioPipelineSheet.swift:184-331 (`pipelineStage`, `stageRail`, `stageBadge`) | Each stage (Source, Decoder, Resampler, DSP, Output Route, Automix) | Display. Stage rows: Source (Requested Quality, Measured Stream, Source, Source decision). Decoder (Decoder, Format, Bit Depth, Sample Rate, DSD Source). Resampler, only when resampling (I/O Rate, Type, Quality). Output Route (Device, Sample Rate, Channels, Format, Bit-perfect, Sample Path; or Apple renderer rows). Automix (Next Transition, Why, Analysis, Analysis Budget). Empty values show "—". "Bypassed" pill when inactive | 34pt disc (accent 0.22 fill, accent stroke when active; else white 0.08); 40pt leading column; rail 1.5pt; rail dots pulse only while playing and not Reduce Motion (TimelineView paused otherwise); badges 6pt rounded, accent-tinted or white 0.07 |
| DSP stage | AudioPipelineSheet.swift:335-403 (`dspStage`, `nativeDSPStage`, `dspSubRow`) | Native engine output | Sub-rows: EQ (preset name), Loudness (gain), Dynamic Compressor, Spatial / Clarity; each shows accent dot and detail, or an "Off" pill. Rows PCM Format and Output API. Apple renderer: single bypassed status row | Callout text; accent when on; white 0.2 dot when off |
| PlaybackDiagnosticsSheet | AudioPipelineSheet.swift:671-784 | Sheet from AudioPipelineSheet (165-172), medium detent | Live rows refreshed each second: Buffered, Silent callbacks, Output rebuilds, Device xruns, Output peak, Upgrade correlation, Active Processing, Converter Delay, Protection Reduction, Protection Interventions, Decoded Layout, Loudness Source, Queue Target, Engine Build. Button "Capture 30 seconds" (disabled while capturing or with no track; shows "Capturing 30 seconds…") saves a folder under Documents/AudioDiagnostics; result text is selectable. Toolbar "Close" | System background; monospaced-digit values (secondary labels); `.presentationDetents([.medium])` |
| AudioOutputRow | AudioPipelineSheet.swift:790-834 | Summary row (host outside scope); opens output sheet via `onOpen` | Row button: "Audio Pipeline" with summary caption ("Not open for the selected track", "Apple Dolby renderer", "Nothing open yet", or "PCM · 48 kHz"); chevron | Dark styling: 40pt white 0.08 circle with slider icon; white 0.85 text, white 0.55 caption; `.buttonStyle(.plain)` |
| OutputDeviceSheet | AudioPipelineSheet.swift:840-1033 | Sheet, presenter outside scope | Form section "Audio Output": live route rows (checkmark "Playing" on the active one; route changes refresh on notification); AirPlay row. Section "Volume": Slider 0-1 (a11y "Volume") with speaker icon and percent. Section: NavigationLink "Audio Pipeline" with live summary. Toolbar "Close". On appear sets detent to `.medium` | `.formStyle(.grouped)`; title "Audio Output" inline; secondary icons; accent checkmark |
| AirPlay route row | AudioPipelineSheet.swift:1042-1067 (`AirPlayOutputRow`, `SystemRoutePickerView`) | Inside OutputDeviceSheet | System AVRoutePickerView (a11y "AirPlay"), tint accent | 44x36 frame; "AirPlay" label |

## Automix models

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| AutomixModelRow | AutomixModelsSheet.swift:18-182 | Rows in AutomixModelsPage (Settings) | Per-status controls: Not installed: "Download". Paused: "Paused at …", "Resume", "Discard". Downloading: progress bar, "x of y", percent, "Cancel" (red). Verifying: spinner "Checking download…". Installed: "Verify", "Remove" (red). Outdated: "Update", "Remove" (red). Waiting for Wi-Fi: "Download anyway". Failed: red message and "Try again" | Header: 32pt rounded tile tinted per model (metronome blue, bolt.circle orange, waveform.badge.mic purple); "Installed" (green) or "Update available" (orange) label; `.bordered` small buttons |
| AutomixModelCard | AutomixModelsSheet.swift:185-406 | Cards in AutomixModelsSheet | Trailing: installed checkmark (green); downloading shows cancel (xmark.circle.fill, help "Cancel download"); outdated and not-installed / paused / Wi-Fi / failed show download (arrow.down.circle.fill, "Update" or "Download" help). Under card: progress with bytes and percent; "Verifying checksum…"; outdated note; "Waiting for Wi-Fi" with "Download anyway"; failed message with "Retry" | Card 14pt padding, 14pt continuous corner, secondarySystemGroupedBackground, primary 0.06 stroke; size capsule; mini bordered buttons |
| AutomixModelsSheet | AutomixModelsSheet.swift:413-668 | Sheet, presenter outside scope (first run and settings); `onDecline` callback | Three cards (Beat Detection, Accelerated Beat Detection, Vocal Detection). Footer (iOS): "Done" when all installed; "Downloading in Background — Done" while busy (spinner); otherwise "Download Models" (borderedProminent large) and "Not Now" (plain). Toolbar xmark.circle.fill (top trailing; declines unless installed or busy). Toast on each install or failure | Hero: 64pt pink-purple gradient circle with shadow, waveform.badge.sparkles white 28pt; title2 bold; privacy caption with lock.shield.fill; `.presentationDetents([.fraction(0.85), .large])`, corner 28 |
| Automix models empty / busy | AutomixModelsSheet.swift:422-428, 593-608 | Derived state | No empty state; busy state shows spinner in footer; all-installed shows "Done" | As above |
| AutomixModelsPage | AutomixModelsSheet.swift:671-699 | Settings page "Automix Models" | Section "Models" lists AutomixModelRow; footer on removal effect. Section: "On disk" (when > 0), "Source" (GitHub releases), "Licence" (MIT) | `.formStyle(.grouped)` Form; LabeledContent rows |

## Account and profile

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| AccountProfileSheet | AccountProfileSheet.swift:11-195 | Sheet from TopBarAccountButton (447-452) and AccountAvatarButton (544-549) | Signed out: "Sign In" card (adds account). Signed in: profile rows per account (select profile; checkmark and "Listening as this channel" a11y; BRAND badge). Section "Refresh Channels" (spinner while refreshing; disabled while refreshing). Section "Settings" (opens Settings; dismisses first). Signed in: "Add Another Account" (accent, dismisses then opens login); "Sign Out" (red; confirmation dialog "Sign Out" / "Cancel"; message about iCloud Keychain). Toolbar "Done" (semibold) | `.insetGrouped` List on iOS; title "Account" inline; detents `.medium` and `.large`; drag indicator; per-account section headers (name and email when more than one account, else "Channels") |
| activeAccountCard | AccountProfileSheet.swift:200-249 | Signed in with no loaded channels | Display. Avatar 54pt; name headline; email or handle subheadline; "YouTube Music" pill with profile name | Accent 0.12 capsule; 16pt spacing |
| signedOutCard (empty state) | AccountProfileSheet.swift:252-293 | Signed out | Display + "Sign In" button (full width, accent fill, white 10pt-radius text) | Glass 50pt person.fill circle; headline "Sign In to YouTube Music"; footnote explanation |
| profileRow | AccountProfileSheet.swift:295-342 | Inside each channel section | Tap selects that profile (light haptic). Shows avatar (38pt), name, BRAND tag, handle, and checkmark when active | Plain button style; accent checkmark |
| TopBarAccountButton | AccountProfileSheet.swift:364-453 | Toolbar item (host outside scope) | Tap opens AccountProfileSheet. Long-press context menu: signed in: "Account & Settings" (person.crop.circle); "Switch Channel" submenu (checkmark on active profile, when more than one); "Add Another Account"; "Sign Out" (destructive, no confirmation). Signed out: "Sign In" (person.crop.circle.badge.plus); "Settings" (gearshape). Vertical drag (24pt) steps profile when signed in | Circle 34pt; avatar or glass circle with person.fill; `ProfileCircleButtonStyle` (scale 0.9, opacity 0.82 when pressed) |
| AccountAvatarButton | AccountProfileSheet.swift:516-558 | Avatar control (host outside scope) | Tap opens AccountProfileSheet. Horizontal drag (24pt) steps profile. Disabled when signed out | 34pt avatar with checkmark badge bottom-right; opacity 0.4 when disabled; a11y "Listening as …" |
| Avatar | AccountProfileSheet.swift:561-653 | Used by account UI | Display. Remote photo, or monogram fallback with deterministic hue from name | Circle clip; chrome backing (glass or toolbar) by `AvatarHost` |
| PageHistoryButtons (iPad) | AccountProfileSheet.swift:673-699 | `TopBarLeadingItems` when a page history is present | "Back" (chevron.left, ⌘[) and "Forward" (chevron.right, ⌘]) | 36x34 buttons; primary 0.3 opacity when disabled |
| TopBarLeadingItems (iPad) | AccountProfileSheet.swift:658-670 | Toolbar content on iOS | Brand mark plus back and forward (iPad only) | Fixed toolbar spacer on iOS 26+ |
| TopBarLeadingMark | AccountProfileSheet.swift:704-712 | Root page leading item | Display. bchLogo image, hidden from a11y | 28x18 |

## Credited artists

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| OpenArtistAction | CreditedArtists.swift:72-95 | Inside SongActionButtons (ActionMenus:111) and NowPlayingMoreMenuContent (ActionMenus:657) | One credit: "Open Artist" (person.crop.circle; opens artist page when artist id exists). Several credits: submenu "Open Artist" listing each name | Menu item or submenu |

## Download progress indicator

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| DownloadProgressIndicator | DownloadProgressIndicator.swift:3-30 | SongRow trailing (Common.swift:1034-1035) while activity is not saved | Display only. Phases: transferring with ring and percent (or spinner); resolving and verifying (spinner); queued (clock.arrow.circlepath); waiting for network or Wi-Fi (wifi.slash); saved (arrow.down.circle.fill); failed (red exclamation.arrow.circlepath); cancelled (xmark.circle). Help text shows detail | callout, secondary; 15pt ring with 2pt accent stroke |

## Shared helpers (Common.swift)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| ArtworkView | Common.swift:12-142 | Everywhere a track or card is drawn | Display. Shows embedded or downloaded bytes, cached or remote image, or placeholder (bchMusicNote on quaternary) | `scaledFill`; quaternary background; clipped; a11y hidden |
| RemoteArtwork (loading and missing states) | Common.swift:144-191 | Inside ArtworkView while a remote image loads | Loading: mini spinner on quaternary. Missing: initials (when given) or music-note placeholder after a failed load | Quaternary 0.6 fill |
| SkeletonBlock | Common.swift:367-388 | Loading placeholders | Display. Pulsing opacity between 0.5 and 0.9 over 0.9s (static at 0.75 under Reduce Motion) | Rounded continuous fill (quaternary); a11y hidden |
| SkeletonSongRow | Common.swift:393-414 | Loading song lists | Display. 44pt art block and two text bars (190pt and 128pt max) | 52pt row height |
| SkeletonRows | Common.swift:421-434 | Loading lists (default 8 rows) | Display loading state; a11y label "Loading" | VStack of skeleton rows |
| SkeletonShelfCard | Common.swift:437-445 | Loading shelves | Display loading state | Square block, 12pt corner |
| EmptyStateView | Common.swift:452-536 | Empty and error states across pages (callers outside scope) | Icon (42pt, secondary), title (title3 bold), subtitle (callout secondary, centred), optional bordered button with action. Verbatim subtitle variant for server errors | Centred VStack, 32pt padding, fills frame |
| PlayingBars | Common.swift:549-559 | SongRow title when active | Display: three bars animating while playing (Core Animation; static under Reduce Motion). a11y "Playing" | Accent, 14x11 |
| ArtistCreditText | Common.swift:714-782 | Player credit line and cards (callers outside scope) | Each artist name is a link: opens artist (exact-name lookup; first name uses artist id). Optional marquee | Line colour kept (tint = colour); one-line truncation or marquee |
| SongRow (iOS) | Common.swift:871-1120 | Every track list | Whole row is a button (plays the track). Context menu: `songContextMenu`. Trailing swipe actions (full swipe allowed): "Queue" (text.badge.plus; accent) or "Play Next" (text.line.first.and.arrowtriangle.forward; orange) when `swipe_to_play_next` is set; "Like"/"Unlike" (star, pink; signed in); "Download" (arrow.down.circle; indigo; non-local). Trailing: download indicator or downloaded icon; duration; starred glyph. Hover buttons are macOS only | Active row: title semibold accent, `primary` 0.08 fill; hover 0.05; corner from `Theme.Metrics.rowRadius`; 44pt art, 6pt corner; 12pt spacing; 8h/4v padding |
| RepeatGlyph | Common.swift:1124-1142 | Repeat controls (callers outside scope) | Display: bchRepeat icon with a centred "1" for repeat-one. a11y "Repeat off/all/one" | 15pt default |
| AutomixGlyph | Common.swift:1167-1195 | Automix indicators | Display: outlined left disc and solid right disc with holes | Stroke scales with size; inherits foreground style |
| ThinSlider (playback scrubber) | Common.swift:1204-1307 | Now Playing scrubber (callers outside scope) | Drag to seek (`onEditingChanged` on release; `onDraggingChanged`). Shows Automix transition band, best-part marker, and liquid mix sheen while mixing. a11y label "Playback position", value "current of total", adjustable: +1s up, −5s down | Track height 7 (8.5 mixing, 12 dragging); white 0.26 track; white 0.92 fill; 34pt frame; spring animations |
| LiquidMixBar | Common.swift:1314-1420 | Inside ThinSlider while `mixing` | Display: two gliding light bands (about 3.2s and 4.7s cycles); static gradient under Reduce Motion | Canvas, blurred 3, white glow shadow |


# frag-3: iPhone/iPad Now Playing UI, Widget, Live Activity

Legend: `NP/` = `AppleApp/Sources/UI/NowPlaying/`; `UI/` = `AppleApp/Sources/UI/`; `WGT/` = `AppleApp/Sources/Widget/`; `SH/` = `AppleApp/Sources/Shared/`. macOS branches skipped; `NowPlayingView+Mac.swift` not read. Labels are as written in source; SF Symbols as named.

## Layouts and arrangements

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| NowPlayingView (root) | NP/NowPlayingView.swift:24 | Presented from mini player (iPhone swipe sheet, iPad full-screen cover, per doc :18-23) | body → iOSBody; sheets/alerts listed under Sheets; KeepAwakeModifier (:134) honours keep_screen_on; statusBarHidden if hide_status_bar_in_player (:132) | Mesh-backed black; hidden nav bar |
| iOSBody | NP/NowPlayingView+Layouts.swift:41 | Always on iOS | Grabber Button "Close" (top overlay :107-117) → dismiss; drag down >100pt from top 48pt (iPad 120) dismisses (:118-127); keyboard ignored only in queue pane (:135) | NavigationStack; nav bar hidden (:128); GeometryReader; grabber white 45% capsule 42x5 in 80x20 |
| Background layer stack | NP/NowPlayingView+Layouts.swift:49-79 | Always | none (layers below) | MeshBackdrop plus conditional artwork layers, ignoresSafeArea |
| Portrait player (portraitPlayer) | NP/NowPlayingView+Layouts.swift:164 | showsTwoColumns false: portrait iPhone; iPad portrait with pane .main | stage above; pinned deck below (shown unless lyrics controls hidden or queue deck hidden) | VStack; deck move-bottom+opacity 0.22s |
| Full-bleed hero stage (HeroArtwork) | NP/NowPlayingView+Stage.swift:249 | !isIPad, pane .main, not collapsed, portrait shape, PlayerLayout.usesFullBleedArtwork and full_bleed_artwork (default true), no video | none (not a button); origin caption top (:263-270); BestPartPill bottom 16pt (:271) | side x side edge-to-edge; bottom 42% dissolves into mesh; readability scrim |
| Contained sleeve stage (SleeveArt) | NP/NowPlayingView+Stage.swift:276-295 | iPad (artwork capped at ipadPortraitArtworkMaxSide); or full bleed off; or width-gated hero off | none; BestPartPill bottom 28 (:291); a11y label = title | rounded 12 continuous; shadow black 45% r24 y10; scale 0.86 when paused, spring 0.85/0.75 |
| iPad portrait main stage | NP/NowPlayingView+Stage.swift:159-161 | isIPad && pane .main | artwork centred (no hero) | contained sleeve, maxWidth/maxHeight infinity |
| Collapsed sleeve, "Back to player" | NP/NowPlayingView+Stage.swift:230-248 | collapsed = pane != .main (portrait) | Button → pane = .main; haptic tap; a11y "Back to player" | SleeveArt; padding top 8, bottom 4 |
| Lyrics header (in stage) | NP/NowPlayingView+Lyrics.swift:18-90; Stage:156-157 | pane == .lyrics on portrait iPhone and iPad | back sleeve (Back to player); title headline semibold 1-line; explicit mark; ArtistCreditText; Like star (signed in + videoId); Sing mic; Share (square.and.arrow.up, "Share lyrics") or xmark ("Stop picking lyrics") when lyrics exist, else moreMenu | padding 24/8/14; white; headline + subheadline 70% |
| Stage panel | NP/NowPlayingView+Stage.swift:300-350 (panel) | collapsed stage: pane .lyrics → LyricsPane; pane .queue → UpNextPane | per pane (see those groups) | transition opacity + move bottom; snappy 0.28s |
| Stage swipe gesture | NP/NowPlayingView+Stage.swift:197-212 | DragGesture min 30 over stage; vertical only | swipe up (dy < -60) on main → queue (haptic expand); swipe down (dy > 60) off main → main (haptic tap); a11y hint "Swipe up for Up Next, swipe down to return to the player." | gesture only, no visuals |
| Compact landscape player (compactLandscapePlayer) | NP/NowPlayingView+Layouts.swift:198-232 | PlayerLayout.isCompactLandscape (short landscape window) | left: square artwork (min 80) + playerActionRow; right: pane .main → creditsRow, currentLyricStrip, positionControls, playerTransport; pane lyrics/queue → panel() | HStack; frame max PlayerLayout.landscapeMaxWidth; gutter |
| Wide two-column player (wideTwoColumnPlayer) | NP/NowPlayingView+Layouts.swift:234-338 | landscape non-compact window, or regular-width iPad with lyrics/queue open (putsPaneBesideStage) | left: artwork (max 560, 58% height), creditsRow, lyric strip (hidden when pane lyrics), positionControls, playerTransport, deckVolumeRow (unless hide_volume_bar), actionRowPill, output caption; right (pane != .main): UpNextPane or desktopLyricsPane | HStack spacing 36; left max 600; right padding bottom 72 and trailing gutter; animation 0.2s |
| Landscape pane switcher | NP/NowPlayingView+Layouts.swift:340-356 (overlay :332-336) | wide two-column layout only | bchLyrics "Lyrics": toggles lyrics <-> main; bchQueue "Up Next": toggles queue <-> main; both haptic expand | two 44pt buttons, 18pt spacing; selected accent tint + white 20% disc |
| Landscape lyrics-tools overlay | NP/NowPlayingView+Layouts.swift:325-331 | wide layout and pane .lyrics | lyricsToolsButton (see Lyrics) top-trailing, padding top 18 | — (inherits Lyrics options style) |
| Upright iPad volume edge-to-edge | NP/NowPlayingView+Stage.swift:361-374, 397-404 | iPad, portrait screen, window == screen, pane .main | volume row spans from Lyrics glyph ink edge to Up Next ink edge | 16pt high row |
| playerToolbar (declared, not attached) | NP/NowPlayingView.swift:313-327 | Declared under #if os(iOS); iOSBody hides nav bar (Layouts:128) and never attaches it, so not shown on iOS | Close (xmark, role .close → dismiss); AirPlay (AirPlayRouteButton, help "AirPlay") | 22x22 AirPlay button; dead code on iOS |

## Backdrops, artwork and scrims

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| MeshBackdrop | NP/MeshBackdrop.swift:18 | Base layer in every iOS layout (Layouts:51) | none (hit testing off) | Canvas of 4 radial blobs (anchors 20/80%), blur 64 (off if reduce_dynamic_blur), scale 1.3; legacy_mesh_gradient → static base + black 10-38% gradient; reduce_animation stops drift |
| ArtworkContinuation | NP/PlayerArtwork.swift:183 | iPhone portrait, pane .main, full bleed on, no video (Layouts:53) | none | stretched bottom-row cover texture under the seam; hit testing off |
| FullArtworkBlurBackdrop | NP/PlayerArtwork.swift:295 | usesBlurredArtworkBackdrop (pane != .main, landscape shape, width >= tablet, or video) and pane != lyrics (Layouts:57-79) | none (a11y hidden) | cropped cover blurred (cached, 256px), fades 0.32s; gradient black 34% → 48% → 64% |
| CanvasBackdrop | NP/PlayerArtwork.swift:359 | Same condition with pane == .lyrics; canvas_backdrop_enabled (default on), canvas_backdrop_blur (default 30) | none here (toggle and slider live in Lyrics Options sheet) | animated canvas, blurred (downscale 2x or 4x), same dark gradient; falls back to FullArtworkBlurBackdrop |
| HeroCrown | NP/PlayerArtwork.swift:503 (#if os(iOS)) | iPhone portrait, pane .main, full bleed, no video, safe-area top > 0 (Layouts:95-102) | none (hit testing off) | mirrored top strip of cover, ultraThinMaterial, 38pt overlap, black 33% → clear gradient |
| Music-video surface | NP/NowPlayingView+Stage.swift:277-286; NP/PlayerArtwork.swift:148 | VideoPlayback.showsVideo / requested (show_music_videos or shelf request) | none | VideoSurface cornerRadius 12 card (sleeve) or fill (hero); announcesLoading |
| SleeveArt | NP/PlayerArtwork.swift:43 | Sleeve in stage; collapsed back button; lyrics header back button (PlayerLayout.sleeveCollapsedSide) | Back to player (when wrapped in Button) | rounded 12 continuous; canvas over still art; shadow black 45% r24 y10; scale 0.86 when paused |
| ReadabilityScrim constants | NP/PlayerArtwork.swift:95-107 | Raw-mesh layouts (needsReadabilityScrim, Stage:87) | none | handoff opacity 0.50; heroFoot ramp over bottom 38% |
| Stage foot scrim | NP/NowPlayingView+Stage.swift:97-124 | Raw-mesh layouts with gap between artwork and deck | none (hit testing off) | LinearGradient; hero: flat 50% black; contained: 0 → 27.5% → 50% |
| DeckScrim (mild / strong) | NP/NowPlayingView+Stage.swift:440-461 | Deck background (Stage:414-436) | none | mild: clear → 30% → 55%; strong: 50% → 55% → 60% → 66% → 72% |

## Transport and deck

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Deck (pinned) | NP/NowPlayingView+Stage.swift:376-437 | Portrait player and compact/wide left columns | creditsRow (pane .main only), currentLyricStrip (pane != lyrics), positionControls(showsStatus: pane == .main), playerTransport, volume row, playerActionRow | VStack spacing 14; padding top 8 bottom 10; DeckScrim background; ignores bottom safe area |
| Position slider (ThinSlider) | NP/NowPlayingView+Transport.swift:27-46 | Any layout except live broadcast | drag / release → controller.seek(to:); onDraggingChanged sets lyricsScrubbing and bumps auto-hide activity | UI/Common.swift:1204 ThinSlider; tint white; best-part marker; mixing and transition window |
| Live broadcast bar | NP/NowPlayingView+Transport.swift:23-26 | controller.dolbyRenderer != nil and nerd codec "Live HLS" | none | static white 26% capsule, 2pt high |
| Timestamp row | NP/NowPlayingView+Transport.swift:48-80 | Always | elapsed (left); centre: "Mixing…" or quality caption button (showsStatus and pane .main); right: "LIVE" or remaining/total time | caption monospaced medium, white 70%, shadow |
| Trailing time readout | NP/NowPlayingView+Transport.swift:95-103 | duration > 0 | remaining as "-m:ss", or total when show_total_duration (no direct control) | as timestamp row |
| Previous track | NP/NowPlayingView+Transport.swift:184-198 | Transport row, always | disabled when !canPlayPrevious; controller.previous(); haptic skipPrevious; a11y "Previous track"; help "Previous" | bchPrevious 53pt, scaleY 0.85, white, playerGlyph shadow |
| Play / Pause | NP/NowPlayingView+Transport.swift:200-224 | Transport row, always | disabled when current nil and not buffering; controller.togglePlayPause(); haptic pause or resume; a11y "Buffering" / "Pause" / "Play" | bchTransportPlay / bchTransportPause 74pt in 92pt hit area |
| Next track | NP/NowPlayingView+Transport.swift:226-240 | Transport row, always | disabled when !canPlayNext; controller.next(); haptic skipNext; a11y "Next track"; help "Next" | bchNext 53pt, scaleY 0.85 |
| Volume row (deckVolumeRow / volumeRow) | NP/NowPlayingView+Transport.swift:109-165 | Unless controller.hideVolumeBar | drag → controller.volume; adjustable a11y "Volume" (±10%) | speaker.slash.fill / speaker.fill and speaker.wave.3.fill 12pt semibold white 70%; track 6pt (10 when dragging) white 22% / 75%; knob 10pt white |
| More menu (iOS) | NP/NowPlayingView+Transport.swift:282-305 (moreMenu) | Credits row; lyrics header when lyrics empty | Menu content NowPlayingMoreMenuContent (UI/ActionMenus.swift:551, not inventoried here); menuOrder fixed; help/a11y "More" | ellipsis 15pt semibold white in 34pt circle, white 18% |
| Credits row | NP/NowPlayingView+Pills.swift:17-80 | Deck (pane .main) and wide left column | title tap → appModel.openPage(browseId: albumId) when album exists; explicit mark; ArtistCreditText; Like star (signed in + videoId; help "Remove from Liked Music" / "Like"); More menu | title 20pt bold white; artist 20pt medium white 55%; shadows; 24pt horizontal |
| Current lyric strip button | NP/NowPlayingView+Lyrics.swift:99-135 (lyricStripButton :105) | showsLyricLine (player_lyric_line on and not hide_lyrics_preview) and pane != lyrics | toggles lyrics <-> main (haptic expand); disabled when no current line; a11y "Now singing: …" / "Opens the lyrics" | LyricStripView inside, 24pt horizontal |
| LyricStripView | NP/LyricStripView.swift:121 | Used by current lyric strip button and wide left column | none (caller owns tap) | 15pt rounded semibold; unsung 40%; wavefront word sweep (feather 16, rise 1.5); held-note glow ≥700ms; line handover slide ±10pt over 0.35s |
| LyricStripSweepRenderer | NP/LyricStripView.swift:51 | Word-synced line in LyricStripView | none | feathered wavefront; per-word rise suppressed under reduce motion |

## Pills and action row

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Action row (playerActionRow) | NP/NowPlayingView+Pills.swift:108-158 | Portrait deck; compact landscape left column | Lyrics glyph (left), middle pill (centre), Up Next glyph (right); output caption and error block below | VStack spacing 10; 44pt row height |
| Lyrics glyph | NP/NowPlayingView+Pills.swift:113-116 (actionGlyph :180-199) | Always in action row and landscape switcher | pane = lyrics ? main : lyrics; haptic expand; a11y "Lyrics" (selected trait) | bchLyrics 26pt; selected accent tint + white 20% disc, 44pt |
| Up Next glyph (queueActionGlyph) | NP/NowPlayingView+Pills.swift:207-231 | Always in action row | pane = queue ? main : queue; haptic expand; a11y value "Shuffle on" / repeat label / "AutoPlay on" / "No queue modes active" | bchQueue 26pt; badges below |
| Queue-state badges | NP/NowPlayingView+Pills.swift:215-251 | Shuffle or repeat on (top-trailing) / AutoPlay on (bottom-trailing), and pane != queue | none (badge only) | accent disc 14pt, white 8pt bold symbol (repeat / repeat.1 / infinity); spring 0.3 scale 0.5 pop; skipped under reduce motion |
| Middle pill switcher (actionRowPill) | NP/NowPlayingView+Pills.swift:89-98 | Action row, compact and wide left columns | pane == queue → queueModesPill; else outputPartyPill | opacity + scale 0.94 transition |
| Output and party pill (outputPartyPill) | NP/NowPlayingView+Pills.swift:262-366 | pane != queue | four segments (see next four rows), dividers | capsule white 12%; height 44 |
| Audio output button | NP/NowPlayingView+Pills.swift:264-287 | Output pill, always | showOutputDevice = true → OutputDeviceSheet; contextMenu (only when earbuds connected) Earbud icon picker: Automatic / Left only / Right only / Both; a11y "Audio output" | AudioRouteState.routeSymbol 23pt white 88%; width 52 (main) or 64 |
| Mix with Other Apps | NP/NowPlayingView+Pills.swift:291-317 | iOS only; pane == .main | toggles controller.setMixWithOtherAudio(!mixWithOtherAudio); haptic toggle; id player.audioMixing; a11y "Mix with Other Apps", value On/Off; help "Mixing on" / "BitChord audio priority" | waveform 23pt; selected accent + white 14% fill |
| Music Videos toggle | NP/NowPlayingView+Pills.swift:319-344 | pane == .main | on: showMusicVideos = true; off (and not stored): VideoPlayback.shared.requestAutoVideo(for: nil); id player.musicVideos; a11y "Music Videos", value On/Off | play.rectangle / play.rectangle.fill 22pt; selected accent + white 14% |
| Listen Together | NP/NowPlayingView+Pills.swift:346-361 | Output pill, always | showListenTogether = true → ListenTogetherView sheet; a11y "People listening" when in party, else "Listen Together" | person.fill 22pt; accent + white 14% when in party |
| Queue-modes pill (queueModesPill) | NP/NowPlayingView+Pills.swift:378-447 | pane == .queue (all layouts) | Shuffle (shuffle; a11y "Shuffle on/off"; toggleShuffle); Repeat (repeat / repeat.1; cycles off → all → one in spring; a11y "Repeat off/all/one"); AutoPlay (infinity; "AutoPlay on/off"; toggleAutoplay); AutoMix (AutomixGlyph 20; "AutoMix on/off"; toggleAutomix; help text) | capsule white 12%; 52x44 segments; 1x44 dividers white 20%; active accent glyph + white 14%; repeat symbol replace transition |
| Output caption | NP/NowPlayingView+Pills.swift:131-137, 453-468; Layouts:284-291 | Action row; wide left column (iOS) | none | caption semibold white 62%; text from route name, party name or "Default Device" |
| Playback error block | NP/NowPlayingView+Pills.swift:139-155 | controller.lastError non-empty | Retry (borderedProminent) → controller.togglePlayPause(), hidden while buffering | caption white 76%, 2 lines; Retry tint white 22% |
| Quality caption button | NP/NowPlayingView+Transport.swift:352-387 (QualityCaption) | qualityBadge non-nil (not hide_song_status) | tap → showPipeline (AudioPipelineSheet); a11y label badge.title, hint "Shows the audio pipeline" | SF symbol 13pt medium + text 12.5pt medium (min scale 0.82); white 45% (70% premium); premium shimmer 2.8s repeat; searching pulse 0.9s |
| Quality badge variants | UI/NowPlaying/PlaybackQualityBadge.swift:9-25 | PlaybackQualityBadge.resolve on each track | none | DSD label (waveform, premium); "Dolby Atmos" (spatialaudio, premium); "Hi-Res Lossless" or "Lossless" (waveform, premium); "Live HLS" (antenna); "High quality" (headphones, ≥256 kbps); "Upgrading Quality" (waveform, searching); "source · codec" (headphones) |
| BestPartPill | NP/BestPartPill.swift:16 | controller.showsBestPartPill (before best part, unused this session, setting on); on hero (Stage:271) and sleeve (Stage:291) | Button "Skip to the best part" (hint "Jumps to the most replayed part of this song") → controller.skipToBestPart(); label "Best Part" | iOS 26: glassEffect regular interactive capsule; earlier: ultraThinMaterial + white 28% 0.5pt stroke; text 13pt semibold white; padding 14/7; shadow black 25% r6; spring appear, opacity under reduce motion |
| GlassCircleButton | NP/PlayerControls.swift:20 | Lyrics header (Sing, Like, Share), credits row and queue header (Like) | per use; a11y label per use | 34x34; SF symbol 15pt semibold white; disc white 18% (34% selected); 0.18s animation |
| AirPlayRouteButton | NP/PlayerControls.swift:97 | Only the dead playerToolbar on iOS (NowPlayingView.swift:323) | AVRoutePickerView system picker | system AirPlay glyph |

## Lyrics pane, rows and lyric share bar

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LyricsPane | NP/LyricsPane.swift:15 | pane == .lyrics: stage (Stage:311-338) and wide right column (Stage:43-70, Layouts:313) | row tap per tap mode: reveal controls (hidden) / toggle pick (picking) / seek (default); context menu "Add to Share" / "Remove from Share"; a11y actions "Seek to lyric", "Toggle share selection", "Show player controls", "Add or remove from share card" | 34pt sung line; lyrics_blur (default on) distance-based blur; alpha falloff; scroll anchor 0.32 on phone |
| LyricRowView | NP/LyricsRows.swift:459 | Every timed lyric row | tap per tapMode; a11y label lead + backing text | heavy 34pt white; sweep with feather 30, rise 2pt, glow for notes ≥900ms; second voice right-aligned with 44pt duet lane; backing 72% at 23/34 scale; picked bg white 16%, picking white 5%; radius 10; inactive scale 0.98 |
| LyricGapRow | NP/LyricsRows.swift:533 | Instrumental break rows (open only while break plays) | tap → seek to break; a11y "Instrumental break", hint "Double-tap to seek to this break" | three 13pt dots, white 25% → 100% in turn; height opens with 16pt padding |
| LyricsFocusTicker | NP/LyricsRows.swift:432 | Behind lyric scroll view | none (draws nothing; hit testing off; a11y hidden) | 30fps TimelineView; reports focus change only |
| LyricSweepRenderer | NP/LyricsRows.swift:355 | Active line in LyricRowView | none | see LyricRowView; line layout not redone per frame |
| LyricStyle constants | NP/LyricsRows.swift:314-333 | All lyric rows | none | settle curve 0.41,0,0.12,0.99 over 0.4s; falloff alpha [1,.8,.7,.58,.46] (phone six values); blur [0,1,1,1.7,2.4] |
| Lyric share bar | NP/LyricsPane.swift:418-501 | selection non-empty or sharePicking | see the next rows | capsule white 10%; padding 12 horizontal, 8 vertical |
| Share counter | NP/LyricsPane.swift:420 | Share bar | none | "n/250 characters" subheadline medium white 80% |
| Card format menu | NP/LyricsPane.swift:425-433 | Share bar once a card image exists | Menu: "Standard card" / "Story · 9:16"; label "Card" or "9:16" (aspectratio); a11y "Share card format" | caption semibold |
| Save card to Photos | NP/LyricsPane.swift:434-441, 644-666 | iOS; share image data present | square.and.arrow.down → PHPhotoLibrary addOnly; result alert | icon button; a11y "Save to Photos" |
| Share (ShareLink) | NP/LyricsPane.swift:442-452 | Share image present | ShareLink "Share" (square.and.arrow.up) with SharePreview "<title> — lyrics" | subheadline semibold white |
| Export lyric video button | NP/LyricsPane.swift:462-470 | selection non-empty | presentVideoExport (builds timed lines, opens sheet); a11y "Export lyric video"; help "Export a timed lyric video" | video.badge.plus; semibold white |
| Share bar Done | NP/LyricsPane.swift:471-481 | Always in share bar | clears selection, card, video state and sharePicking | subheadline semibold white |
| Share-picking entry (header) | NP/NowPlayingView+Lyrics.swift:76-84 | displayedLyrics non-empty | toggles sharePicking; label "Share lyrics" or "Stop picking lyrics" (xmark) | GlassCircleButton 34pt |
| Lyrics attribution and Change | NP/LyricsPane.swift:346-364, 669-686 | sourceVisible and attribution text non-nil | "Change" → showLyricsSources (LyricsProviderSheet) | subheadline medium white 72%; Change: plain, capsule white 14%, semibold white |
| Alignment message and Retry | NP/LyricsPane.swift:260-275 | alignmentState != idle with message | Retry (bordered, tint white) → onRetryAlignment when canRetry | caption medium white 78% |
| Translation note | NP/LyricsPane.swift:256-259 | translator non-nil | LyricsTranslationNote (UI/LyricsLanguageSheet.swift:233) | padding 12 horizontal |
| Lyrics options button | NP/NowPlayingView+Layouts.swift:358-371; Stage:176-181 | pane == .lyrics (wide and stage) | opens lyricsToolsSheet; a11y "Lyrics options" | wand.and.stars 16pt semibold white 90%; 42pt chromeGlass circle |
| Sing button | NP/NowPlayingView+Lyrics.swift:61-69 | Lyrics header, always | opens SingControlSheet; a11y "Sing"; help "Adjust vocal reduction" | mic / mic.slash.fill (selected when singLevel > 0.001); GlassCircleButton |

## Lyric share card and video export

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LyricShareCard | NP/LyricShareCard.swift:22 | Rendered @2x by ImageRenderer in LyricsPane.renderShareCard (NP/LyricsPane.swift:601-642) into shareImage and PNG | none (static image; storyFormat sets height 960) | 540pt wide, padding 28; tint wash with accent 38% → black 86% gradient; title headline white; artist subheadline white 70%; lyric 36/32/28pt semibold by character count; sub-line 68%; gap "(…)" title3 semibold white 40%; footer "BitChord" caption and artist white 55%; artwork 56pt radius 10 |
| LyricShareVideoCard | NP/LyricShareVideoCard.swift:38 | Per frame in export; static preview in ExportView:126 | none (a11y hidden) | scaled to output size; active line opacity fade-in 0.35s from 38%; upward drift 12pt; others 38%; same tint and footer |
| TimedShareLineBuilder | NP/LyricShareVideoCard.swift:189-276 | presentVideoExport (NP/LyricsPane.swift:525-549) | none (non-visual) | untimed lines 3.5s; gap mark 1.2s; min line 0.5s |
| LyricShareVideoExporter | NP/LyricShareVideoExporter.swift:90 (config :16, progress :37, result :47, error :54) | startExport (NP/LyricShareVideoExportView.swift:344-394) | CancellationHandle.cancel() from view | non-visual; temp mp4 "bitchord-lyric-video-<UUID>.mp4"; 30fps; 1080x1080 or 1080x1920; audio muxed only from permitted local file |
| LyricShareVideoExportView | NP/LyricShareVideoExportView.swift:21 | Sheet from share bar "Export lyric video" (NP/LyricsPane.swift:487-500) | toolbar "Done" (not while exporting); interactiveDismissDisabled while exporting; closing mid-export cancels | NavigationStack; title "Lyric Video", inline |
| Export configuration phase | NP/LyricShareVideoExportView.swift:120-188 | phase .configuring (initial) | Picker "Format": "Square · 1:1" / "Story · 9:16" (segmented, a11y "Video format"); "Export Video" (video.badge.plus; borderedProminent, large) | preview card 270pt wide, radius 12, shadow 8; "N lines · m:ss" (text.quote); audio line: speaker.wave.2 "Includes audio from your library" or orange speaker.slash "Silent video — no local audio available" |
| Export progress phase | NP/LyricShareVideoExportView.swift:192-235 | phase .exporting | "Cancel Export" (xmark.circle; bordered, large, role cancel) → cancellation handle and task cancel | linear ProgressView max 280pt; "Rendering lyric video…" headline; "NN% · m:ss of m:ss" monospaced subheadline secondary |
| Export finished phase | NP/LyricShareVideoExportView.swift:239-296 | phase .finished | "Share Video" (ShareLink, square.and.arrow.up; borderedProminent); "Save to Photos" (square.and.arrow.down; bordered; iOS) → PHPhotoLibrary addOnly; "Export Another" (borderless, secondary) → configuring | checkmark.circle.fill green 56pt; "Video Ready" title2 semibold; "N lines · m:ss · with audio" |
| Export failed phase | NP/LyricShareVideoExportView.swift:300-340 | phase .failed | "Try Again" (arrow.clockwise; borderedProminent) → configuring; "Done" (borderless) → onDismiss | exclamationmark.triangle.fill orange 56pt; "Export Failed" title2 semibold; error text secondary |
| Save Video alert | NP/LyricShareVideoExportView.swift:111-115, 403-421 | After Save to Photos | OK (cancel role) | alert "Save Video"; messages "Saved to Photos." / "Allow BitChord to add photos in Settings to save this video." / "The video could not be saved to Photos." |
| Save Share Card alert | NP/LyricsPane.swift:388-392, 646-666 | After Save card to Photos | OK | alert "Save Share Card"; messages "Saved to Photos." / "Allow BitChord to add photos in Settings to save this card." / "The share card could not be saved to Photos." |

## Sheets and menus opened from Now Playing

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| AudioPipelineSheet | NP/NowPlayingView.swift:135-148 (UI/AudioPipelineSheet.swift:19) | Quality caption tap (NP/NowPlayingView+Transport.swift:61); More menu (UI/ActionMenus.swift:404, 690) | toolbar close: Button(role: .close) on iOS 26, else Button "Close" (xmark) | NavigationStack sheet, default detents |
| OutputDeviceSheet | NP/NowPlayingView.swift:149-169 (UI/AudioPipelineSheet.swift:840) | Audio output button (Pills:264-287); More menu | detents medium / large (resets to medium on open); drag indicator visible | sheet |
| ListenTogetherView | NP/NowPlayingView.swift:173-175 (UI/ListenTogetherView.swift:34) | Listen Together button (Pills:346-361) | wrapped in NavigationStack; contents not inventoried | sheet |
| Lyrics Options sheet (lyricsToolsSheet) | NP/NowPlayingView+Layouts.swift:373-406 | Lyrics options button (Layouts:358-371; Stage:176-181) | Form: "Change Lyrics Source" (text.magnifyingglass; opens LyricsProviderSheet after dismiss); "Adjust Lyrics Timing" (slider.horizontal.2.square; opens LyricsOffsetSheet after dismiss); if canvasBackdropURL: Section "Backdrop": Toggle "Animated Backdrop", LabeledContent "Backdrop Blur" (N pt), Slider 0-60 step 5; toolbar "Done" (confirmation) | NavigationStack; title "Lyrics Options"; grouped Form; macOS frame only |
| LyricsOffsetSheet | NP/NowPlayingView.swift:187-190 (UI/LyricsOffsetSheet.swift:20) | Adjust Lyrics Timing | contents not inventoried | sheet |
| LyricsProviderSheet | NP/NowPlayingView.swift:191-196 (UI/LyricsProviderSheet.swift:9) | Change button; "Choose a Source…"; Change Lyrics Source | contents not inventoried | sheet (shared with Settings) |
| SpeedPitchSheet | NP/NowPlayingView.swift:197-200 (UI/SpeedPitchSheet.swift:6) | More menu (UI/ActionMenus.swift:393, 679) | contents not inventoried | sheet |
| SingControlSheet | NP/NowPlayingView+Lyrics.swift:67-69 (UI/SingControlSheet.swift:10) | Sing button | contents not inventoried | sheet |
| QueuePlaylistPickerSheet | NP/UpNextPane.swift:1058-1130 | Queue header "Add"; section "Add all" (UpNextPane:903-915); selection bar "Playlist" (UpNextPane:359-367) | Section "New playlist": TextField "Title"; Picker "Privacy" (Private / Unlisted / Public); Button "Create" (disabled when title empty or adding); Section "Your playlists": checkbox rows; error section (red); toolbar Cancel and Add (confirmation, disabled when none selected) | NavigationStack; navigationTitle "Add N to Playlist"; Form-style List |
| NowPlayingMoreMenuContent | UI/ActionMenus.swift:551 (referenced from NP/NowPlayingView+Transport.swift:282-291) | More menu on iOS | not inventoried here (out of scope file); sets showSpeedPitch, showLyricsOffset, showPipeline, showOutputDevice | Menu content |

## Up Next (queue pane)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| UpNextPane | NP/UpNextPane.swift:16 | pane == .queue: stage (NP/NowPlayingView+Stage.swift:339-348) and wide right column (NP/NowPlayingView+Layouts.swift:308-311) | see the rows below; swipe gestures: playbackDeckScrollGesture (collapses deck on compact iOS scroll) | List plain, scrollContentBackground hidden; bottom 4% fade mask |
| Queue header (queueHeader) | NP/UpNextPane.swift:938-981 | Always | ArtworkView 56pt radius 8; title "Nothing playing" or current title (title3 semibold white); explicit mark; artist subheadline white 68%; Like star (signed in + videoId); Menu "More" (ellipsis) → SongActionButtons(showSleepTimer: true, showDebugLog: true) (UI/ActionMenus.swift:6) | 34pt white 14% circle; padding 24 horizontal |
| Queue playback pills (playbackControlPills) | NP/UpNextPane.swift:652-735 | Always in queue pane | Shuffle (shuffle; a11y "Shuffle", value On/Off; toggleShuffle); Repeat (repeat / repeat.1; cycles off → all → one; a11y "Repeat", value Off / Repeat all / Repeat one); AutoPlay (infinity; a11y "AutoPlay"; toggleAutoplay); AutoMix (AutomixGlyph 18; a11y "AutoMix"; toggleAutomix) | four equal capsules 36pt high, spaced 8; active accent glyph + white 24% fill; inactive white 14%; padding 24 horizontal |
| Queue title row | NP/UpNextPane.swift:63-123 | Always | "Queue" (title2 bold white) or "Selected N" in selection; search pill; "Select" (starts selection mode); "Add" (help "Add all to playlist"; a11y "Add all N to playlist"); in selection mode: "Select All", "Done" | callout semibold accent; headerSpacing 12; padding 24 horizontal |
| Queue search pill | NP/UpNextPane.swift:763-847 | Queue has rows | tap collapsed → opens field after 330ms; TextField "Find in queue" (submit dismisses keyboard, search return); close xmark (a11y "Close queue search") clears filter; Escape folds (UpNextPane.swift:290-298) | magnifyingglass accent (collapsed) in 32pt capsule; open: capsule white 12%, field max 280pt, smooth 0.3s |
| Previously Played section | NP/UpNextPane.swift:151-158 | History rows exist (show_queue_history on and playingIndex > 0) | disclosure Button (chevron.down / chevron.right); a11y "<title>, N tracks, expanded/collapsed" | headline medium white 78%; count caption white 55% |
| Upcoming section headers | NP/UpNextPane.swift:164-207 | Each non-empty tier: user, context, AutoPlay | disclosure Button; trailing music.note.list "Add all N to playlist" (hidden in selection mode; help "Add all to playlist"); titles from PlaybackQueuePolicy.sourceTitle (user / context album or playback context / autoplay) | headline medium white 78%; top padding 2.25 (primary) or 12 |
| Previously played row (historyQueueRow) | NP/UpNextPane.swift:448-510 | History rows | tap → controller.playQueueItem(at:) (or toggle selection in selection mode); selection checkbox (checkmark.circle.fill / circle); trailing arrow.counterclockwise (hidden in selection); a11y "Play <title>, previously played" | artwork 44 radius 6; title body medium white; artist caption white 65%; gutters 24 |
| Upcoming queue row (queueListRow) | NP/UpNextPane.swift:512-615 | Each upcoming row | tap → playQueueItem (or toggle selection); selection checkbox leads; drag handle line.3.horizontal (a11y "Drag to reorder"; onDrag with "section:index" payload); context menu "Move Earlier" / "Move Later" / "Remove" (or "Select" / "Deselect" in selection); a11y actions Move Earlier / Move Later; swipe delete and onMove via List | artwork 44 radius 6; title body medium white; artist caption white 65%; handle white 40%, 28x44 |
| Selection action bar | NP/UpNextPane.swift:355-395 | selectionActive | "Playlist" (plus, bordered; disabled without selection or while busy) → playlist picker; "Remove" (trash, bordered, tint red) → removeQueueEntriesWithUndo; "Cancel" (bordered) → clear selection | callout semibold; ultraThinMaterial rounded 16; bottom overlay padding 24 horizontal |
| Undo notice bar | NP/UpNextPane.swift:401-419 | controller.queueUndoManager.notice non-nil | "Undo" (plain, accent) → controller.undoQueueEdit(token:) | callout white message (1 line); ultraThinMaterial Capsule; move-bottom + opacity |

## Empty, loading and error states

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Lyrics: no track | NP/LyricsPane.swift:232-235 | hasTrack false (nothing playing) | none | "Play a song to see lyrics here." title3 white 60% |
| Lyrics: loading | NP/LyricsPane.swift:236-239 | loading true | none | ProgressView regular, tint white |
| Lyrics: no lyrics | NP/LyricsPane.swift:240-253 | lines empty, track present | "Choose a Source…" (bordered, tint white) → LyricsProviderSheet; shown only when onChooseSource set | "No lyrics for this track." title3 white 60%; VStack spacing 14 |
| Lyric strip: status line | NP/LyricStripView.swift:335-353 | Strip has no line to show (unsynced, no lines, or between lines with no lead) | none (caller button disabled when no current line) | rounded 13pt medium; "Looking for lyrics…" (white 50%) / "No lyrics for this track" (50%) / "Lyrics off" (40%, when track present) / empty |
| Lyric strip: instrumental break | NP/LyricStripView.swift:301-333 | gap row active | none; a11y "Instrumental break" | three 6pt dots lighting in turn over the gap; static 55% dots under reduce motion |
| Lyric strip: unsynced line | NP/LyricStripView.swift:187-190 | document not synced | none | status line (see above) |
| Playback error block | NP/NowPlayingView+Pills.swift:139-166 | controller.lastError non-empty | Retry → togglePlayPause, hidden while buffering | "Waiting for a connection." (network / notConnected), "Playback couldn't continue." (other), offline text passed through; caption white 76% |
| Buffering | NP/NowPlayingView+Transport.swift:204-209, 224 | controller.isBuffering | Play button shows spinner; a11y "Buffering" | ProgressView regular tint white, 38pt in 92pt hit area |
| Quality upgrading | UI/NowPlaying/PlaybackQualityBadge.swift:22; NP/NowPlayingView+Transport.swift:369-384 | codec empty and racing lossless | none | "Upgrading Quality" caption; searching pulse 0.9s autoreverse, opacity 0.48 |
| Live broadcast | NP/NowPlayingView+Transport.swift:23-26, 69-74 | isLiveBroadcast | no slider; "LIVE" with red 6pt dot in trailing slot | static capsule; "LIVE" bold caption |
| Queue: nothing playing | NP/UpNextPane.swift:125-138 | no current track and no upcoming | "Find Music" (sets appModel.requestedTab = .search, focusSearch, searchFocusTrigger, closes player) | "Nothing playing." callout white 55% |
| Queue: no search matches | NP/UpNextPane.swift:142-150 | search text present and no matches | none | "No queue matches" callout white 55% |
| Queue: empty | NP/UpNextPane.swift:208-218 | no upcoming rows and no search | none | "Queue Is Empty" callout white 55%, zero-gutter insets |
| Undo / selection busy | NP/UpNextPane.swift:369-390, 509 | queueSelection.busy | buttons disabled | disabled bordered buttons |

## Widget and Live Activity

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| BitChordMediaWidget (kind "BitChordMediaWidget") | WGT/BitChordWidget.swift:161-171 | Home Screen widget gallery; StaticConfiguration with MediaWidgetProvider | none; tap anywhere → widgetURL bitchord://open-player (WGT:69); display name "BitChord"; description "Now-playing state, transport controls, and a tap back into the player." | families: systemSmall and systemMedium only (no lock-screen families) |
| BitChordWidgetBundle | WGT/BitChordWidget.swift:173-178 | @main entry point | none | single widget in bundle |
| Widget: session content, small (systemSmall) | WGT/BitChordWidget.swift:75-98 | entry.hasSession true | artwork, title, artist, status row; no buttons on small | artwork 56x56 radius 9 continuous; title callout semibold 1 line; artist caption secondary; status row: pause.fill / play.fill 10pt bold + "Playing" (accent) or "Ready to play" (secondary), caption2 medium; VStack 8, padding 4 |
| Widget: transport row (systemMedium) | WGT/BitChordWidget.swift:99-116 | family != systemSmall and session present | backward.fill (WidgetTransportIntent "previous", disabled unless canPrevious); pause.fill / play.fill (intent "toggle"); forward.fill (intent "next", disabled unless canNext) | title3 font; tint primary; HStack spacing 16 |
| Widget: no session (placeholder) | WGT/BitChordWidget.swift:119-125 | No snapshot in App Group defaults (widget.title missing) | none | music.note secondary icon + "BitChord" callout semibold; VStack spacing 6 |
| Widget: artwork fallback | WGT/BitChordWidget.swift:129-146 | artwork data missing or unreadable | none | gradient top → bottom (0.12,0.10,0.16) → (0.05,0.05,0.08); music.note white 55% |
| Widget: container background | WGT/BitChordWidget.swift:69-70 | Always | none | containerBackground .fill.tertiary |
| MediaWidgetProvider timeline | WGT/BitChordWidget.swift:33-61 | System snapshot, placeholder and timeline | none (data only); reads App Group keys widget.title, widget.artist, widget.playing, widget.canNext, widget.canPrevious, widget.artworkPath; policy .never (push-driven reloads) | non-visual |
| WidgetTransportIntent | WGT/BitChordWidget.swift:180-194 | Transport buttons in medium widget | writes command ("previous" / "toggle" / "next") to App Group key widget.command; title "BitChord Transport"; isDiscoverable false | non-visual |
| NowPlayingActivityAttributes | SH/NowPlayingActivityAttributes.swift:8-40 (ContentState :9-37) | Shared ActivityKit attributes; the app's controller only touches existing activities | ContentState fields: trackID, title, artist, isPlaying, position, duration, positionUpdatedAt, playbackRate, artworkPath; progressInterval and displayedPosition helpers | non-visual; defined under #if os(iOS) |
| Live Activity UI (lock screen, Dynamic Island) | none in AppleApp (no ActivityConfiguration) | Not rendered anywhere | Compact leading / trailing, minimal and expanded regions: none defined; no lock-screen view defined | No visual; app never requests an activity (PlaybackSession/NowPlayingActivityController.swift:5), it only ends existing ones (:9) |


# Fragment 4: iPhone/iPad SwiftUI UI, Library + Search + Detail + Spotify

Scope: iOS branches only; `#if os(macOS)` skipped. Shared helpers used here (EmptyStateView, ShelfCardView, ShelfCardTap, `shelfCardContextMenu`, ShelfCardActionButtons, SongRow/`songContextMenu`, ReplayHeroSection, HomeFeedContent, SignInBanner, DownloadManagerView, SMBLibraryView, WebDavLibraryView, TopBarAccountButton, TopBarLeadingItems, ProfileCircleButtonStyle, ShelfCarousel, FeedSectionHeader, ShelfScroller, HeroCard) are declared outside this scope and are only referenced. Items marked "(grep)" were located by pattern search and not read line-by-line.

## Home tab

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| HomeView (tab root) | Library/HomeView.swift:13 | Home tab (root PageStack) | Toolbar: TopBarLeadingItems (BitChord logo); trailing CustomizeHomeButton, TopBarAccountButton; `.refreshable` reloads chips or feed; `.onChange(scenePhase)` refreshes Recents and Top Picks | Nav title = greeting ("Listen Now", or "Good morning/afternoon/evening, {first name}"); ScrollView, LazyVStack spacing 28, padding 24 h / 20 v |
| HomeView loading | Library/HomeView.swift:169 | feed.phase == .loading | HomeFeedSkeleton (no controls) | Shimmer blocks mirroring final layout |
| HomeView failed | Library/HomeView.swift:171 | feed.phase == .failed | EmptyStateView "Your feed couldn't load" + message; button "Retry" → feed.load() | EmptyStateView, bchMusicNote icon |
| Sign-in banner (in Home) | Library/HomeView.swift:187-189 | signed out | SignInBanner → auth.loginPresented = true | Full-width rounded card, quaternary fill |
| Pagination footer | Library/HomeView.swift:206-221 | feed.paginationError set | Label "More items couldn't load" (exclamationmark.circle); button "Retry" → loadMore() | .subheadline, padding 14, `.quaternary.opacity(0.45)` r12 |
| Loading-more skeleton | Library/HomeView.swift:206-208 | feed.loadingMore / loadingShelves | SkeletonShelf (a11y "Loading more shelves") | Skeleton |
| Customize Home button | Library/HomeLayoutEditor.swift:172-184 (used HomeView:38) | Home toolbar, topBarTrailing | Button → sets homeEditorPresented | Image `slider.horizontal.3`; a11y "Customize Home sections"; help "Customize Home" |
| Customize Home sheet | Library/HomeLayoutEditor.swift:17; presented HomeView:52-57 | sheet from Home toolbar | NavigationStack List titled "Customize Home" (inline); toolbar cancellation "Done" (dismiss); primaryAction EditButton (Edit/Done, drag reorder); footer text per platform | presentationDetents [.medium, .large] |
| Customize Home: Sections list | Library/HomeLayoutEditor.swift:51-73 | sheet, section header "Sections" | Tap row → toggle visibility; drag handle in Edit mode (onMove); row shows circle / checkmark.circle.fill (accent) and "Hidden" caption when off | Section; title .primary or .secondary; font .title3 icon |
| Customize Home: Speed Dial toggle | Library/HomeLayoutEditor.swift:74-82 | sheet, second Section | Toggle "Speed Dial" → HomePrefs.setSpeedDialEnabled; footer "Show YouTube's Listen again shelf as a grid on Home." | Native Toggle |
| Customize Home: Reset | Library/HomeLayoutEditor.swift:98-105 | sheet safeAreaInset bottom | Button "Reset to Default" → prefs.resetLayout(); disabled when layout is default | .bordered, padding 16 |
| HomeChipBar | Library/HomeChips.swift:159-184 | Home top, when feed.chips non-empty | Chip tap toggles selection (same chip clears); haptic selectionChanged | Horizontal capsules: subheadline medium, padding 14 h/8 v; selected = Color.primary fill with systemBackground text; unselected primary 10% opacity; spacing 8; padding 24 h, 14 bottom |
| HomeChipItem | Library/HomeChips.swift:186-218 | inside HomeChipBar | Button (plain) | Capsule, .snappy 0.2s animation, .isSelected trait |
| HomeChipContent loading | Library/HomeChips.swift:232 | chip selected, loading | FeedSkeleton | Skeleton |
| HomeChipContent failed | Library/HomeChips.swift:234-242 | chip load failed | EmptyStateView "Couldn't load" + message; "Retry" → state.refresh() | EmptyStateView, padding 24 h / 20 v |
| HomeChipContent empty | Library/HomeChips.swift:246-255 | chip has no shelves | EmptyStateView "Nothing here yet" / "This category has no shelves right now." (no button) | EmptyStateView |
| HomeChipContent shelves | Library/HomeChips.swift:257-289 | chip loaded | ShelfCarousel per shelf (inset 24); pagination ProgressView "Loading more"; "More items couldn't load" + Retry → loadMore() | LazyVStack spacing 28; same footer style as Home |
| RecentShelf | Library/HomeView.swift:594-680 | Home feed, first shelf titled "Recents" | Header "Recents" (title2 bold) + subtitle; view-toggle Button (grid/list icon) persists `home_recents_view_type` | LIST: 2 columns × 4 rows of 48pt track rows in horizontal rail, padding 24 h, height 4×56+4. GRID: HeroCard tiles, side = min(width×0.70, 320), height side×0.92+4 |
| Recents view-toggle button | Library/HomeView.swift:626-639 | header trailing | Button toggles LIST ↔ GRID; a11y "Switch to grid view" / "Switch to list view" (help too) | Icons bchGridView / bchListView 19 pt, frame 32×32, plain |
| RecentTrackRow | Library/HomeView.swift:685-751 | LIST mode, each row | Row body → controller.playRadio(context "Recents"); contextMenu via shelfCardContextMenu; ellipsis Menu (ShelfCardActionButtons) a11y "More actions for {title}" | 48pt artwork r7 (accent ring when current); title body medium (Theme.accent when playing); subtitle subheadline secondary; ellipsis 36×36 secondary |
| HomeFeedSkeleton | Library/HomeView.swift:249-553 | loading state | none (a11y hidden) | Mirrors layout: chip capsules 36 pt, sign-in banner card `.quaternary.opacity(0.3)` r14, Recents/Find-Your-Mood/Top Picks/shelf placeholders |
| Find Your Mood shelf | Library/FindYourMoodShelf.swift:221-290 | Home, placed by layout | Header "Find Your Mood" (headline) + "Show all" PushLink → MoodGridPage (a11y "Show all moods"); tiles → Task playMood (MoodStation); tile shows ProgressView while loading; all tiles disabled during load | Headline title; callout "Show all" tint with chevron; LazyHStack spacing 14; shuffled per seed |
| FindYourMoodTile | Library/FindYourMoodShelf.swift:295-341 | shelf and grid | Button → MoodStation.play; a11y "Plays this mood" | Square side×side, r12, shadow black 15% r5; mood background colour; white bchLogo (11 pt) top-trailing; name callout semibold below (1 line); hover fill primary 6% (Mac) |
| MoodGridPage | Library/FindYourMoodShelf.swift:351-393 | pushed from "Show all moods" | Grid of FindYourMoodTile; tap → MoodStation; nav title "Find Your Mood" (large) | 2-5 columns (~152 pt each), spacing 12/20, padding 24 h / 16 v |
| Speed Dial shelf | Library/SpeedDialShelf.swift:70-115 | Home, when speed-dial switch on (and not moved in editor) | Header "Speed Dial" (FeedSectionHeader); tile tap → ShelfCardTap (song starts radio; album/artist/playlist opens page); contextMenu shelfCardContextMenu | 3 rows × columns of square covers, gap 8, 3.35 columns visible, max tile 132 pt |
| SpeedDialTile | Library/SpeedDialShelf.swift:119-176 | inside Speed Dial | Tap ShelfCardTap; contextMenu; a11y label = title | r10 square cover; bottom gradient clear→black 60%; title caption2 medium white (1 line); PlayingBars capsule (black 52%) when playing; hover fill |
| SpeedDialSkeleton | Library/SpeedDialShelf.swift:183-212 | loading | none | Skeleton 22 pt title + grid blocks r10 |
| Top Picks shelf | Library/TopPicksShelf.swift:885-920 | Home, placed by layout | Header "Top Picks for You" (FeedSectionHeader); each card → TopPickCard | LazyHStack of cards, inset per ShelfScroller |
| TopPickCard | Library/TopPicksShelf.swift:1081-1194 | Top Picks row | latestRelease / newReleaseMix → PushLink DetailView(browseId); other kinds Button → handleTap: artistAndSimilar and personalStation → playRadio / mix shuffle; featuredArtist → artist top songs shuffled; discoveryStation → mix or discovery radio; mood → MoodStation. Disabled and ProgressView while loading | 3:4 tile r12, shadow; eyebrow caption2 medium (colour by kind); title callout semibold white (2 lines); subtitle caption2 white 78% (2 lines); bottom scrim; caption padding 12; hover fill. Titles: "{first name}'s Station" / "Your Station", "Discovery Station", "{artist} & Similar Artists" |
| TopPicksSkeleton | Library/TopPicksShelf.swift:1293-1327 | loading | none | 6 skeleton cards r12 |
| MoodGenrePlaylistsView | Library/MoodGenrePlaylistsView.swift:14-106 | pushed from Explore tile / search category tile | Shelves: title (headline) + "Show all" PushLink → LibraryGridView (only when >5 items); horizontal ShelfCardView (preferTrack); `.refreshable` reloads; failed EmptyStateView "Nothing here right now" + "Retry"; toolbar TopBarAccountButton | Nav title = category title (large); VStack spacing 28, padding 24 h / 20 v |
| ExploreView (tab root) | Library/ExploreView.swift:11-24 | Explore tab | Toolbar TopBarLeadingItems + TopBarAccountButton; content MoodDirectory | Nav title "Explore" |
| MoodDirectory | Library/ExploreView.swift:26-105 | inside ExploreView, and ShelfCollectionView | Grid of MoodTile → PushLink MoodGenrePlaylistsView; `.refreshable` reloads; failed EmptyStateView "Nothing to explore right now" + "Retry" (bchExplore icon) | Adaptive grid 2-6 cols (220 pt min), spacing 12, padding 24 h / 20 v |
| MoodTile | Library/ExploreView.swift:112-221 | Explore grid | Button (PushLink) | 1.72 aspect, r18; left solid stripe (28%) with duotone cover, bottom-left title headline bold white (2 lines), top black 24% wash |
| MoodTileSkeleton | Library/ExploreView.swift:224-233 | loading | none | `.quaternary` r18, aspect 1.72 |
| ShelfCollectionView | Library/ShelfCollectionView.swift:13-69 | pushed "Show all" for a shelf (grid of cards) | Nav title = shelf title; ProgressView "Loading collection…"; Retry button on error; cards ShelfCardView in fixed-side grid; pagination sentinel | Grid of cards, spacing 16/20 |
| MadeForYouView | Library/MadeForYouView.swift:18-175 | Library section "Made for You" (and landing shelf → "Show all") | Nav title "Made for You" (large); toolbar TopBarLeadingItems, TopBarAccountButton; signed-out EmptyStateView "Sign in for personalized picks" + "Sign In" (sets loginPresented); failed "Made for You couldn't load" + "Retry"; empty "No mixes yet" (no button); `.refreshable` | Adaptive LazyVGrid min 165 / max 215, spacing 18/24; padding inset 16 (phone) / 24 (regular) |
| MadeForYouGridCard | Library/MadeForYouView.swift:182-242 | Made for You grid | ShelfCardTap (mix opens detail; track card starts radio); contextMenu shelfCardContextMenu; play.fill overlay on hover (Mac) | Square art 215 r10, shadow; title subheadline semibold; subtitle caption secondary; explicit mark |

## Library tab and landing

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| LibraryView (tab root) | Library/LibraryView.swift:13-160 | Library tab | Toolbar (iOS): TopBarLeadingItems; ToolbarItemGroup trailing: capsule pill containing [clock button → YoutubeLibraryView "Recently Played"], divider, [plus Menu "Add to Library": "New Playlist" (signed-in, opens playlist picker), "Import from Spotify" (signed-in, sheet SpotifyLibraryView), "Scan a Folder" (file importer)], then TopBarAccountButton. Locked-section mode renders one section page without its own chrome | Nav title "Library"; capsule `toolbarChrome`, icons 15 pt, 40×34 hit areas; ProfileCircleButtonStyle |
| LibraryView.Section enum | Library/LibraryView.swift:24-36 | sidebar/iPad locked mode | labels: "Recently Played", "Songs", "Albums", "Artists", "Playlists", "Subscriptions", "Made for You", "Downloads", "On Device", "WebDAV" | n/a |
| LibraryLandingView | Library/LibraryLandingView.swift:17-126 | Library tab root body | Replay hero (ReplayHeroSection → appModel.openReplay); then shelves in order: Recently Played, Artists, Albums, Songs, Subscriptions, Made for You, Downloads, On Device, Playlists, WebDAV (if configured), SMB (if shares); `.refreshable`; signed-out or error variants | Vertical stack spacing 26, padding 16 v; cardSide 160 (phone) to 200 (iPad) |
| Signed-out prompt | Library/LibraryLandingView.swift:128-159 | Library, signed out | Button "Sign In" (borderedProminent) → auth.loginPresented | Card: `.thinMaterial` r16, separator stroke 0.5; icon circle accent 12% 56 pt with person.crop.circle.badge.plus; headline "Sign in for your library" + body text |
| Library loading | Library/LibraryLandingView.swift:84-94 | signed in, loading, nothing cached | FeedSkeleton | Skeleton, then Downloads / On Device still shown |
| Library error | Library/LibraryLandingView.swift:95-101 | signed in, load failed, nothing cached | EmptyStateView "Library couldn't load" + error text; "Retry" → loadShelves() | EmptyStateView, bchLibrary icon |
| Shelf header "Show all" | Library/LibraryLandingView.swift:250-271 | every landing shelf | Button "Show all" (chevron.right) → openLibraryShelf(tab) or PushLink | Title title2 bold; link callout medium Theme.accent with chevron caption semibold |
| cardPreviewShelf (Artists, Albums, Subscriptions, Made for You) | Library/LibraryLandingView.swift:273-296 | landing | Circular artist tiles (ShelfCardTap, shelfCardContextMenu) or ShelfCardView tiles | Artists/Subscriptions circular 160 pt, shadow; title subheadline semibold, subtitle caption |
| songPreviewShelf (Recently Played, Songs) | Library/LibraryLandingView.swift:326-362 | landing | Song tile → controller.play(queue, at: index, context "Recently Played" / "Songs") | Square art r10, shadow black 15%; title subheadline semibold; subtitle caption secondary |
| Downloads shelf | Library/LibraryLandingView.swift:364-419 | landing | Header "Show all" → DownloadsView; song tile → play downloads queue; empty → destinationHeroTile "Downloads / Offline library" (arrow.down icon) | Hero tile gradient (dark red/black), white symbol in 52 pt circle |
| On Device shelf | Library/LibraryLandingView.swift:421-463 | landing | Header "Show all" → OnDeviceView; track tile → play local queue; empty → hero tile "On Device / Local music" (music.note.house) | Hero gradient teal/dark |
| Playlists shelf | Library/LibraryLandingView.swift:465-485 | landing | Header "Show all" → SavedPlaylistsView; first tile LikedMusicTile (signed in) or NewPlaylistTile "New Playlist" (signed out → sign-in); then up to 8 playlist cards | Liked tile: purple-to-pink gradient with white hand.thumbsup.fill |
| LikedMusicTile | Library/LibraryLandingView.swift:796-824 | Playlists row | PushLink DetailView(browseId "VLLM", "Liked Music") | Gradient square r10, title "Liked Music" callout semibold, caption "Songs you liked" |
| WebDAV shelf (landing) | Library/LibraryLandingView.swift:487-510 | configured WebDAV | Header "Show all" → WebDavLibraryView; hero tile "WebDAV / Remote library" (cloud icon) | Hero gradient navy/black |
| SMB shelf (landing) | Library/LibraryLandingView.swift:516-544 | any SMB shares | Header "Show all" (PushLink SMBLibraryView); per share tile PushLink SMBLibraryView | server.rack icon; gradient dark green; caption shows share stateLabel |
| Library Recently Played (YoutubeLibraryView) | Library/YoutubeLibraryView.swift:17-208 | Clock button or landing "Show all" | Nav title "Recently Played"; "History" subtitle; section "Show all" PushLink; `New Playlist` tile → playlistPicker; `.refreshable`; EmptyStateView ×3 (lines 42, 51, 58); toolbar TopBarAccountButton | Standard list/grid |
| NewPlaylistTile | Library/YoutubeLibraryView.swift:210-244 | Playlists rows, library grid | Button → onCreate (playlist picker); a11y "New playlist" | r10 square with "New Playlist" (title) and "Saved to YouTube Music" caption |
| LocalM3uDetailView | Library/YoutubeLibraryView.swift:246-281 | local M3U playlist page | Nav title = playlist name; toolbar TopBarAccountButton | Standard |
| LibraryGridView (Show-all grid) | Library/LibraryGridView.swift:10-124 | pushed from Show all of any shelf / DetailView show-all | Searchable "Filter {title}"; toolbar Sort Menu (Picker "Sort by": Default, Title (A–Z), Title (Z–A)), a11y "Sort {title}"; TopBarAccountButton | Nav title (large); adaptive grid 150–180, spacing 16/20, padding 24 h / 16 v; playlists page leads with NewPlaylistTile; pinned playlists first in Default |
| LocalTrackCard | Library/LibraryGridView.swift:132-188 | local music grids | Button → play(); a11y "Plays this track" | Square artwork r8 with separator stroke; initials fallback; title subheadline medium (1 line); artist caption |
| DownloadsView | Library/DownloadsView.swift:17-~700 | Library "Downloads", landing "Show all" | Nav title "Downloads" (inline). Toolbar: TopBarLeadingItems, TopBarAccountButton, primaryAction "Manage downloads" (arrow.down.circle) → DownloadManagerView sheet. Trailing: sort Menu (Picker "Sort By": Title (A–Z), Title (Z–A), Artist, Album; a11y "Sort downloads"); search toggle "Search downloads" / "Close search"; more Menu "More downloads actions": "Manage Downloads…", "Downloads Settings" (opens settings), "Scan Local Folder…", "Delete All Downloads" (destructive, when any) | Segmented-looking capsule tabs Songs / Albums / Artists / Local with counts; hero header 14 pt r; search field TextField "Filter downloads" with clear "Clear Search" (xmark.circle.fill); padding 24 / 16 |
| DownloadsView hero actions | Library/DownloadsView.swift:260-300 | songs tab header | Shuffle Button (bchShuffle, a11y "Shuffle downloads"); Play/Pause Label "Play"/"Pause" (a11y "Play downloads") | Circular buttons; hero card `.primary.opacity(0.05)` r16 |
| DownloadsView Select mode | Library/DownloadsView.swift:603-655 | Songs tab, "Select" row (checkmark.circle, a11y "Select downloads") | Selection bar: "Done" (bordered, exits), "N selected", "Select All" (bordered), upload icon Button "Upload selected to WebDAV" (disabled unless WebDAV configured/selection), "Delete" (borderedProminent, destructive) | HStack padding 16 h / 8 v; selected rows opacity 0.55 |
| DownloadsView confirmations/alerts | Library/DownloadsView.swift:163-170, 685-700 | Delete All / Delete selected / upload summary | confirmationDialog "Delete all downloads?" → "Delete All Downloads" (destructive), Cancel; confirmationDialog "Delete the selected downloads?" → "Delete N downloads" (destructive), Cancel; alert "WebDAV upload" → OK | Standard dialogs |
| DownloadsView songs list | Library/DownloadsView.swift:661-683 | Songs tab | SongRow tap → play queue (or toggle selection in select mode); playNext, addToQueue (SongRow menu) | Plain list, row insets 24 h |
| DownloadsView empty states | Library/DownloadsView.swift:492-575 | no downloads / no matches | "No Downloaded Songs" + "Download individual tracks from any … menu or save an entire album using Download all." buttons "Downloads Settings" (plain text) and "Scan Folder" (Label folder); "Manage downloads" button; "No downloads match your search." | Cards `.primary.opacity(0.05)` r16 |
| DownloadsView albums/artists tabs | Library/DownloadsView.swift:750-780 | Albums / Artists tab | PushLink group row (album/artist) → detail page; caption "{artist} • N songs" | Artwork r10 |
| DownloadsView Local tab | Library/DownloadsView.swift:580-590 | Local tab | LocalMusicView(title "Local Music") when scanned; else EmptyStateView "No local music" + "Scan a Folder" button | EmptyStateView bchLibrary icon |
| OnDeviceView | Library/OnDeviceView.swift:15-~560 | Library "On Device", landing "Show all" | Nav title "On Device". Toolbar TopBarAccountButton. confirmationDialog "Clear the local library?" → "Clear Local Library" (destructive), Cancel (message: scanned tracks removed, files not deleted). Tabs Songs / Albums / Artists / Local (Tab enum line 26). Hero header "Local Music" with Shuffle (a11y "Shuffle local music") and Play/Pause Label (a11y "Play local music"). Trailing: sort Menu ("Sort local music"), search toggle ("Search local music"/"Close search"), more Menu "More on-device actions": "Choose Folder…", "Rescan Folder", "Clear Local Library" (destructive). Filter TextField "Filter local music" with "Clear Search" | Same chrome as Downloads; hero card r14 |
| OnDeviceView empty states | Library/OnDeviceView.swift:372-385 | no local music | "No Local Music Yet" + "Scan a folder of FLAC, ALAC, MP3, or M4A files…" Button "Choose Folder…" | Card primary 5% r16 |
| OnDeviceView no-match | Library/OnDeviceView.swift:484 | search empty | Text "No local music matches your search." | secondary text |
| OnDeviceView artist/album groups | Library/OnDeviceView.swift:498-547, 565-700 | Artists / Albums tabs | PushLink to LocalGroupPage / LocalArtistDetailView; artist detail: Play/Pause and Shuffle (Label), "Albums" and "Songs" section headers; nav title = group name | Circular artwork for artists (r110), r12 for albums |
| LocalMusicView | Library/LocalMusicView.swift:16-~398 | Downloads "Local" tab, SavedPlaylists "Browse Local Music" | Nav title; toolbar scan-folder Button (plus, a11y "Scan a folder"/"Scan a Folder") and TopBarAccountButton; tabPicker Picker "Category"; LocalSongsBrowser with Play and Shuffle Labels; SongFilterControls: "Filter this library" (toggles) and "Clear the filter"; sort Menu Picker "Sort By" (label local.sort.label); view Picker "View" | EmptyStateView ×5 (lines 139, 146, 156, 314, 321, 375, 382) |
| UnifiedSongsView | Library/UnifiedSongsView.swift:13-~284 | Library "Songs", landing "Show all" | Nav title; toolbar scan-folder + TopBarAccountButton; primaryAction "Scan a Folder"; Play / Shuffle Labels per section; "Try again" button (error); empty "Songs you add to your library show up here."; "On This Device" group with "Scan a folder to see its songs here too." | EmptyStateView (line 58); section headers title |
| UnifiedAlbumsView | Library/UnifiedAlbumsView.swift:12-250 | Library "Albums" | Nav title; toolbar scan-folder + TopBarAccountButton; `.refreshable`; album cells Button (line 162) → album detail; "On This Device" header; empty "No albums in the scanned folder." | EmptyStateView ×4 (lines 48, 194, 201, 208) |
| UnifiedArtistsView | Library/UnifiedArtistsView.swift:12-440 | Library "Artists" | Nav title; toolbar scan-folder + TopBarAccountButton; `.refreshable`; "Saved Artists" section; CircularArtistGridCard (shelfCardContextMenu); ArtistGroupRow PushLink; LocalGroupPage with Play/Shuffle Labels; empty "No artists in the scanned folder." | Circular artwork 110 r; title caption |
| SavedShelfView (Subscriptions) | Library/SavedPlaylistsView.swift:13-~118 | landing "Show all" Subscriptions, Library section | Nav title; `.refreshable`; toolbar TopBarAccountButton; EmptyStateView ×3 (lines 41, 50, 57) with subtitle "Channels you subscribe to show up here." | Standard grid |
| SavedPlaylistsView | Library/SavedPlaylistsView.swift:122-~591 | Library "Playlists" (landing "Show all") | Nav title; toolbar group: "New Playlist" (music.note.list), "Import from Spotify" (square.and.arrow.down), "Import Playlist File" (doc.badge.plus), TopBarAccountButton; sheet SpotifyLibraryView; fileImporter for CSV/TSV; sheet(item:) import progress with "Matching N of M tracks", ProgressView, "Cancel Matching" (role cancel); alert "Playlist Import" → OK; signed-out EmptyStateView "Sign in for your playlists" + "Sign In"; empty EmptyStateView "No playlists on this device yet" with "Import Playlist File" button and PushLink "Browse Local Music" (folder icon); section "On This Device" rows PushLink (subtitle "N of M tracks · source") with contextMenu "Delete Playlist" (trash, destructive); YouTube playlists PushLink (subtitle "N songs"); `.refreshable` | Import progress card `.regularMaterial` r16; rows standard list |
| CachedSongsView | Library/CachedSongsView.swift:11-158 (grep) | Cached Songs page (from Settings/Downloads) | Nav title "Cached Songs"; toolbar primaryAction "Clear All" (destructive) → confirmationDialog "Clear the song cache?" with "Clear {total size}" (destructive), Cancel, message "Every cached song is removed from this device. They will download again when played."; rows Button (play) with swipeActions trailing full-swipe "Remove" (trash, destructive) and contextMenu "Remove from Cache" (trash, destructive); `.refreshable`; EmptyStateView (line 32); loading ProgressView (a11y "Loading") | Row count line "N songs · size" (caption, secondary) |

## Search

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SearchView (tab root) | SearchView.swift:319-833 (see also :485-549) | Search tab; initialQuery from deep links | Nav title "Search" (large on phone; inline title row on wide iPad). iPhone: `.searchable` drawer always shown, prompt "Artists, Songs, Lyrics, and More", submit → performSearch(). iPad regular: TopBar items: iPadSearchPill (search button expands to pill), ToolbarSearchSourceSwitcher, TopBarAccountButton on compact. Source switcher: segmented Picker "Search source" (YouTube / Library / Addons) (line 839); changing source re-runs the field | Source switcher pill is glass; title bold 34 pt; results List .plain; `.id(requestToken)` resets scroll |
| Search source switcher | SearchView.swift:131-147, 838-848 | Top bar (iPad) or under title (phone) | Picker segments YouTube / Library / Addons (`SearchSource.label`) | Segmented, labels hidden on picker |
| iPadToolbarSearchPill | SearchView.swift:212-260 | iPad top bar | Tap search icon → expand (focus field); field `.submitLabel(.search)`; clear button "Clear search" (xmark) | Glass pill matching switcher height; a11y "Search" |
| Compact phone search drawer | SearchView.swift:293-316 | phone | `.searchable(... placement .navigationBarDrawer(.always))`, `.searchFocused`, `.onSubmit(.search)` | Native drawer |
| Filter chips (YouTube scope) | SearchView.swift:1651-1684 | after a committed search (showsFilters) | Capsule Buttons: All, Songs, Videos, Albums, Artists, Playlists → scope change with haptic and `.snappy` | Selected = primary fill with system background text; unselected secondary 12% fill; subheadline; padding 14 h/7 v; scroll padding 16 h |
| Library scope chips | SearchView.swift:1145-1178 | Library source with a term | Capsules All, Songs, Albums, Artists, Playlists → libraryScope | Same capsule style as filter chips |
| Suggestion list (typing) | SearchView.swift:1510-1551 | field being edited | Section "Suggestions": query-action row "Search “{term}”" (search); completion rows (search), arrow.up.left "Fill search with {term}" (fill without searching); typeahead media rows (capped 15, tap plays radio or opens page); Section "Recent" (3 matching recents) | Plain List, row chrome from `searchRowChrome`; magnifyingglass icon secondary |
| Results list | SearchView.swift:858-953 | committed term | Top result section (scope All only); sections Songs / Artists / Albums / Playlists / More (headers title3 bold); row tap: browse → PushLink DetailView (+ recents record), contextMenu `shelfCardContextMenu` (artists round); song row → SongRow play, play next, add to queue (SongRow menu); end-of-list ProgressView (load next page on appear) | Plain list; header title3 bold with 10 top padding; rows inset 24 h |
| Searching skeleton | SearchView.swift:872-879 | searching | 8 SkeletonBlock rows | Skeleton 52 pt |
| No results (YouTube) | SearchView.swift:880-881 | attempted, empty | EmptyStateView "No results" / "Nothing found for “{query}”." (no button) | EmptyStateView bchSearch icon |
| Search unavailable | SearchView.swift:882-883 | searchError | EmptyStateView "Search unavailable" + error text (no button) | EmptyStateView |
| Library source column | SearchView.swift:1048-1130 | source = Library | Signed-out and not scanned: EmptyStateView "Search your library" with button "Sign In"; empty term: "Search your library" + description; no results "Nothing in your library for “{term}”."; LibraryPartialFailureRow for songs and albums/artists/playlists with "Retry" | Sections Songs (SongRow), On This Device (SongRow), Artists, Albums, Playlists (section header title3 bold) |
| LibraryPartialFailureRow | SearchView.swift:2198-2214 | partial library error | Text "Couldn't load {category}" + Button "Retry" | subheadline semibold; retry subheadline |
| Addons source column | SearchView.swift:1217-1245 | source = Addons | Searching skeleton; error EmptyStateView "Sources unavailable" + message; empty "No results" "Nothing in your sources for “{query}”." | EmptyStateView bchSearch |
| Addon history / no addons | SearchView.swift:1247-1310 | Addons source, no term | If none: EmptyStateView "No addons yet" + "Add an addon in Settings ▸ Sources to search it here." button "Open Sources" → appModel.settingsPresented; if history: header "Recently Searched" + "Clear" (AddonSearchHistory.clear); per-term rows (clock icon; tap re-searches; xmark remove, a11y "Remove {term} from addon searches") ; otherwise text "Search your addons. Their addresses and order live in Settings ▸ Sources." | Row padding 6 v; xmark 11 pt tertiary, 28×28 |
| Landing history (no term) | SearchView.swift:1686-1807 | YouTube source, not editing, no results | `.refreshable` reloads categories; "Recently Searched" header with "Clear" (RecentSearchStore.clear); horizontal recent cards: tap opens (search or page), xmark "Remove {title} from recent searches"; track entries get songContextMenu | Recent cards `.primary.opacity(0.055)` r13, 52 pt artwork (circles for artists, r8 otherwise, magnifying-glass tile for queries); title subheadline semibold; caption "subtitle · type" |
| Browse Categories | SearchView.swift:1809-1857 | landing | Grid of SearchCategoryTile → PushLink MoodGenrePlaylistsView; loading redacted placeholders; failed "Categories could not load. {message}" + "Retry" (bordered); empty "No categories are available right now." | Title title3 bold; adaptive grid min 145/180/210, max 280, spacing 12; placeholder r12 aspect 1.75 |
| SearchCategoryTile | SearchView.swift:2123-2185 | Browse Categories | Tile tap (PushLink above) | Category tile, a11y label = title |
| TopResultSection | TopResultSection.swift:10-234 | Search YouTube results, scope All, top hit | Card "Top result" label; artwork; play/pause Button (.bordered Label Play/Pause; while buffering "Loading"; a11y "Pause playback while loading"); "Add to Playlist" (bordered, Label text.badge.plus → playlistPicker); "More" Menu (album/artist items with `Button(album)` → search "{artist} {album}"); long-press ContextMenuPreview; SongActionButtons (sleep timer off) | `.thinMaterial` r14 card; title bold; artwork clipped by ArtworkClipModifier (circle for artists) |
| BrowseNavigation primitives | BrowseNavigation.swift:10-227 | used across pages | PageStack (NavigationStack wrapper, route destinations); PushLink (value navigation, label Text overload); MacHistoryButtons Back / Forward (Mac only, skipped) | n/a |

## Detail pages (album, playlist, artist)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| DetailView (page root) | DetailView.swift:13-153 (iOS toolbar 113-120) | PushLink DetailView(browseId, initialTitle) from any row, shelf, Top Picks, search | Nav title empty until scrolled past header (then page title, inline). Toolbar: detailActionsMenu (ellipsis, a11y "More Options") and TopBarAccountButton. Alert "Rename Playlist" (TextField "Title"; "Save" → LibraryActions.renamePlaylist; "Cancel"). confirmationDialog "Playlist privacy": "Private", "Unlisted", "Public", "Cancel". `.refreshable` reloads. navigationDestination → LibraryGridView (show-all grid). Errors: EmptyStateView "Couldn't load" + error text + "Retry" | Skeleton (DetailSkeleton) while loading; hero header; 860 pt max content width; padding 24 h |
| detailActionsMenu | DetailView.swift:330-386 | DetailView toolbar | Menu items: "Share" (ShareLink), "Open in YouTube Music" (artists only, link), "Pin to Library" / "Unpin from Library" (pin / pin.slash; max-pin alert), "Rename Playlist" and "Playlist Privacy…" (owned playlists) | Circle 34 pt chromeGlass with white stroke 22%; ellipsis subheadline semibold |
| Release action row (album/playlist) | DetailView.swift:567-654 | page with songs | Wide: ShufflePill "Shuffle" (thinMaterial capsule) + PlayPill (labelled "Play"/"Pause"). Phone: CircleIconButton "Shuffle" + PlayPill icon-only. "Add to Library" / "Remove from Library" (checkmark / plus) when signed in with library id. "Search this list" / "Close search" (magnifyingglass / xmark) toggles filter field. releaseMoreMenu | Circles 52 pt (phone) / capsules (wide); row spacing 12 |
| Artist action row | DetailView.swift:575-607 | artist page | Shuffle (52 pt, veiled), Play circle (70 pt, toggles context), Subscribe / Unsubscribe star button (52 pt, disabled for guests or while subscribing; a11y "Subscribe"/"Unsubscribe") | Spacing 24; star fill when subscribed |
| releaseMoreMenu (More actions) | DetailView.swift:680-726 | release, empty playlist | CircleMenuButton "More actions" → "Play Next" (toast "Playing next: …"), "Add to Queue" (toast "Added N tracks to the queue"), "Pin" / "Unpin", CollectionDownloadActions (download state for the collection), then for owned playlists: "Reorder Songs" (iOS only, enters edit mode), "Rename Playlist…", "Privacy: {Private|Unlisted|Public}", "Remove Duplicates", "Delete Playlist" (destructive → confirmDelete) | Menu circle 36 pt secondary |
| Shuffle / Play pills | DetailView.swift:1901-1925 (ShufflePill), 1854-1893 (PlayPill), 1827-1851 (PlayCircle) | action row | ShufflePill: Button "Shuffle" (thinMaterial capsule); PlayPill: "Play"/"Pause" with a11y; PlayCircle: Pause/Play circle | Material capsule; accent tint on pills |
| CircleIconButton | DetailView.swift:1785-1822 | action row | Button with label a11y; supports active and disabled states; veiled style | 52 / 34 pt circle, glass or material |
| Artist hero | DetailView.swift:388-559 (grep: 445, 519) | artist page | "Signed by {artist}" signature label; related-artist PushLink to DetailView(artistId) | Full-bleed photo dissolving into page wash; name centred over the join |
| Songs list (playlist/album) | DetailView.swift:1140-1194 | detail page | Rows with SongActionButtons (play, playNext, addToQueue, playlistBrowseId and playlistOwned for owned playlists); onMove reorder (owned playlists); safeAreaInset "Reorder" / "Done" toggle (callout, trailing) on iOS; keyboard arrow navigation on Mac | Plain list, rows 58 pt min, listRowBackground clear, scroll disabled inside page |
| Section headers "Top songs", "Suggested", "Latest Release" | DetailView.swift:260, 1063, 1130 | detail page | Text headers only | title / headline weight |
| Add-song row | DetailView.swift:1312-1322 | owned playlist | Button "Add {song} to {page}" (tinted plus icon) | tint accent |
| Search-this-list field | DetailView.swift:764-771 | "Search this list" toggle | TextField with clear button "Clear Search" (xmark) | Inline field |
| Show-all grid | DetailView.swift:150-152, 1380 | Shelf "Show all" in detail page | Pushes LibraryGridView (navigationDestination) | Adaptive grid |
| DetailSkeleton | DetailView.swift:1689-1710 | loading | a11y "Loading" | Hero and row skeletons |

## Spotify import

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SpotifyLibraryView | SpotifyLibraryView.swift:11-183 (iOS toolbar 33-36) | sheet from Library "Import from Spotify" and SavedPlaylists "Import from Spotify" | Nav title "Spotify"; toolbar cancellation "Done" (dismiss). Not connected: text explaining the sp_dc cookie (Keychain only), button "Import from a link" (opens SpotifyImportSheet). Settings hint "Add it in Settings › Spotify Canvas, then come back." Connected: ProgressView (loading), playlist rows (Button, a11y = playlist name) that open SpotifyImportSheet; section header "Your Spotify library"; footer "Tap a playlist to import it — each track is matched to YouTube Music and you pick what to keep." | Insetted grouped Form/List sections |
| SpotifyImportSheet | SpotifyImportSheet.swift:12-655 (toolbar 82-96) | sheet from SpotifyLibraryView (`showImport`) | Nav title "Import from Spotify". Toolbar: cancellation "Cancel" (dismiss); confirmationAction: "Create Playlist" (createTitle, to YouTube Music) and "Save on This Device" (saveTitle), both disabled when no matches or matching. Link input: TextField "Paste a Spotify playlist link" + "Load Playlist" (disabled when empty or busy); picker rows of user's playlists (Button). Language Picker "Language" with custom TextField "Language name" (line 179); section footer "Language preference". Progress: ProgressView, "N of M" settled count, "Matching N tracks…", summary "N of M tracks will be imported…". Actions: "Save on This Device Instead" (Label internaldrive), "Downloading…" with Label download (queues offline downloads) | Form sections; row statuses from SpotifyImportRowView (ProgressView small) |
| SpotifyImportRowView | SpotifyImportSheet.swift:537-592 | rows in sheet | Row shows status (matched / choice / missing); no button of its own (grep) | Status text secondary; ProgressView small while matching |

## Notes

- Shared controls referenced but declared elsewhere (out of scope): ShelfCardActionButtons and `shelfCardContextMenu` (Play Next, Add to Queue, Pin, Go to Artist, etc.), SongRow / `songContextMenu`, ReplayHeroSection, HomeFeedContent, SignInBanner, EmptyStateView, FeedSkeleton, ShelfCardView, ShelfCardTap, DownloadManagerView, WebDavLibraryView, SMBLibraryView, TopBarAccountButton, TopBarLeadingItems, ProfileCircleButtonStyle, `toolbarChrome`, `chromeGlass`.
- MoodStation (Library/MoodStation.swift:17-168) is a playback helper, not a view; it drives Find Your Mood, Top Picks mood cards and the Show-all grid.
- Recurring visual language: capsule chips (primary fill when selected), `.thinMaterial` / `.regularMaterial` cards, `.quaternary` skeleton blocks, r10–r18 continuous corners, shadow black 15% r5 y2, accent `Theme.accent` for links.
- Grep-only (not read line-by-line): CachedSongsView, SpotifyLibraryView, SpotifyImportSheet row view, UnifiedSongs/Albums/Artists, OnDeviceView artist detail, LocalMusicView internals, DetailView hero header (lines 388-559).
- Item count: 114 rows across the tables above (38 Home, 39 Library, 20 Search, 14 Detail, 3 Spotify).


# Fragment 5: iPhone/iPad SwiftUI UI (Settings, Sources, Login, Downloads, Diagnostics, Listen Together, Feed/Radio/Replay/Recap, Video)

Base path for file:line references: `AppleApp/Sources/UI/` unless a path is shown. macOS-only branches (`#if os(macOS)`) are skipped. Visual style is the iOS style as written in the source.

## Settings root (iPhone compact form)

Root is `SettingsView` (`Settings/SettingsView.swift:16`). iPhone (compact size class) renders one scroll form (`compactForm`, `SettingsView.swift:548`). iPad (regular) renders `SettingsSplitView` (`Settings/SettingsSplitView.swift:14`) with a sidebar of `SettingsSection` (`SettingsView.swift:305`) and the selected section's form in the detail column. Sections are ordered: Account & Integrations, Sources, Sound & Quality, Playback, Downloads & Storage, Appearance, Advanced Options, Your Data & Backup, About & Updates.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SettingsView root (compact) | Settings/SettingsView.swift:16, body 125, compactForm 548 | Settings tab or sheet; `embedded` false wraps in `NavigationStack` with toolbar "Done" (145, `dismiss()`) | Search field "Search settings" (604-608, `.navigationBarDrawer(displayMode: .always)`); result count "N results" (581); empty result `ContentUnavailableView.search` (596); footer links GitHub / Developer / Discord (517-523) and "Licenses" push (526) | `Form` `.formStyle(.grouped)` (599), large title, `.tint(Color.accentColor)` (600); footer centered, footnote, tertiary tagline (512-540) |
| SettingsView root (iPad) | Settings/SettingsView.swift:656; Settings/SettingsSplitView.swift:14 | regular size class | Sidebar rows with SF Symbol + title (`SettingsSection.systemImage`, 324-336); detail = `settingsSectionPage` (772) | Two-column `NavigationSplitView` style; sidebar icon 18pt medium, selected tinted accent |
| SettingsSection enum | Settings/SettingsView.swift:305-337 | enum drives section order and titles | account, sources, audioQuality, playback, downloads, appearance, advanced, yourData, about | n/a (data) |
| Per-section footers | Settings/SettingsView.swift:495-508 | section footer | Audio Quality, Downloads, Playback, Advanced have footer text; others none | caption-like `Text` footers in grouped form |
| Alert "Higher refresh rate?" | Settings/SettingsView.swift:155-160 | `showPerfWarning` (set when High Performance toggled on) | "Cancel" (cancel) / "Turn On" → `highPerf = true` | system alert |
| Alert "Clear Song Cache?" | Settings/SettingsView.swift:161-171 | `confirmClearSongCache` (Downloads row) | "Cancel" / "Clear Cache" (destructive) → `StreamFileCache.shared.clear()`, note "Song cache cleared" | system alert |
| Alert "Clear Image Cache?" | Settings/SettingsView.swift:172-180 | `confirmClearImageCache` | "Cancel" / "Clear Cache" (destructive) → `ArtworkCache.shared.clear()`, note "Image cache cleared" | system alert |
| Folder importer | Settings/SettingsView.swift:181-187 | `pickingFolder` (Downloads "Folder" row) | system folder picker → `LocalLibrary.shared.scanPicked(url)` | system |
| Root sheets | Settings/SettingsView.swift:212, 213, 218 | `loginPresented`, `discordPresented`, `offerModelsSheet` | YtMusicLoginView (`loginSheet`, Settings/SettingsView+About.swift:215); DiscordLoginView; AutomixModelsSheet (`AutomixModelsSheet.swift:413`) | system sheets |

### Account & Integrations section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Account & Integrations row | Settings/SettingsView+Account.swift:13-29 | row in section "Account & Integrations" | PushLink → `AccountIntegrationsView` (`Settings/AccountIntegrationsView.swift:10`); subtitle from `accountSubtitle` (+Account:32): reason / "@name" / email / "Signed in" / "Sign in" | `SettingsLine` glyph person; trailing empty |
| Listen together row | Settings/SettingsView+About.swift:126-140 | row (appended to Account) | PushLink → `ListenTogetherView`; subtitle "In a party · CODE" or "Share a code and play the same music, in time"; `partyBadge` count when >1 member | `SettingsLine` glyph listenTogether |
| Spotify Canvas row | Settings/SettingsView+About.swift:141-153 | row (appended to Account) | PushLink → `SpotifyCanvasAuthView` (`Settings/SettingsPages.swift:80`); subtitle "Optional sp_dc cookie…" / "Cookie saved" | `SettingsLine` glyph canvas |

### Sources section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Manage Sources row | Settings/SettingsView.swift:456-459 | row | PushLink → `SourcesView` (`SourcesView.swift:19`) | `SettingsLine` glyph square.stack.3d.up |

### Sound & Quality section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Quality/audio page rows | Settings/SettingsView+AudioQuality.swift:20-43 | one row per `AudioSettingsPage` except technical (search expands to `AudioSettingsItem`s, 28-32) | PushLink → `AudioSettingsPageView` (`Settings/AudioSettingsPageView.swift:20`); subtitle = page.detail | `SettingsLine` with glyph per page (+AudioQuality:119-126: source→sources, processing→equalizer, output/technical→precision) |

### Playback section (root rows)

Playback is built by `buildPlaybackRows` (`Settings/SettingsView+Playback.swift:13`). Misc rows appended from the Appearance and Playback groups are listed in their own sections below.

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Crossfade | +Playback:31-44 | row | `SettingsSliderRow` 0–12 s step 1, valueText "Off" or "Ns"; disabled when `settingsAudioReadout.processingBypass` set; caption bypass reason | slider row, glyph crossfade |
| Automix [Beta] | +Playback:45-53 | row | `SettingsToggleLine` bound to `automix` | toggle row, glyph automix |
| Phrase Length | +Playback:54-67 | child row (indented 28 pt) | Picker Adaptive(0) / 8 bars / 16 bars → `controller.setAutomixPhraseBars`; disabled when !automix; footer caption when off | segmented/menu picker |
| Smart Sequencing | +Playback:68-76 | child row | Toggle `automixSequence`, disabled unless automix | toggle |
| Mix on Skip | +Playback:77-87 | child row | Toggle → `controller.setAutomixOnSkipEnabled`; disabled unless automix | toggle |
| LoopMix | +Playback:88-108 | child row | Toggle → `controller.setAutomixLoopmixEnabled`; disabled unless automix; caption when off | toggle |
| Skip Silence | +Playback:109-117 | row | Toggle `skipSilence`; subtitle explains Transparent/Dynamic mode inactive | toggle |
| Trim Leading and Trailing Silence | +Playback:118-125 | row | Toggle `trimEdges` → `PlatformSettings` put + `controller.refreshPlaybackRegions()` | `Toggle` (system) |
| Skip Non-Music Segments | +Playback:126-132 | row | Toggle `skipNonMusic` → put + refreshPlaybackRegions | `Toggle` (system) |
| Non-music Segments (caption) | +Playback:133-136 | child caption | none (text: Automix always uses boundaries) | caption secondary |
| Show Music Videos | +Playback:140-147 | row | Toggle `showMusicVideos` (`@AppStorage`) | toggle row, glyph video |
| Play Music Videos over Cellular | +Playback:148-151 | child row | `SettingsSubToggle` `videoOverCellular`, disabled unless showMusicVideos; caption "Inactive · Show Music Videos is off." | sub-toggle (indented 36 pt) |
| Diagnostic Reports | +Playback:152-154 | row | PushLink → `DiagnosticReportsView` (`DiagnosticReportsView.swift:9`) | plain PushLink label |
| Playback Speed | +Playback:155-165 | row | Slider 0.5–2.0x step 0.05, valueText "%.2fx" | slider row, glyph speed |
| Best Part button | +Playback:166-176 | row | Toggle → `controller.setBestPartEnabled` | toggle row, glyph bestPart |
| Play Alongside Other Apps (iOS) | +Playback:177-189 | row | Toggle → `controller.setMixWithOtherAudio` | toggle row, glyph musicOnly |
| Show Stats for Nerds | +Playback:190-197 | row | Toggle `nerdStats` | toggle row, glyph nerd |
| Stop Converting Video Songs to Audio | +Playback:198-208 | row | Toggle (inverted) `convertVideo` | toggle row |
| Prefer Music Only | +Playback:209-216 | row | Toggle `preferMusicOnly` | toggle row |
| Offline Playback | +Playback:217-230 | row | Toggle → `OfflinePlaybackPolicy.setEnabled`; on → `controller.offlinePlaybackEnabled()` | toggle row, glyph download |
| Play Next on Swipe | Settings/SettingsView+About.swift:56-65 | Playback (misc) | Toggle `swipeNext` | toggle row |
| Don't Repeat Songs in Current Session | +About:66-73 | Playback (misc) | Toggle `dontRepeat` | toggle row |
| Show Queue History | +About:100-107 | Playback (misc) | Toggle `showQueueHistory` → AppSettings | toggle row |

### Downloads & Storage section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Download Quality | Settings/SettingsView+AudioQuality.swift:48-56 | row | PushLink → `QualityPickerPage` (`SettingsPages.swift:10`): list of `AudioQualityOption.download` (Standard / High / Highest Available) with checkmark | plain row, subtitle "<label> per track" |
| Download over Wi-Fi Only | +AudioQuality:57-64 | child row | `SettingsSubToggle` `wifiOnlyDownloads`; orange "BLOCKING" badge when on and metered | sub-toggle |
| Export Compatible Downloads | +AudioQuality:65-74 | row | Toggle `exportDownloads` | toggle row, glyph sharedFolder |
| Folder (local music) | Settings/SettingsView+Storage.swift:13-29 | row | Button → `pickingFolder` (iOS, fileImporter) ; subtitle folder name or "No folder chosen"; chevron.right trailing | plain button row, glyph folder |
| Forget Folder | +Storage:30-46 | row (only if a folder is set) | Button → `LocalLibrary.shared.forgetFolder()`; clears name | plain button row, glyph forgetFolder |
| Filter Non-Music Audio | +Storage:47-54 | row | Toggle `filterNonMusic` | toggle row, glyph filter |
| Song Cache Limit | +Storage:88-107 | row | Slider 512–10240 MB step 512; valueText "Unlimited" or size; disabled when unlimited | slider row, glyph storage |
| Unlimited | +Storage:111-119 | row | Toggle `cacheUnlimited` → `AppSettings.setAudioCacheLimitBytes` + `StreamFileCache.trim()` | `Toggle` system |
| Show Cached Songs in Library | +Storage:123-130 | row | Toggle `showCachedSongs` (`@AppStorage`) | toggle row, glyph showCached |
| Clear Song Cache | +Storage:131-144 | row (Downloads, in "Free Storage" group on regular layout) | Button → `confirmClearSongCache` alert; subtitle "Song cache cleared" note | plain button row, glyph clearSongs |
| Clear Image Cache | +Storage:145-158 | row | Button → `confirmClearImageCache` alert; note "Image cache cleared" | plain button row, glyph clearImages |

Downloads section footer: "Exported downloads live in the shared Music folder…" (`SettingsView.swift:499-500`). Regular layout footer "Cache actions remove temporary files…" (758).

### Appearance section (root rows)

Built in `buildAppearanceRows` (`Settings/SettingsView+Appearance.swift:12`).

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| App icon | +Appearance:13-16 → `AppIconPicker` (`Settings/AppIconPicker.swift:13`) | row | Grid of icon options (name at :64); sets alternate icon | custom grid inside row, padding 4 |
| Appearance | +Appearance:17-30 | row (stacked) | Segmented Picker System / Light / Dark → `theme` | segmented `Picker`, leading pad 41 pt |
| Reduce Animation | +Appearance:31-38 | row | Toggle `reduceAnimation` ("Freezes the player gradient") | toggle row, glyph reduceMotion |
| Reduce Dynamic Blur | +Appearance:39-47 | row | Toggle `reduceBlur` ("Uses solid fills instead of frosted glass") | toggle row |
| Full-Screen Cover Art | +Appearance:48-55 | row | Toggle `fullBleed` | toggle row |
| Legacy Mesh Gradient | +Appearance:56-63 | row | Toggle `legacyMesh` | toggle row |
| Animated Cover Art | +Appearance:64-71 | row | Toggle `canvas` | toggle row, glyph canvas |
| Play Animated Cover over Cellular | +Appearance:72-76 | child (only if canvas) | `SettingsSubToggle` `canvasCellular` | sub-toggle |
| Artist Signatures | +Appearance:77-107 | row (stack) | Toggle → `AppSettings.setArtistSignaturesEnabled`; when on, TextField "Wikimedia URL (optional)" (roundedBorder, footnote) and caption "Leave blank to use Wikimedia Commons by default." | toggle + roundedBorder TextField |
| Synced Lyrics | +Appearance:108-115 | row | Toggle `syncedLyrics` | toggle row, glyph lyrics |
| Lyrics on Player | +Appearance:116-123 | row | Toggle `playerLyricLine` | toggle row |
| Hide Lyrics Preview | +Appearance:124-134 | row | Toggle → `PlatformSettings` key `hide_lyrics_preview` | toggle row |
| Keep Screen Awake | +Appearance:135-145 | row | Toggle → key `keep_screen_on` | toggle row, glyph performance |
| Show Total Duration | +Appearance:146-156 | row | Toggle → key `show_total_duration` | toggle row |
| Blur Unfocused Lyrics | +Appearance:158-161 | child (if syncedLyrics) | Toggle `lyricsBlur` | toggle row |
| Translation Language | +Appearance:162-169 | child (if syncedLyrics) | PushLink → `TranslationPreferenceView` (`Settings/LyricsSourcesView.swift:209`); subtitle "Follow the app language" or language name | plain PushLink row |
| Prefer Word-Synced Lyrics | +Appearance:170-177 | child (if syncedLyrics) | Toggle `syllableSync` | toggle row |
| Lyrics Sources | +Appearance:178-190 | child (if syncedLyrics) | PushLink → `LyricsSourcesView` (`Settings/LyricsSourcesView.swift:10`); subtitle = `LyricsSourceOption.summary` | plain PushLink row |
| Hide Volume Bar | Settings/SettingsView+About.swift:74-81 (Misc) | Appearance (misc) | Toggle `hideVolume` | toggle row |
| Hide Song Status | +About:82-89 (Misc) | Appearance (misc) | Toggle `hideSongStatus` ("Hides the Playing from caption") | toggle row |
| Hide Status Bar in Player (iOS) | +About:90-99 (Misc) | Appearance (misc) | Toggle `hidePlayerStatusBar` | toggle row |
| App Language | +About:154-171 (Misc) | Appearance (misc) | Picker (inline row label) System / English / Spanish / French / German / Portuguese / Hindi / Japanese / Korean / Chinese → `language` | row with `SettingsLine` label, picker menu |

### Advanced Options section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Automix Performance | Settings/SettingsView+Playback.swift:281-294 | row | PushLink → `AutomixPerformancePage` (`SettingsPages.swift:43`): Efficient / Balanced / Performance radio-style list with checkmark → `automixPerf`; subtitle "Up to N inference workers"; trailing mode label | `List` with Button rows, checkmark accent |
| Automix Models | +Playback:295-307 | row | PushLink → `AutomixModelsPage` (`AutomixModelsSheet.swift:671`); subtitle from store state (installed / not installed / update available) | plain PushLink row |
| High Performance Mode | Settings/SettingsView+Appearance.swift:201-223 | row | Toggle; turning ON raises `showPerfWarning` alert; OFF sets false; subtitle "Holding N Hz" or "Sustains a high refresh rate" | toggle row |
| Refresh Rate | +Appearance:224-239 | child (only if highPerf) | Segmented Picker of `PerformanceTuner.supportedRates` → `refreshRate` | segmented, leading pad 41 pt |
| Smart Version Alignment | Settings/SettingsView+About.swift:176-186 | row (Advanced) | Toggle `smartAlign` | toggle row, glyph align |

Advanced footer: "Analysis and display performance options…" (`SettingsView.swift:503-504`).

### Your Data & Backup section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Replay | Settings/SettingsView+About.swift:13-26 | row | Button → `appModel.replayPresented = true` (full-screen Replay, see Feed section) ; subtitle "Top songs, artists and genres" | plain button row, glyph replay |
| Work Out Genres | +About:27-36 | row | Toggle `replayGenres`; subtitle warns that artist names are sent to Last.fm | toggle row |
| Backup & Restore | +About:37-50 | row | PushLink → `BackupSettingsView` (`Sources/Backup/BackupSettingsView.swift:21`, not in scope); subtitle "Device snapshots to iCloud Drive, Google Drive or any folder" | plain PushLink row |

### About & Updates section (root rows)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Version & Updates | Settings/SettingsView+About.swift:207-212 | row | PushLink → `UpdatesSettingsPage` (`UpdatesSettingsPage.swift:3`); subtitle = `update.currentVersion` | `SettingsLine` glyph update |
| Open-source licenses | +About:190-205 | row | PushLink → `LicenseAcknowledgementsView` (`Settings/LicenseAcknowledgementsView.swift:5`; bundled text at :171) | `SettingsLine` glyph licenses |

## Settings sub-pages (pushed or presented)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| AccountIntegrationsView | Settings/AccountIntegrationsView.swift:10 | PushLink from Account row | See the Account and Login rows below | `Form` `.formStyle(.grouped)`, nav "Account & Integrations" (300) |
| Account: session warning | AccountIntegrationsView.swift:59-70 | shown only if `auth.sessionUnavailableReason` set | Text (no buttons) | Section, orange `exclamationmark.triangle.fill` + callout text |
| Account: signed-in header | :72-86 | `auth.signedIn` | Avatar (`accountAvatar`, 52pt circle, AsyncImage, :368-382) + name (headline) + email (subheadline secondary) | row with `padding 6` |
| Listen As | :95-109 | shown when `auth.listeningAs.profiles.count > 1` | PushLink → `AccountProfileSheet(scopedAccountId:)` (`UI/AccountProfileSheet.swift:11`); subtitle active profile / display name | `SettingsLine` glyph listenAs |
| Sign In (signed out) | :110-123 | `!auth.signedIn` | Button → `loginPresented = true` (YtMusicLoginView sheet); subtitle "Get personalized recommendations" | plain button row, glyph person |
| Sign Out | :126-132 | `auth.signedIn` | Button (destructive) → confirmationDialog "Sign Out" (:329-338): "Sign Out" destructive → `auth.signOut`; "Cancel" | destructive text row; dialog message "This removes the shared session from iCloud Keychain…" |
| Discord row | :134-146 | always | Button → `discordPresented` (DiscordLoginView sheet); subtitle `discordSubtitle` (:361-366): "Tap to connect" / "Connected, presence off" / "Sharing as @name" / "Sharing your listens" | plain button row, glyph discord |
| Discord info card | :148-156 | token set and not dismissed | Text warning about ToS + Button "Dismiss" (footnote semibold) → `discordInfoDismissed = true` | Section row, footnote secondary |
| Rich Presence toggle | :157 | token set | Toggle "Rich Presence" `discordRpc` | `Toggle` system |
| Lead with the song | :158 | token set | Toggle `discordUseDetails` | `Toggle` system |
| Customise the card | :159 | token set | Toggle `discordAdvanced`; when on reveals Picker Status (Online/Idle/Do Not Disturb/Invisible → `discordStatus`), Picker Activity (Listening/Playing/Watching/Competing → `discordActivity`), TextField "Activity name", Toggle "Swap title and artist", Toggle "First button" + TextField "First button text" (disabled when hidden), Toggle "Second button" + TextField "Second button text" (:161-180) | system form controls; section header "Rich Presence" (:186), footer placeholders text (:188-190) |
| Swap title and artist (simple) | :182 | token set and not advanced | Toggle `discordSwap` | `Toggle` system |
| ListenBrainz | :193-204 | Section "Scrobbling" | Toggle (`listenEnabled`) with subtitle "Connected" / "Enter a token to enable"; SecureField "User token" (:205) | toggle row, glyph listenBrainz |
| Minimum duration | :207-215 | Scrobbling | Slider 10–120 s step 5 → `scrobbleMin` (valueText "Ns") | slider row |
| Scrobble after | :216-224 | Scrobbling | Slider 0.25–0.9 step 0.05 → `scrobblePercent` (valueText "N%") | slider row |
| Scrobble delay cap | :225-233 | Scrobbling | Slider 30–480 s step 10 → `scrobbleMax` | slider row |
| Primary Artist | :234-247 | Scrobbling | Picker Track artist / Album artist → `scrobblePrimary`; subtitle explains lead-name rule | `Picker` with `SettingsLine` label |
| Resonance | :251-261 | Scrobbling | PushLink → `ResonanceSettingsView` (`Settings/ResonanceSettingsView.swift:12`); subtitle `resonanceSubtitle` (:351-359) | `SettingsLine` glyph listenBrainz |
| Scrobbling footer | :264-265 | Scrobbling | Text "Scrobble your listens to Last.fm, ListenBrainz and your own Resonance server." | footer |
| Last.fm toggle | :269-279 | Section (no header) | Toggle `lastFmEnabled` (triggers `controller.authoriseLastFm()` on enable); subtitle "Tap to sign in" / "Signed in as user" | toggle row, glyph lastFm |
| Scrobble Tracks | :281 | Last.fm enabled and session present | Toggle `lastFmScrobble` | `Toggle` system |
| Now Playing | :282 | same | Toggle `lastFmNowPlaying` | `Toggle` system |
| Sign Out of Last.fm | :283-289 | same | Button (destructive) → clears session/user, disables Last.fm | destructive text button |
| Authorise Last.fm | :291 | Last.fm not signed in | Button → `controller.authoriseLastFm()` | plain button |
| API key / Shared secret | :293-294 | Last.fm section | TextField "API key"; SecureField "Shared secret" | form fields |
| Last.fm footer | :296 | Last.fm section | Text "An API key and shared secret are required to authorise. Don’t share them." | footer |
| ManageAccountsView | Settings/ManageAccountsView.swift:14 | reached from Account Listen As / profile flow (not from root directly) | List "Saved Accounts" rows with "ACTIVE" badge, email, "N channels"; Button "Remove from This Device" (destructive) / trash Remove → confirmationDialog "Remove" (destructive) / Cancel; "Refresh Channels" (ProgressView while busy); "Add Account" (Label, person.badge.plus); empty description "Sign in to add a Google account." | Form/List with section header "Saved Accounts", footer "Removing an account only affects this device…" (:60) |
| LyricsSourcesView | Settings/LyricsSourcesView.swift:10 | PushLink from Appearance "Lyrics Sources" | Toggle per source with label + detail (:33-36) enabling `enabledBinding`; drag reorder (EditMode); Button "Reorder"/"Done" (:100); SecureField "API key" (PaxSeniX, :49) + "Remove Key" destructive (:54); SecureField "API key (sl_sk_…)" SpicyLyrics (:67) + "Remove Key" (:72); "Reset to Default" (:84); footers (:45, :62, :80) | grouped Form sections "PaxSeniX Key", "SpicyLyrics Key" |
| TranslationPreferenceView | Settings/LyricsSourcesView.swift:209 | PushLink from Appearance "Translation Language" | List of languages, "Follow the App Language" row with checkmark (:216) and each language with checkmark (:220) → `selection` | List; checkmark accent |
| ResonanceSettingsView | Settings/ResonanceSettingsView.swift:12 | PushLink from Scrobbling "Resonance" | Toggle "Scrobbling" (`enabled`, :39); TextField "Server" (:54), "Username" (:56); SecureField "API key" (:58); Button "Verify" (:63) with ProgressView "Verifying" (:68-70); status "Connected. Listens will scrobble to this server." (:76) / rejected message (:80); Button "Disconnect Resonance" destructive (:97); footer copy (:106); nav "Resonance" (:110) | grouped Form |
| AudioSettingsPageView | Settings/AudioSettingsPageView.swift:20 | PushLink from Sound & Quality page rows (page and focus) | Button "Apply to Current Track" (:50) with arrow.clockwise; Button "View Current Output" (:57) with hifispeaker → sheet with pipeline (:76-81, "Close" :81); Stream quality pickers Wi-Fi/Cellular (:111-113, via `qualityPicker` :336-341, Low/Medium/High/Highest Available); Picker Opus/AAC/Auto → `ytmCodecPreference` (:116-119); Picker Transparent/Enhanced/Dynamic → `controller.updateSoundMode` (:126-129); Picker Reference/Speaker/Headphone/DAC → `updateClarity(preset:)` (:145-149); Slider "Clarity Mix" 0–1 → `updateClarity(wet:)` (:156); Picker Normalization Track/Album (:165-167); SettingsSubToggle "Off on iPhone Speaker" (:171); Picker PCM 16 / Float 32 → `outputPcm` (:240-244); captions (:250, :62, :334) | grouped Form sections; output readout key/value rows (:346-351) with `textSelection` |
| QualityPickerPage | Settings/SettingsPages.swift:10 | PushLink from Download Quality and stream-quality rows | Button rows per option with title + detail and checkmark → `selection` | `List`, checkmark accent, subheadline secondary detail |
| AutomixPerformancePage | Settings/SettingsPages.swift:43 | PushLink from Automix Performance | Button rows Efficient / Balanced / Performance with detail, checkmark → `selection` | `List`, checkmark accent |
| SpotifyCanvasAuthView | Settings/SettingsPages.swift:80 | PushLink from Spotify Canvas row | SecureField "sp_dc cookie" (textContentType password) ; footer explains use | grouped Form; section header "Spotify Canvas Setup" |
| LicenseAcknowledgementsView | Settings/LicenseAcknowledgementsView.swift:5 | PushLink from About and footer "Licenses" | List of bundled license entries; `BundledLicenseText` (private, :171) for full text | List |
| UpdatesSettingsPage | UpdatesSettingsPage.swift:3 | PushLink from About "Version & Updates" | Section "Installed" ; Picker "Update channel" (stable/nightly) with detail text (:15-18); Section "Latest on the <channel> Channel": Button "What’s New" → sheet (WhatsNewSheet, `ReleaseHistory.swift:73`); status text; "Last successful check: date"; Button "Check for Updates" (ProgressView "Checking…" while busy); Section "Installation" twice (:39, :43) with text "The latest release page is the single place to find the published iOS IPA and Mac DMG." (:47); Section "Automatic Mac Updates" (macOS only) | Form `.grouped` (:56), nav "Version & Updates" (:57) |
| DiscordLoginView | DiscordLoginView.swift:6 | sheet from Account Discord row | Status Text (:14); DiscordWebView (:124-142, WKWebView); toolbar Close (:35) and Done (:39) | sheet, nav title "Discord" (:32) |
| Settings: non-view files | Settings/SettingsPersistence.swift (ViewModifiers only), Settings/AudioSettingsCatalog.swift (enums), Settings/LocalMusicEligibility.swift (helper), Settings/PerformanceTuner.swift (class) | n/a | non-view | n/a |

## Sources and library sources

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| SourcesView | SourcesView.swift:19 | PushLink from Settings "Manage Sources" (SettingsView.swift:458); `settingsSectionPage` for `.sources` (SettingsView.swift:773) | Loading: `ProgressView("Loading sources…")` (:58); error: `Label(error)` + Button "Try again" (:52-53) → reload; Section "Sources" footer "Tried from top to bottom. YouTube Music is the fallback." (:74); Button "Add Source…" (:64-69) → sheet SourceEditorSheet(new); toolbar Button "Reorder"/"Done" when addonCount>1 (iOS, :145) toggles EditMode; swipe trailing "Remove" (:225, red, trash) → alert "Remove addon?" (:163-175): "Remove addon" destructive / Cancel; JioSaavn confirmationDialog (:176-185) "Enable JioSaavn" destructive / Cancel; drag reorder via `.onMove(moveAddons)` (:234) and Move Up / Move Down (:496, :498) | `Form` `.formStyle(.grouped)` (:135), nav "Sources" (:137), `.refreshable` reload |
| Sources rows (SourceRow) | SourcesView.swift:530 (struct), rows at 194-220 | inside Sources section | Row shows position, name, health text, ceiling/quality-skipped label; tap for needs-server sources → SourceEditorSheet (`onClick`, :206); enable Toggle (`Toggle("", isOn:)`, :585; YouTube gets no toggle); context actions "Edit source" (:597), "Copy Share Link" (:598, addon only), "Check again" (:599, disabled while probing); "Try again" on probe failure (:577); drag handle for addons | List row; health line secondary text |
| Matching section | SourcesView.swift:77-117 | section "Matching" | Text labels "Track Length Tolerance" + "N s" value; Slider 0…max step 1 → `upgradeLengthSlackSeconds`; DisclosureGroup "How source matching works" (:102) with explanatory text | Section, footer "Maximum duration difference allowed…" (:116) |
| Self-Hosted Libraries (WebDAV row) | SourcesView.swift:119-125, row :243-270 | Section | Button "Manage" (if configured) or "Set Up" (:262, :266) → sheet WebDavSettingsSheet (:157); subtitle from `webDavStore.subtitle` or "Not set up" | HStack row, glyph externaldrive.connected.to.line.below accent |
| Global Proxy row | SourcesView.swift:127-133, row :318 | Section "Global Proxy" | Button "Manage" / "Set Up" → sheet GlobalProxySheet (:160-162) | footer long text (:132) |
| SourceEditorSheet | SourceEditorSheet.swift:12 | sheet from source row (item:) or Add Source | Nav title "Add an addon" / "Edit source" (:194); toolbar Cancel (:200), Add / Save (:189); TextField "https://…" URL (:66); TextField "Name (optional)" (:73); Section "Address" (:75-77) with `urlHelp`; Toggle "Automatically renew temporary URLs" (:82) → TextField "Renewal link from the addon provider" (:84); Section "Automatic renewal" with footers (:93-98) and warning (:96); Toggle "Allow local network sources" (:104) with Section "Local network" footer (:112-114); Section "Proxy" (:156-160): Picker "Route" Use app proxy / Direct connection / Custom proxy (:120-123); when Custom: Picker "Protocol" HTTP / SOCKS5 (not supported on Apple) (:126-128), TextField "Proxy host" (:130), "Port" (:136), "Username (optional)" (:140), SecureField password (:145); Button "Test" (:172) → result text (:181) | `Form` `.formStyle(.grouped)` (:193), NavigationStack |
| SourceListState | SourceListState.swift | observable state for the list | n/a (state) | n/a |
| WebDavLibraryView | WebDavLibraryView.swift:14 | Library → WebDAV tab / PushLink | Nav "WebDAV" (:23,:128); toolbar TopBarAccountButton (:29); states: `EmptyStateView` "No remote library yet" (:48-54, icon bchLibrary, no button, copy "Point BitChord at a WebDAV share in Sources…"); `ProgressView` large (:56); "Nothing on that share" (:58-64); "Can’t read that share" with failure message (:66-69); album list with `AlbumHeader` (:198); Section "Sync Conflicts" (:106) rows open `WebDavConflictAlert` sheet (:129) | list `.listStyle(.insetGrouped)` (:124) on iOS; `.inset` otherwise |
| WebDavConflictAlert | WebDavLibraryView.swift:307 | sheet from Sync Conflicts row | Text "“title” is in two places" (:319); "On this device" / "On the share" details (:326-333); Toggle "Apply to all N conflicts" (:338); Button "Keep Both" (:342); Button "Keep Remote — Delete Local Copy" destructive (:348); Button "Skip" cancel (:353); nav "Sync Conflict" (:359) | sheet, Form-like |
| WebDavSettingsSheet | WebDavSettingsSheet.swift:17 | sheet from Sources WebDAV row | Section "Share": TextField "https://cloud.example.com/dav" (:40), TextField "Username" (:50), SecureField password (:55); footer (:59); Button "Test Connection" with ProgressView (:67-69), "Checking…" (:78), error text red (:81), Label "That works." (:83); Button "Save" (:89); Button "Disconnect" destructive (:97) with footer "Forgets the address, the account and the password…" (:102); nav "WebDAV" (:107); toolbar Cancel (:114) / Close (:118) | `Form` `.formStyle(.grouped)` (:106) |
| SMBLibraryView | SMBLibraryView.swift:18 | Library → SMB | Nav "SMB" (:25); iOS toolbar Button "+" "Add a Share" (:31-41, `pickingFolder`) and TopBarAccountButton (:43); `fileImporter` folder (:64) → `store.addShare`; `.refreshable` rescanAll (:69); empty state EmptyStateView "No network shares yet" with button "Add Share" (:75-80); list `.listStyle(.insetGrouped)` (:97); Section "Shares" rows with remove Button(role destructive) (:125-131); "Scanning <name>…" ProgressView (:170-171); "No audio files found on this share…" (:177); Button "Rescan" (:187) on error | insetGrouped list, album rows `SMBAlbumHeader` (:240) |
| ConnectDevicesSheet | ConnectDevicesSheet.swift:9 | sheet; presenter not verified in this scope (not from Settings) | Nav "Connect" (:42), Button "Done" (:48); pairing states: code Text (:60), "Confirm this code matches on <peer>" (:64), "Waiting for <peer> to confirm this code" (:69), Buttons "Decline" (:79), "Accept" (:81), "Cancel" (:84); Section "Connected" (:143) with track + status line, Buttons "Hand Off Here" (:129), "Hand Off to <device>" (:134), "Disconnect" (:139); Section "Nearby Devices" (:203) with Button "Connect" / "Pair" (:195); Section "Paired Devices" (:248) with "Connect" (:233) and destructive remove (:239); Section "Manual Address" (:283): TextField "Address" (:262), TextField "Port" (:268), Button "Connect" (:273); Toggle "Allow Remote Control" (:294-298, footer :300) | `Form` `.formStyle(.grouped)` (:41) |
| GlobalProxySheet | GlobalProxySheet.swift:37 | sheet from Sources Global Proxy row | Toggle "Enable global proxy" (:83) with footer (:85); Picker "Protocol" HTTP (:90-93; "Unsupported (select HTTP)" placeholder); TextField "Proxy host" (:96), "Port" (:102), "Username (optional)" (:106), SecureField password (:111); Section "Endpoint" (:116); Button "Save" (:121); status rows "Enforced" (:128-130), "Not enforced" (:133-136), "SOCKS5 unavailable" (:139-142); Section "Scope" (:149); nav "Global Proxy" (:153); toolbar Cancel (:159) | `Form` `.formStyle(.grouped)` (:152) |

## Login and sign-in

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| YtMusicLoginView | YtMusicLoginView.swift:9 | sheet from Account Sign In (SettingsView+About.swift:215 `loginSheet`), Listen Together sign-in (ListenTogetherView.swift:113), root | Nav title switches on `auth.sharedSessionOffer` (:56); prompt Text (:23); toolbar Button "Close" (:65, `onDismiss`); offer state: Button "Use This Profile" (:73) → `flow.session.take`; offer copy "Use <name>’s BitChord session from <device>?" (:85); error reason text (:90); "Use This Session" button with ProgressView (:103-105); Button "Sign in another way" (:111) | WKWebView-backed (`LoginWebView` :355-403, UIViewRepresentable); card with RoundedRectangle 24 stroke overlay (:313) |
| YtMusicLogin state: taking | YtMusicLoginView.swift:152-154 | `flow.taking` | Text "Signing you in" / "Confirm your profile"; subtitle "Connect your YouTube Music profile to BitChord." | title + caption |
| YtMusicLogin state: loading profile | :166-167 | profile not loaded | ProgressView + "Loading your profile…" | centered |
| YtMusicLogin state: profile unavailable | :176-178 | profile load failed | Text "Review your profile on Google" + "Your profile details couldn’t be loaded. You can still review and confirm them on the Google page." | text |
| YtMusicLogin error | :184 | error present | Label(error, systemImage exclamationmark.circle) | label |
| YtMusicLogin state: verifying | :189-190 | verifying | ProgressView "Verifying your profile…" + "Finishing sign-in to BitChord." | ProgressView |
| YtMusicLogin confirm state | :195-200 | profile loaded | Text "Your library and recommendations will use this profile."; Button "Review Profile on Google" (:199-200, `onChoose`) | prominent button |
| Confirm / choose actions | :224-269 | layout adaptive (`ViewThatFits`-style pair) | Button "Use This Profile" (:253-254, `onConfirm`), Button "Choose another profile" (:267-269, `onChoose`) | full-width or inline per fullWidth |
| Profile card | :289-303 | profile shown | initials circle (:289), name (:299), subtitle (:303) | row |
| SignInCompletionStep | YtMusicLoginView.swift:125 | step inside login flow | state text per the rows above | per platform |
| DiscordLoginView | DiscordLoginView.swift:6 | sheet from Account Discord row | status Text (:14); nav "Discord" (:32); Close (:35) / Done (:39); DiscordWebView (:124-142) | sheet with nav bar |
| Sign-in banner (Feed) | FeedViews.swift:980 (`SignInBanner`) | Feed/Home when signed out | Text "Sign in to YouTube Music" (:990), copy "Personalized recommendations and your library, on every device." (:992), Button "Sign In" (:997, `onSignIn`) | rounded card `.quaternary.opacity(0.5)` radius 14 continuous (:1001) |
| Listen Together sign-in | ListenTogetherView.swift:189-209 | Listen Together when signed out | Button (Label, `rectangle.portrait.and.arrow.right`): "Sign in" / "Not signed in" → `signInPresented` ; footer "Listening together needs an account…" (:207) | inset grouped Section |

## Downloads

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| DownloadManagerView | DownloadManagerView.swift:10 | own NavigationStack (:45); presenter not verified in this scope | Searchable "Search downloads" (:146); toolbar: "Cancel All" (:150) when active jobs; Menu "Manage" (:156): "Retry All Failed" (:158) → started / waiting for Wi-Fi / waiting for network / none toasts, "Clear finished jobs" (:168), "Clear downloads on this device" destructive (:171) → confirmation "Clear all downloads?" | `List` default (iOS insetGrouped), nav "Downloads" (:145) |
| Section "Storage on this device" | :47-60 | always | LabeledContent "Saved downloads" and "Stream cache" (sizes); footer text (:50); Button "Clear Stream Cache" (:52) → `StreamFileCache.clear()` toast "Stream cache cleared"; disabled when 0 | List |
| Empty / no-match states | :61-66 | empty or search with no match | Text "No downloads match “query”" (:62); Text "No downloads yet. Save a track from Now Playing or a collection menu." (:64) | secondary text rows |
| Section "Downloaded collections" | :67-81 | collections exist | Per owner: title, progress + estimate (caption); buttons (borderless) "Refresh" (:74), "Retry" (:75), "Remove" destructive (:76) | VStack row |
| Section "Active (N)" | :82-101 | active jobs | per job: title, status line (caption secondary), `DownloadProgressIndicator`, Button "Cancel" (:94) → `store.cancel` + toast "Download cancelled" | HStack row |
| Section "Failed (N)" | :102-108 | failed jobs | `jobRow` (:199-205): title, message caption, Button "Retry" (:205) | jobRow |
| Section "Completed (N)" | :109-115 | completed jobs | `jobRow` (no retry) | jobRow |
| Section "On this device" | :116-143 | downloaded items | per item: title + artist (caption secondary); trash Button (role destructive, accessibility "Delete <title>") → confirmation "Delete this download?" ("Delete Download") → `store.delete(path)` | plain trash icon, secondary |

## Diagnostics

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| DiagnosticReportsView | DiagnosticReportsView.swift:9 | PushLink from Playback "Diagnostic Reports" (SettingsView+Playback.swift:152-154) | Text explainer (:18); Button "Save Diagnostic Report" / "Save Another Diagnostic Report" (:26); status text (:30) = message or saved filename; problem text (:43) (the "Show in Finder" button at :36 is macOS-only and skipped); Button "Clear Diagnostic History" destructive (:49) ; message (:56); nav "Diagnostic Reports" (:62) | grouped list/form (see file) |

## Listen Together and party

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| ListenTogetherView | ListenTogetherView.swift:34 | PushLink from Settings "Listen together" (SettingsView+About.swift:126-140) and Account flows | Form `.formStyle(.grouped)` (:100); nav "Listen together" (:101); top error Text in red callout (:87-96, only if no sheet); sheets: `sheet(item: $sheet)` (:149-164) — `.create` CreatePartySheet, `.joinCode` JoinPartySheet, `.confirm` JoinConfirmSheet, `.invite` InviteSheet; sign-in sheet (:113); server editor sheet (iOS, :168) PartyServerEditor | Form grouped; sheets default |
| Not in a party: sign-in section | ListenTogetherView.swift:189-209 | signed out | Button "Sign in" / "Not signed in" → sign-in sheet | Section, Label |
| Not in a party: landing | :211-223, `ListenTogetherLanding` (:676) | not in party | Button "Create a party" (`ListenTogetherLanding` :714-715; busy shows "Working…"; disabled unless signed in and server set) → `sheet = .create`; Button "Join existing" (:724-725) → `sheet = .joinCode`; text when no server (:735) | landing card with avatar `RoseHaloAvatar` (:754) and account name |
| Party code section | :227-267 | in party | Party code (monospaced 32pt, tracking 6, :230-235); Button "Copy code" (:241-245) → pasteboard + toast; ShareLink "Share" (:247-253) with link + code; Button "Invite" (:257-261) → `sheet = .invite`; footer `PartyCopy.codeFooter` (:265) | Section header "Party code"; code row clear background |
| Now playing | :291-300, `PartyNowPlayingRow` (:822) | in party | Section "Now playing" with track title / artist row | Section |
| Transport | :322-351, `PartyTransportButton` (:925) | in party | Three buttons in HStack: "Previous" (`backward.end.fill`, :325-330 → `party.previous()`), play/pause prominent (`PartyCopy.transportTitle`, :331-339 → `party.play()`/`pause()`), "Next" (:340-345 → `party.next()`); each disabled unless `canControl`; footer `transportLockedFooter` (:349-351) when controls locked | HStack, equal-width buttons |
| Queue | :354-391, `PartyQueueRow` (:874) | in party | Rows tap to play (`onPlay`, :887); remove destructive button (:913, "Remove <title> from the queue"); empty text `PartyCopy.queueEmpty` (:382); header `queueHeader(ahead:)` (:388) | Section |
| Host-only toggle | :410-413 | in party, host | Toggle (`hostOnlyBinding`) title `hostOnlyTitle` / subtitle `hostOnlySubtitle` | toggle row |
| Listening / members | :435-463, `MemberRow` (:957) | in party | Section header `listeningHeader(members:maxMembers:)`; member rows; "Party size" with count `maxMembers` (:450-462); footer `listeningFooter` (:437) | Section |
| Leave | :486-494 | in party | Button (destructive) "Leave the party" → subtitle `leaveSubtitle` | destructive text row |
| Recent activity | :514-527 | activities exist | Rows `PartyFormat.activityLine(entry)`; header "Recent activity"; footer `activityFooter` | Section |
| Server section | :540-600 | Advanced section | Header "Advanced" (:562); footer `serverFooter`/`serverLockedFooter` (:567); row "Party server" (:580) with ProgressView mini (:582) and status text (:585); tap → `serverEditorPresented` (iOS) | Section |
| CreatePartySheet | ListenTogetherSheets.swift:17 | sheet `.create` | TextField placeholder `createNicknamePlaceholder` with label "Nickname" (:43-45); subtitle `createSubtitle` (:60); "You will show up as <account>." (:65); Stepper-like party size with buttons "Decrease party size" / "Increase party size" (:81, :90) and count (:82, a11y "N listeners"); footer `createSizeSubtitle` (:73); button "Create party" / "Creating…" with ProgressView (:103-105); nav "Create a party" (:118); toolbar Cancel (:126), Create / "Creating…" (:129) | `Form` `.formStyle(.grouped)` (:117) |
| JoinPartySheet | ListenTogetherSheets.swift:167 | sheet `.joinCode` | Code field `PartyCodeField` (:796-858) with hint `joinCodeHint` (:197); error text red with a11y "Error:" (:203-210); Button "Find party" / "Looking up…" (:222) with ProgressView; nav "Join a party" (:235); toolbar Cancel (:239) | `Form` grouped (:234) |
| JoinConfirmSheet | ListenTogetherSheets.swift:264 | sheet `.confirm` (after lookup) | Party preview (title, listening header, member count) ; Label "This party is full" (:315, `person.2.slash`); server row truncated (:322); warning "This invite points at somebody else’s party server…" (:325); nickname TextField (:333); footer `joinPreviewFooter` (:342); error text (:348); Button "Join party" / "Joining…" (:367); Button "Not now" cancel (:378); nav "Join" (:384); toolbar Cancel (:387) | `Form` grouped (:383) |
| InviteSheet | ListenTogetherSheets.swift:423 | sheet `.invite` | QR code image accessibility "QR code for the party invite" (:442); party code text (:445); caption "Read it out, or let them scan" (:451); ShareLink Label "Share invite" (:467); Button "Copy code" (:478); footer `inviteFooter` (:490); nav "Invite" (:494); toolbar Done (:497) | `Form` grouped (:493) |
| PartyServerEditor | ListenTogetherSheets.swift:532 | iOS sheet from Party server row | TextField "https://your-server.com" (:579) with label "Party server address"; header "Party server" (:602); error red (:605); info texts (:607-609); Button "Test connection" / "Testing…" with ProgressView (:619-624); result text (:640) ; footer copy (:647); Button "Remove custom server" destructive (:657-660), subtitle "Currently using <server>" (:668); toolbar Cancel (:678), Save (:681); nav "Party server" (:675); confirmationDialog "Remove server" destructive / Cancel (:685-693) with message (:693) | `Form` grouped (:674) |
| PartyCodeField | ListenTogetherSheets.swift:796 | in join sheets | Single text field `TextField("", text: $code)` (:812) with per-character boxes (`Text` at :858) and "Party code" a11y label (:819) ; "+N" overflow text (:911) | custom boxed characters, RoundedRectangle 12 continuous (:846-850) |
| MemberAvatarStack | ListenTogetherSheets.swift:886 | in member rows | avatars, overflow "+N" (:911), a11y "N in this party" (:920) | circle avatars |
| PartyMembersSheet | PartyMembersSheet.swift:19 | sheet (members list, from Listen Together member list) | Text "Nobody else is here yet." (:42); header `listeningHeader` (:46); footer `listeningFooter` (:51); connection line (:57); Label "Manage party" (:74); nav title from `PartyMembersSheet.title(for:)` (:79); toolbar Done (:85), Leave destructive (:88) | `Form` `.formStyle(.grouped)` (:78) |

## Feed, Radio, Replay, Recap

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| HomeFeedContent | FeedViews.swift:1160 | Home tab | Composes hero shelf (:1097 HeroShelf), shelves (ShelfCarousel :344), SignInBanner (:980), skeleton states, RecapFeature | ScrollView of shelves |
| FeedSkeleton / SkeletonGrid / SkeletonShelf | FeedViews.swift:1006, :490, :532 | loading | Placeholder shapes, a11y label "Loading" (:516); no controls | redacted/skeleton rounded rects |
| Shelf header | FeedViews.swift:280-325 (`FeedSectionHeader`) | each shelf | Title + subtitle; Button "Show all" (:301-303) → `onShowAll`; PushLink "Show all" → `ShelfCollectionView` (:313-315) | header row, a11y "Show all <title>" |
| ShelfCarousel / ShelfScroller | FeedViews.swift:344, :578 | shelf body | Horizontal scroll; buttons "Scroll shelf forward/back" (a11y, :626) | horizontal scroll with `regularMaterial` circle controls (:620) |
| ShelfCardView / ShelfCardTap | FeedViews.swift:712, :636 | cards in shelf | Tap → `PushLink` `DetailView` (:653) or track play (`trackButton` :665-680 with ProgressView); "More actions for <title>" (:876) ; "Pinned" badge (:762) | card clipped `.rect(cornerRadius: 10, style: .continuous)` (:749, :785); thin material circle (:760) |
| ShelfTrackRow | FeedViews.swift:808 | track rows | Track tap plays; title/subtitle text (:842, :851) | row, `RoundedRectangle` 7 (:835) |
| ShelfVideoCard | FeedViews.swift:889 | video cards | Video card tap; title/subtitle (:920, :929) | clip radius 10 (:913, :939) |
| HeroCard / HeroShelf | FeedViews.swift:1027, :1097 | top of Home | Hero card with title/subtitle (:1053, :1062); tap to detail | clip radius 18 continuous (:1078, :1083) |
| RadioView | RadioView.swift:10 | Radio tab | Title "Radio" (:21), nav "Radio" (:30), toolbar `TopBarAccountButton` (:35); sections `RadioSectionsView` (:269): "Your Mixes" (:371) with mix tiles (`RadioStationTile` :316 → play) and feature carousel (`RadioFeatureCarousel` :366, `RadioFeatureCard` :388 with title/subtitle, tap via `RadioCardTap` :461 → `DetailView` PushLink :467); loading `RadioLoading` (:477, a11y "Loading"); message state `RadioMessageState` (:491) with `Button(actionTitle, action)` (:510) | Feature card radius 14 continuous (:423, :425); tile radius 12 continuous (:352, :354); nav default |
| ReplayView | ReplayView.swift:146 | presented by `appModel.replayPresented` (set by Settings "Replay" row, SettingsView+About.swift:15; presenter site not verified in this scope) | Nav "Replay" (:169); toolbar Button "Close" (:172 → `replayPresented = false`), Button "Share" (:176) → sheet ReplayShareSheet (:197, `shareItem`); empty state `EmptyStateView` (:159); header "Replay" / summary label (:226-229); "Your listening pattern" (:347); period picker chips (:325-330, background white .92 when selected radius 10 continuous); cards: `ReplayCreditCardView` (:506) with "Member since" and card values (:553-594); `ReplayHeroSection` (:637) ; `ReplayBanner` (:677) button "Your Replay" with `bannerDetail` (:692-695) → `onOpen` ; stories full-screen (`fullScreenCover(item: storyRoute)` :490-496) → `ReplayStoriesView` (:720) with page text (:874-948) and "Close" a11y (:783); share sheet: "Share poster" Label (:996), ProgressView (:1000), nav "Share" (:1004), Button "Done" (:1007) | dark gradient stories; white text 0.6-0.75 opacity; cards radius 12-18 continuous; `.white.opacity(0.09-0.12)` fills |
| HomeRecapFeature | RecapFeature.swift:9 | Home (recap section) | Recap card tap → PushLink `RecapDetailView` (:61); eyebrow/title/strapline/blurb (:74-91); action label (:97); a11y "<title>. <action>" (:125) | card radius 22 continuous (:113, :116), material overlay |
| RecapDetailView | RecapFeature.swift:132 | PushLink from recap card | Nav title (:184); panel cards `RecapPanelCard` (:334) with strapline/title/description (:373-386); Highlights header (:302); PushLink `DetailView` (:249, :266, :344); Button `onPlay` (:353) on panel cards | cards radius 18 continuous (:396), hero radius 24 continuous (:222) |

## Video theater and surfaces

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| VideoTheaterView | VideoTheaterView.swift:5 | `fullScreenCover` from VideoSurface (`VideoSurface.swift:690`, `theaterPresented`) | Top: title `current?.title ?? "Music Video"` (:40), artist (:43); close button a11y "Close Video Theater" (:57); back 10 s (a11y "Back 10 seconds", :70); play/pause (a11y "Pause"/"Play", :81); forward 10 s (a11y "Forward 10 seconds", :89); time labels `timeLabel` (:93, :96); seek Slider 0…duration bound to `seekPosition` (:95) | black full-screen; ultraThinMaterial circle buttons (:55, :79); white text |
| VideoSurface | VideoSurface.swift:567 | inline video in Now Playing / Video cards | Tap opens theater (fullScreenCover :690); fallback view generic (`Fallback` param) when no video; capsule ultraThinMaterial label (:612); rounded clip continuous (:632, :640) | rounded rectangle clip `cornerRadius` param |
| VideoLayerView / VideoLayerHost | VideoSurface.swift:760, :780 (iOS UIView layer host) | inside VideoSurface | No controls (AVPlayerLayer host) | UIView |
| VideoSurfaceState | VideoSurfaceState.swift | state for surface | n/a | n/a |
| CanvasPlayer | CanvasPlayer.swift:19 (struct), CanvasVideoView :255 | animated cover art in Now Playing (Settings: Animated Cover Art gate) | No controls; looping muted video artwork; cellular gate per `canvasCellular` | full-bleed / cover-size video |
| RemoteArtwork | RemoteArtwork.swift | artwork loader (AsyncImage-like) | n/a | n/a |
| AvatarHost | AvatarHost.swift | toolbar avatar host | n/a (hosts account avatar in toolbar; comment notes no extra glass effect) | toolbar avatar |

## Empty, loading and error states (summary index)

| Item | file:line | Reached via | Controls / actions | Visual style |
|---|---|---|---|---|
| Settings search: no results | Settings/SettingsView.swift:596 | search with no matches | `ContentUnavailableView.search(text:)` (system) | system |
| Settings search: count | :581-585 | search active | Text "N results" (a11y "settings-search-result-count") | caption secondary |
| Sources: error | SourcesView.swift:50-55 | `sourceState.loadError` | Label(error) + Button "Try again" | section |
| Sources: loading | :56-59 | loading and no configs | ProgressView("Loading sources…") | section |
| Source health / probing | SourcesView.swift:198-219 (`SourceRow` 569-599) | per source | health text; "Try again" (probe failed, :577); probing disables "Check again" (:599) | secondary text |
| WebDAV: not configured / loading / empty / failed | WebDavLibraryView.swift:46-69 | WebDAV library | EmptyStateView x3 + ProgressView | system centered |
| SMB: no shares / scanning / no audio / error | SMBLibraryView.swift:75, :170-187 | SMB library | EmptyStateView with "Add Share"; ProgressView "Scanning <name>…"; "No audio files…" text; Button "Rescan" | centered |
| Downloads: empty / no matches | DownloadManagerView.swift:61-66 | Downloads | texts | secondary |
| Listen Together: signed out / no server | ListenTogetherView.swift:189-209, ListenTogetherSheets.swift:607-609 | Listen Together | Sign in section; no-server text in landing (:735) | section footer |
| Listen Together: busy | ListenTogetherLanding (:714-715) and sheets | creating/joining | Button text "Working…", "Creating…", "Joining…", "Looking up…" with ProgressView | disabled button |
| Login: loading / verifying / error | YtMusicLoginView.swift:166-190 | login flow | ProgressView + text; Label error | centered |
| Radio: loading / message | RadioView.swift:477-510 | Radio | RadioLoading; RadioMessageState with Button | centered |
| Feed: skeleton / sign-in banner | FeedViews.swift:1006, :980 | Home | skeleton shapes; SignInBanner with Button "Sign In" | rounded card |
| Replay: empty | ReplayView.swift:159 | no replay data | EmptyStateView | centered |
| Party: failure line | ListenTogetherView.swift:87-96 | error and no sheet | Text in red callout | Section |
| Party: queue empty | ListenTogetherView.swift:382 | no queue | Text `PartyCopy.queueEmpty` | secondary |

## Count
Items inventoried across this fragment: 208 table rows (grouped by area). Presenters not verified in scope are marked as such in the rows.


