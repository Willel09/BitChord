# BitChord – förbättringsförslag efter Spotify-omdesignen

*Granskning: produktdesign + teknik. Skrivskyddad analys av koden på grenen `spotify-style-ui` (1.2.4). Gäller arbete **efter** att omdesignen (`AppleApp/UI_RESTYLE_BRIEF.md`) är klar; inget här kräver att omdesignen ändrar beteende.*

## Läget idag (det som redan finns och inte ska byggas om)

| Område | Finns | Var |
|---|---|---|
| App Intents / Siri / Shortcuts | Play/Pause, Spela låt, Sök, Gilla aktuell, Lägg i kö, Hoppa till bästa del + `AppShortcutsProvider` | `AppleApp/Sources/App/AppIntents.swift` |
| Widget | En `StaticConfiguration`, `.systemSmall` + `.systemMedium`, knappar via `WidgetTransportIntent` | `AppleApp/Sources/Widget/BitChordWidget.swift` |
| Live Activity | **Medvetet avvecklad** – koden avslutar bara gamla aktiviteter | `PlaybackSession/NowPlayingActivityController.swift` |
| Now Playing / fjärrkommandon | `MPRemoteCommandCenter`, `MPNowPlayingInfoCenter` (syns därför redan i CarPlays "Spelas nu", Lock Screen, Watch Now Playing-appen) | `PlaybackSession/NowPlayingController.swift` |
| Handoff | `app.bitchord.playback` + Bonjour-baserad BitChord Connect | `App/HandoffActivity.swift`, `App/PlaybackHandoff.swift`, `PlaybackSession/Connect/` |
| Mac | Huvudfönster, bläddringsfönster, Mini Player, `MenuBarExtra`, 34 `keyboardShortcut` | `App/BitChordApp.swift:312–356`, `UI/MacMiniPlayer.swift` |
| Sovtimer | Tid + "efter denna låt" | `PlaybackController.swift:415–489` |
| AirPlay-väljare | `AVRoutePickerView` | `UI/NowPlaying/PlayerControls.swift` |
| Övrigt | Automix, ordsynkade texter + textkort/video-export, Replay/Recap, Spotify-import, Listen Together, Discord, Last.fm/ListenBrainz, EQ, hastighet/tonhöjd, Canvas, nedladdningar (Wi‑Fi-only), normalisering, backup | se respektive fil |

**Bekräftat frånvarande** (grep över `AppleApp/Sources` + `shared/src/commonMain`): `CoreSpotlight`, `ControlWidget`, `GroupActivities`/SharePlay, `SetFocusFilterIntent`, `UNUserNotificationCenter`, `BGTaskScheduler`, `WatchConnectivity`/watchOS-target, `NSTouchBar`, CarPlay-mallar (`CPTemplate`), `accessoryCircular/Rectangular`/`systemLarge`-widgets, privat session/paus av historik, smarta spellistor, automatisk nedladdning ("smart downloads"), `accessibilityRotor`, Home Screen Quick Actions (`UIApplicationShortcutItem`).

---

## Rangordning (effekt ÷ insats)

Effekt 1–5, insats S (≤2 dagar) / M (≤1–2 veckor) / L (>2 veckor). Poäng = effekt / (S=1, M=2, L=4).

| # | Förslag | Effekt | Insats | Poäng |
|---|---|---|---|---|
| 1 | Widgetknappar som faktiskt fungerar när appen är suspenderad (`AudioPlaybackIntent`) | 5 | S | 5,0 |
| 2 | Control Center-/Lock Screen-kontroller (`ControlWidget`, iOS 18) | 4 | S | 4,0 |
| 3 | Privat session (pausa historik, scrobbling, Discord, Replay) + Focus-filter | 4 | S | 4,0 |
| 4 | Lock Screen-/StandBy-widgets + `systemLarge` med kö | 4 | S–M | 3,0 |
| 5 | Fler App Intents/entiteter (spellista, album, artist, radio, Automix, sovtimer, nedladdning) + `IndexedEntity` → Spotlight | 5 | M | 2,5 |
| 6 | Smarta nedladdningar: "Gillade låtar"/valda spellistor synkas automatiskt + tydligt offlineläge | 5 | M | 2,5 |
| 7 | Uppdelning av jättevyer (`SearchView`, `DetailView`, `Common`, `RootView`, `ActionMenus`) | 4 (möjliggör allt annat) | M | 2,0 |
| 8 | Spellisteredigering i UI: ordna om, ta bort, byt namn/omslag, mappar + fästa | 4 | M | 2,0 |
| 9 | Sökförbättringar: filterchips, senaste sökningar som rutnät, "sök i spellista", sök-som-du-skriver i kö | 4 | M | 2,0 |
| 10 | Tillgänglighet: Dynamic Type i nya DS-typsnitt, VoiceOver-rotorer, anpassade åtgärder på rader | 4 | M | 2,0 |
| 11 | Onboarding 2.0: smakval (artister/genrer) + importvägar (Spotify, lokalt, WebDAV) i ett flöde | 3 | S–M | 2,0 |
| 12 | "Smart shuffle"/rekommenderade tillägg i spellistor och "Utöka spellista" | 3 | M | 1,5 |
| 13 | Notiser för nya släpp från följda artister (lokala, bakgrundshämtade) | 3 | M | 1,5 |
| 14 | Smarta spellistor för lokalt/WebDAV-bibliotek (regelbaserade) | 3 | M | 1,5 |
| 15 | SharePlay som alternativ transport för Listen Together | 4 | L | 1,0 |
| 16 | Prestanda/batteri: tickloop, Canvas/MeshBackdrop, bakgrundsanalys | 3 | M | 1,5 |
| 17 | Apple Watch-app | 3 | L | 0,75 |
| 18 | CarPlay-app | 4 | L + blockerad | <0,5 |
| 19 | Touch Bar | 1 | S | 1,0 (men ignorera) |

Detaljer nedan i samma ordning.

---

### 1. Widgetknappar som fungerar när appen är suspenderad — S

**Vad:** I dag skriver `WidgetTransportIntent.perform()` en sträng till App Group-`UserDefaults` (`BitChordWidget.swift:180–193`) och appen läser den i `pollWidgetCommands()` (`PlaybackController+Ticks.swift:80–91`), alltså bara när tickloopen kör. När musiken är pausad och iOS har suspenderat processen gör play-knappen i widgeten ingenting – den vanligaste användningen ("fortsätt spela från hemskärmen") går sönder.

**Hur:** Låt intenten konformera till `AudioPlaybackIntent` (iOS 17+/macOS 14+) och flytta den till ett fil som kompileras i **båda** targets (t.ex. `Sources/Shared/TransportIntents.swift`; i dag exkluderas `Widget/**` från appen och tvärtom). Systemet kör då `perform()` i appens process och kan starta ljud. I appdelen anropar `perform()` `AppServices.shared.controller.togglePlayPause()` direkt. Behåll polling som fallback för macOS-widgets en release.

**Varför:** Direkt pålitlighetsvinst, förutsättning för #2 och #4. **Beroenden:** inga entitlements; fungerar i osignerade/sideloadade byggen så länge App Group-identiteten är densamma.

### 2. Control Center- och Lock Screen-kontroller — S

**Vad:** iOS 18 `ControlWidget`: "Play/Pause BitChord", "Nästa", "Starta Automix-radio", "Gilla låten". Kan placeras i Kontrollcenter, på låsskärmen (ersätter ficklampa/kamera) och på Action-knappen.

**Var:** Ny `ControlWidget` i `Sources/Widget/` registrerad i `BitChordWidgetBundle` (`BitChordWidget.swift:173`). Återanvänd intents från #1 och `LikeCurrentSongIntent` (`AppIntents.swift:380`).

**Beroenden:** #1. Endast iOS (macOS 26 har kontroller i menyraden – gate:a med `#available`).

### 3. Privat session + Focus-filter — S

**Vad:** En växel "Privat session" (tidsbegränsad, t.ex. 6 h, som streamingtjänster) som pausar: YouTube-historikrapportering (`shared/.../innertube/PlaybackHistoryReporter.kt`, `PlaybackTracker.kt`), Last.fm/ListenBrainz (`shared/.../scrobbling/`), Discord Rich Presence (`PlaybackSession/DiscordGateway.swift`) och Replay-insamling (`ListeningStore.shared.onSample` i `PlaybackController+Ticks.swift:72`). Lägg till `SetFocusFilterIntent` så att t.ex. Arbete-fokus automatiskt slår av Discord-presence eller aktiverar privat session.

**Var:** Växel i kontomenyn (`UI/AccountProfileSheet.swift`) och i Mac-menyraden; status som chip i nu-spelas-baren. Ingen sådan flagga finns idag (grep `privateSession|incognito|pauseHistory` = 0 träffar).

**Varför:** Förväntad funktion, hög integritetsvärde, liten kod – alla fyra rapporteringsvägar har redan tydliga ingångspunkter. **Risk:** Säkerställ att Listen Together inte läcker spår i privat läge (eller visa varning).

### 4. Lock Screen-/StandBy-widgets och stor widget — S–M

**Vad:** `.accessoryRectangular` (titel/artist + play), `.accessoryCircular` (play/paus med artwork-ring), `.accessoryInline`; `.systemLarge` med "Nästa i kö" (3–4 rader, tryck = hoppa dit via intent). StandBy använder `systemSmall` i helskärm – lägg till `containerBackground` + `widgetRenderingMode`-anpassning (tinted/accented på iOS 18/26) så att artwork inte blir grå platta.

**Var:** `BitChordWidget.swift:169` (`supportedFamilies`). Kö-data måste publiceras av samma `WidgetStatePublisher` som idag skriver `widget.*`-nycklar – lägg till en kompakt JSON (`widget.upNext`) med max 4 poster och tumnaglar i App Group-containern.

**Bonus:** En konfigurerbar `AppIntentConfiguration`-widget "Snabbval" som visar en vald spellista/mix (Speed Dial finns redan i appen: `UI/Library/SpeedDialShelf.swift`) – tryck startar den via deep link `bitchord://`.

**Beroenden:** #1.

### 5. Bredare App Intents, entiteter och Spotlight — M

**Vad:** I dag finns bara `SongEntity` och sex intents (`AppIntents.swift:103–430`). Lägg till:
- `PlaylistEntity`, `AlbumEntity`, `ArtistEntity`, `MoodEntity` (moods finns: `UI/Library/MoodStation.swift`).
- Intents: Spela spellista/album/artist, Starta radio från aktuell låt, Shuffle på/av, Repeat, Slå på/av Automix, Sätt sovtimer (minuter / efter låten – logiken finns i `PlaybackController.swift:415–489`), Ladda ned aktuell spellista, Öppna texter, Starta Listen Together-rum.
- `IndexedEntity` (iOS 18) + `CSSearchableIndex` för Gillade låtar, sparade spellistor och **nedladdningar**, så att Spotlight hittar dem offline. `CoreSpotlight` används inte alls i dag.
- `NSUserActivity` med `isEligibleForSearch`/`isEligibleForPrediction` på album-/spellistsidor (`UI/DetailView.swift`) → Siri-förslag och "Fortsätt lyssna".
- Home Screen Quick Actions (långtryck på ikonen): "Fortsätt", "Sök", "Nedladdat", "Shuffle gillade".

**Var:** Dela `AppIntents.swift` i `App/Intents/{Entities,PlaybackIntents,LibraryIntents,Shortcuts}.swift`. Indexering triggas från `ImportedPlaylistStore`, `DownloadStore.swift` och biblioteksladdningen (`PlaybackController+Library.swift`).

**Varför:** Ger röst, Shortcuts-automationer ("när jag kopplar AirPods – spela Morgonmix"), Spotlight och Apple Intelligence-åtkomst i ett slag. **Beroenden:** Siri-röst kräver ibland Siri-entitlement i signerade byggen; Shortcuts/Spotlight fungerar även sideloadat.

### 6. Smarta nedladdningar och tydligt offlineläge — M

**Vad:**
- "Ladda ned automatiskt" per spellista/album + en global "Gillade låtar offline" som håller sig synkad (nya gillade laddas ned, avgillade tas bort efter grace-period). Ingen `autoDownload/smartDownload` finns idag.
- Lagringsbudget (t.ex. 10 GB) med LRU-rensning av auto-innehåll (manuella nedladdningar skyddas).
- En global **Offline-växel** och automatisk "Du är offline"-banner som filtrerar Hem/Bibliotek till spelbart innehåll; gråa ut ej spelbara rader i stället för att låta uppspelning misslyckas. Policyn finns redan (`PlaybackSession/OfflinePlaybackPolicy.swift`, `OfflinePlaybackSourcePolicy.swift`, `NetworkQuality.swift`) – det saknas en UI-yta.
- Ladda ned-knapp i sidhuvudet (briefen har den redan i action-raden) visar ring-progress för hela samlingen.

**Var:** `PlaybackSession/DownloadStore.swift` (911 rader – lägg synk i en ny `DownloadSyncPolicy.swift`), UI i `UI/Library/DownloadsView.swift` och `UI/DownloadManagerView.swift`. Synk körs vid appstart/förgrund; på iOS valfritt via `BGProcessingTask` (kräver `BGTaskSchedulerPermittedIdentifiers` i `project.yml`, fungerar sideloadat men iOS schemalägger sällan).

**Risker:** YouTube-ToS – nedladdning av YouTube-strömmar strider mot villkoren; tydliggör i UI att funktionen är "på egen risk" (som README:s disclaimer) och prioritera att smarta nedladdningar fungerar lika bra för WebDAV/SMB-källor.

### 7. Bryt upp jättevyerna — M (teknisk skuld som blockerar UX)

**Vad:** Största UI-filerna: `UI/SearchView.swift` 2217 rader, `UI/DetailView.swift` 1960, `UI/Common.swift` 1673, `UI/RootView.swift` 1545, `UI/ActionMenus.swift` 1524, `UI/TopPicksShelf.swift` 1327, `UI/FeedViews.swift` 1275, `UI/ListenTogetherView.swift` 1252, `UI/NowPlaying/UpNextPane.swift` 1216. Följder: långsam inkrementell kompilering/SwiftUI-type-checking, onödiga omritningar (stora `body` som läser många `@Observable`-egenskaper), och att varje funktion ovan kräver att flera agenter/personer rör samma fil.

**Förslag:**
- `SearchView` → `Search/{SearchRoot, SearchSuggestions, SearchResults, SearchFilters, BrowseCategories}.swift`.
- `DetailView` → en `CollectionHeader` (gemensam för album/spellista/artist enligt briefens sidhuvud), `TrackList`, `ArtistPage`.
- `Common.swift` → `Rows/`, `Artwork/`, `Formatting/`; sovtimer-UI (`Common.swift:1452`) till egen fil.
- `ActionMenus.swift` → en datadriven `TrackAction`-modell (enum med titel/ikon/handler) som både kontextmenyer, svepåtgärder, VoiceOver-actions (#10) och App Intents (#5) kan läsa.
- `PlaybackController` är redan uppdelad i extensions – gör likadant för vyerna.

**Var/regel:** Ren flytt utan beteendeändring, direkt efter att omdesign-grenen mergats (annars konflikter). Lägg till en enkel CI-varning i `scripts/ui-check.sh` för filer > 800 rader.

### 8. Spellisteredigering, mappar och fästa — M

**Vad:** API:t finns i delad kod (`shared/.../innertube/Innertube.kt` har `edit_playlist`/`ACTION_ADD_VIDEO`/`ACTION_MOVE_VIDEO`; `createPlaylist` används i `App/LibraryActions.swift`, `UI/SpotifyImportSheet.swift`), men användaren behöver i UI:
- Dra-för-att-ordna och svep-ta-bort i egna spellistor (`DetailView` → `TrackList` efter #7), "Redigera detaljer" (namn, beskrivning, sekretess).
- Lokala **mappar** för spellistor i "Ditt bibliotek" (ren klientdata, synkas via befintlig backup `Sources/Backup/`), samt **fästa** upp till 4 objekt överst – standard i Spotify-layouten som omdesignen skapar.
- Sortering/filter-chips i biblioteket (Spellistor / Album / Artister / Nedladdat / Lokalt) + "Senast spelade/Alfabetiskt/Skapare"; kompakt lista vs rutnät.

**Var:** `UI/Library/LibraryLandingView.swift`, `SavedPlaylistsView.swift`, `LibraryGridView.swift`; ny `LibraryFolderStore.swift` i `PlaybackSession/`.

### 9. Sök — M

**Vad:** Filterchips (Låtar, Album, Artister, Spellistor, Videor, Lokalt, Nedladdat), senaste sökningar som tappbara kort med artwork (historik finns: `shared/.../settings/SearchHistory.kt`), "Sök i den här spellistan/albumet" (filterfält i sidhuvudet), och "Lägg till låtar"-sök direkt i spellistan. Mac: `⌘F` i spellista, `⌘L` för globalt sökfält i toppen (Spotify-desktopmönstret).

**Var:** `UI/SearchView.swift` (efter uppdelning), `UI/TopResultSection.swift`, `UI/DetailView.swift`.

### 10. Tillgänglighet — M

**Fynd:** `accessibilityLabel` används i 72 filer (bra), men `@ScaledMetric`/`dynamicTypeSize` bara i 4 filer, `accessibilityRotor` i 0, `accessibilityAction` i 4. Briefens fasta punktstorlekar (32/22/15/13) riskerar att bryta Dynamic Type.

**Vad:**
- DS-typsnitt ska bygga på `Font.TextStyle` med `relativeTo:` (t.ex. `.system(size: 32, weight: .heavy, design: .default)` → `Font.custom`-fri variant `.largeTitle.weight(.heavy)` + `@ScaledMetric` för radhöjd 56 och artwork 48). Görs som uppföljning till `UI/DesignSystem.swift`.
- `accessibilityRotor` för låtlistor ("Låtar", "Nedladdade", "Spelas nu") och för texter (rader).
- Anpassade åtgärder på varje låtrad (Spela nästa, Lägg i kö, Gilla, Gå till artist) – generera från `TrackAction` (#7).
- Kontrast: subdued `#B3B3B3` på `#2A2A2A` (hover/vald) ≈ 4,6:1 – godkänt, men grön `#1ED760`-text på `#181818` för spelande låt bör kompletteras med ikon (equalizer-glyf) för färgblinda.
- Respektera "Bold Text", "Increase Contrast" (ljusare subdued), "Differentiate Without Color".

### 11. Onboarding 2.0 — S–M

**Vad:** `UI/OnboardingView.swift` (374 r) + `WelcomeArtworkWall.swift` finns. Lägg till ett steg "Varifrån kommer din musik?" (YouTube Music-inloggning / Importera från Spotify (`SpotifyImportSheet.swift`) / Lokal mapp / WebDAV/SMB) och ett valfritt smakval (5 artister) som fröar Hem via radio/autoplay (`shared/.../innertube/AutoPlayBridge.kt`). Avsluta med en "så här fungerar Automix"-demo och erbjudande att ladda ned Core ML-modellerna (`UI/AutomixModelsSheet.swift`) på Wi‑Fi. Sista steget: "Lägg till widget/Kontrollcenter-knapp" (länk till #2/#4).

### 12. Smart shuffle / Utöka spellista — M

**Vad:** Vid shuffle i egen spellista, blanda in rekommenderade låtar (markerade med ett glitter-märke, med ＋ för att spara) och en "Föreslagna låtar"-sektion längst ned i spellistan. Infrastruktur finns: `UI/PlaylistSuggestions.swift`, `PlaybackSession/AutomixQueueRanker.swift`, `shared/.../playback/QueueShuffle.kt`. Automix-rankern kan dessutom ordna dem för bästa övergångar – en unik fördel jämfört med konkurrenterna ("Smart shuffle som DJ").

### 13. Notiser om nya släpp — M

**Vad:** Lokala notiser (`UNUserNotificationCenter`, används inte idag) när följda artister släpper något, plus "Nytt"-flik/klocka i Hem. Hämtas vid förgrund + `BGAppRefreshTask`. Prenumeration finns i `Innertube.kt` (`subscribe`). **Risk:** Ingen push-server; APNs kräver signerat bygge med push-entitlement – håll det lokalt/polling-baserat.

### 14. Smarta spellistor för eget bibliotek — M

Regelbaserade spellistor (genre, år, betyg, mest spelade enligt `ListeningStore.swift`, "tillagd senaste 30 dagarna", format = lossless) för lokalt/WebDAV/SMB-innehåll (`PlaybackSession/LocalLibrary.swift`, `UI/WebDavStore.swift`, `SMBStore.swift`). Gör BitChord till ett trovärdigt alternativ för egen-samling-användare, där Spotify inte konkurrerar.

### 15. SharePlay för Listen Together — L

**Vad:** `GroupActivities` som transport bredvid egen server (`PlaybackSession/PartySocket.swift`, `PartySync.swift`). Tar bort kravet "kompatibel server som du tillhandahåller" för FaceTime/Messages-användare. Synkmodellen i `PartySync` kan återanvändas; `GroupSessionMessenger` ersätter websocket.

**Risker:** Kräver Group Activities-entitlement → endast byggen signerade med eget team; sideloadat med gratis-konto oklart. Varje deltagare streamar själv – med YouTube-källor fungerar det, men upphovsrättsligt är det samma gråzon som idag.

### 16. Prestanda och batteri — M

- **Tickloopen** gör även widget-polling och `ListeningStore`-sampling (`PlaybackController+Ticks.swift`). Efter #1 kan polling tas bort; sampla lyssning per spårhändelse i stället för per tick.
- **Animerade bakgrunder:** `UI/NowPlaying/MeshBackdrop.swift`, `CanvasPlayer.swift`, `ArtworkPalette.swift` – pausa när fönstret är ockluderat (Mac `NSWindow.occlusionState`), i Low Power Mode (`ProcessInfo.isLowPowerModeEnabled`) och när skärmen är låst. Lägg en "Batterisparläge: statisk bakgrund"-inställning.
- **Bakgrundsanalys** (beat-/vokalanalys, `MusicAnalysisQueue.swift`, `AnalysisResourceGovernor.swift`): kör bara på laddare/termiskt nominellt på iOS; visa i `AudioPipelineSheet` vad som köas.
- Mät: `PerformanceSignposts.swift` finns – lägg signposts runt Hem-första-render och spårstart och för in dem i release-checklistan (`tests/PlaybackRegressionChecklist.md`).

### 17. Apple Watch — L

Watchens inbyggda Spelas nu fungerar redan via `MPRemoteCommandCenter`. En egen watchOS-app (bibliotek, gilla, kö) kräver ny target, `WatchConnectivity`, och sideloading av watch-appar är krångligt. Lågt värde/insats nu; gör #5 först (intents syns i Watch-Shortcuts gratis).

### 18. CarPlay — L, blockerad

En CarPlay-app (`CPTemplateApplicationScene`, bläddring/sök i bilen) kräver `com.apple.developer.carplay-audio`, som Apple bara beviljar efter ansökan – **omöjligt för osignerade/sideloadade IPA:er**. Redan idag visas BitChord i CarPlays "Spelas nu" via `NowPlayingController`. Rekommendation: förbättra just den ytan (korrekt artwork, `MPNowPlayingInfoPropertyIsLiveStream=false`, gilla-kommando via `MPFeedbackCommand`, `MPRemoteCommandCenter.changeRepeatModeCommand/changeShuffleModeCommand` om de saknas) i stället.

### 19. Touch Bar — skippa

Endast 13" MacBook Pro M1/M2 har Touch Bar och appen stöder bara Apple Silicon; systemets Now Playing-kontroll i Control Strip fungerar redan via `MPNowPlayingInfoCenter`. Lägg ingen tid här.

---

## Om Live Activities / Dynamic Island

Teamet har aktivt tagit bort Live Activity för uppspelning (`NowPlayingActivityController.swift`: "Playback uses native Now Playing") – rätt beslut, systemets mediakontroll täcker Dynamic Island. Behåll `NowPlayingActivityAttributes` och återanvänd ActivityKit **endast** för icke-uppspelningsflöden: (a) stora nedladdningar/smart synk (#6) med progress, (b) Listen Together-rum ("3 lyssnar · värd: X") med lämna-knapp, (c) sovtimer-nedräkning. Insats S–M styck; kräver inga särskilda entitlements.

## Övriga mindre förslag (S)

- **Spotify-liknande "Skapa"-knapp** (＋) i biblioteket: Ny spellista / Mapp / Importera från Spotify / Blend med vän (via Listen Together-data).
- **Replay/Recap**: årsvis "Wrapped"-story med delningskort (kortgeneratorn för texter finns: `UI/NowPlaying/LyricShareCard.swift`) – återanvänd för `UI/ReplayView.swift`/`RecapFeature.swift`.
- **Kö**: "Rensa kö", "Spara kö som spellista" (finns delvis i `UpNextPane.swift` – exponera i den nya högerpanelen), ångra finns redan (`QueueUndoManager.swift`).
- **Mac**: Media-tangenter fungerar via MPRemoteCommandCenter; lägg till `⌥⌘S` "Spara till Gillade", global hotkey-inställning, och Dock-meny med transport + aktuell låt (`NSApplicationDelegate.applicationDockMenu`).
- **iPad**: Stage Manager/flera fönster för bläddring (Mac har `MacBrowseWindow` – porta till iPadOS `WindowGroup(for:)`), samt pekare-hover-effekter som Mac-korten får i omdesignen.

## Risker att ha med i planeringen

1. **YouTube ToS/Google:** nedladdning, bakgrundsuppspelning utan Premium och token-lösaren (`App/YouTubeChallengeSolver.swift`) kan brytas när som helst; investera hellre i funktioner som är källagnostiska (#3, #6 för WebDAV/SMB, #8, #14).
2. **Osignerade byggen:** iCloud KVS/Keychain (redan noterat i README), CarPlay, Group Activities (SharePlay), push och ev. Siri-entitlement fungerar inte eller bara med eget team. Widgets, Control Center, App Intents, Spotlight, lokala notiser och App Group fungerar.
3. **SideStore 7-dagarsgräns** påverkar `BGTaskScheduler`-baserad synk (appen kan sluta starta); designa så att allt synkas vid nästa förgrundsstart.
4. **Varumärke:** fortsätt undvika Spotify-namn i UI enligt briefen – även för "Smart shuffle"/"Blend"-liknande funktioner, välj egna namn.

## Föreslagen ordning

Sprint 1 (S-paket): #1 → #2 → #3 → #4. Sprint 2: #7 (direkt efter merge av omdesign) → #5. Sprint 3: #6, #8, #9. Löpande: #10, #16. Senare: #11–#15. Lägg inte tid på #17–#19 nu.
