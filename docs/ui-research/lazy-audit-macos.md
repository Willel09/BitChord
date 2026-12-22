# Lat-användar-audit: BitChord macOS (kodbaserad, inför Spotify-redesignen)

Omfattning: `AppleApp/Sources/UI/**` (Library, NowPlaying, Settings), `App/BitChordApp.swift`, `MacShell.swift`, `RootView.swift` (Mac-grenen), `Common.swift`, `PlaybackPill.swift`, `ActionMenus.swift`, `SearchView.swift`, `PlaybackCommands.swift`, `Toast.swift`.
Appen kördes inte. Allt nedan är läst i kod. **Verifierat** = sett i kod med fil:rad. **Antaget** = följer av hur SwiftUI/AppKit brukar bete sig men är inte körd. Radnummer är ungefärliga (±3) eftersom grep och läsning gjordes mot arbetskopian `spotify-style-ui` med ocommittade ändringar.

Fokus: vad redesignen **måste fixa** och vad den **inte får bryta**. Smak är inte ett fynd.

---

## 1. Topp 5 att fixa först

1. **Accentfärgen blir #1ED760, men vit text/vita glyfer på den är oläsliga (~1,6:1).** Det finns 38 `.borderedProminent` och 79 `.foregroundStyle(.white)` i UI. Systemet ritar vit etikett på prominent-knappar. Briefen säger "svarta glyfer på grönt", men det måste göras i alla 38 knappar, inte bara i DS-komponenterna. Dessutom är ljus-varianten av AccentColor #1AA34A (ca 3,3:1 mot vitt, fel för text) och används om användaren väljer ljust tema.
2. **Sidopanelens rader saknar valt-tillstånd för VoiceOver och har svag visuell markering.** `MacSidebarRow` har ingen `.isSelected`-trait. Valt visas bara med 11 % fyllning och fontvikt (`RootView.swift:~974-1010`). Spotify-panelen ska behålla tydligt aktivt läge (färg/streck, inte bara fyllning) och trait.
3. **Hover-only-kontroller (Play Next / Add to Queue på låtrader) blir ännu viktigare i den nya layouten, men nås bara med mus.** De syns bara när `hovering` är sant (`Common.swift:~1060-1080`). Raden har `.accessibilityElement(children: .ignore)`, så VoiceOver ser dem inte. Tangentbord och VO når dem bara via kontextmenyn. Redesignens "grön play-knapp som tonar in vid hover" och "…-meny vid hover" måste också vara fokus-/VO-nåbara (visa vid tangentbordsfokus, lägg till `.accessibilityAction(named:)`).
4. **Tangentbordsmodellen kolliderar med en panel-layout.** Bara-tangent Space/←/→ hanteras fönstergemensamt (`MacShell.swift:364-385`, monterad i `BitChordApp.swift:255`) och ↑/↓ går mellan låtrader (`Common.swift:~1555-1575`). Med tre paneler (bibliotek vänster, innehåll, höger) saknas ett definierat sätt att byta panel med tangentbordet (ingen F6/⌃F7-hantering, inga fokusgrupper). ←/→ som "föregående/nästa låt" stjäl dessutom pilarna från horisontella kortlistor och panellistor (Antaget). Se fynd 2 och 3.
5. **Statusmeddelanden (toasts) annonseras aldrig för VoiceOver.** Ingen `AccessibilityNotification` finns i hela UI-trädet (grep, 0 träffar). `Toast.swift:~160` säger uttryckligen att toasten är "decorative". Men felmeddelanden som "Downloads are limited to Wi-Fi…" och "Couldn't add to…" är den enda återkopplingen på en åtgärd. Redesignen flyttar toasten, så lägg in annonsering samtidigt.

---

## 2. Fullständig tabell (prioriterad)

Effekt/Insats: H/M/L. Status: V = Verifierat, A = Antaget.

| # | Skärm/flöde | Vad den lata fastnar på | Varför det spelar roll | Konkret fix | Eff/Ins | WCAG | V/A |
|---|---|---|---|---|---|---|---|
| 1 | Alla primärknappar | Vit etikett på `.borderedProminent` med accent #1ED760 (38 st, bl.a. `ConnectDevicesSheet.swift:82,132,137`, `LyricShareVideoExportView.swift:183,269,329`, `NowPlayingView+Pills.swift:148`, `UpdateChecker.swift:233`). | Texten går inte att läsa. Gäller i varje sheet och dialog. | Skapa en `DSPrimaryButtonStyle` med svart etikett och byt alla `.borderedProminent`. Alternativt `.tint(DS.green)` plus `.foregroundStyle(.black)` per knapp. Kolla att `Color.accentColor` som textfärg (aktiv rad `Common.swift:~930`, aktiva pill-ikoner) bara används på mörk yta. | H/M | 1.4.3, 1.4.11 | V (kod) / A (färgvärden) |
| 2 | Ljust tema | AccentColor ljus = #1AA34A. Som textfärg på vitt blir det ~3,3:1. Appen har `themeMode` (default "dark") och `preferredScheme`, alltså finns ljust läge (`BitChordApp.swift`, `AppModel.themeMode`). | Redesignen är mörk-först. Ljust läge får inte bli en halvfärdig variant. | Besluta: tvinga mörkt (ta bort ljust val) eller ge DS en ljus palett. Texten i grönt ska använda mörkare ton (~#0E7A33) på ljust. | M/M | 1.4.3 | V (xcassets) / A (konsekvens) |
| 3 | Sidopanel (bibliotek) | Rader är `Button`+`.plain`, men valt läge bara via fyllning 0,11 och vikt (`RootView.swift:~974-1010`). Ingen `.isSelected`. Panelen är `ScrollView`+`LazyVStack`, inte `List`, så ingen inbyggd pil/typeahead-navigering. Sektionsrubriker (`macSectionHeader`) är ingen heading-trait (A). | VO säger inte vilken sida man är på. Tangentbordsanvändare tabbar genom 14+ rader för att nå innehållet. | Lägg `.accessibilityAddTraits(.isSelected)` och `.accessibilityAddTraits(.isHeader)` på rubriker. Gör panelen till `List`/fokusgrupp, eller lägg pilnavigering. Behåll alla rader och ⌘1–5. | H/L | 1.3.1, 4.1.2, 2.4.7 | V |
| 4 | Låtrad, hover-knappar | Play Next/Add to Queue syns bara på hover (`Common.swift:~1060-1080`), 24×26 pt, ikon utan text. Chevron (`Common.swift:~1087`) är dekorativ och hover-only. | Mus-only upptäckbarhet. 24×26 är under 44 men över WCAG 2.2:s 24 px-krav på bredd, höjden 26 klarar det. Små och tätt placerade (4 pt mellan). | Behåll, men visa även när raden har tangentbordsfokus (`@FocusState`/`rowFocus`). Lägg `.accessibilityAction(named: "Play Next")`/`"Add to Queue"`/`"Add to Playlist"` på raden (idag finns bara "Play", `Common.swift:949-950`). I Spotify-raden ska "…" vara synlig vid fokus, inte bara hover. | H/L | 2.1.1, 2.5.8, 1.4.13 | V |
| 5 | Låtrad, klick | Ett klick spelar direkt (`mac_single_click_play` default sant, `Common.swift:~1578-1583`). Klick på rad = start, så en felklick byter låt. | Spotify gör dubbelklick. Ändringen gäller inställningen, inte rad-API:t. | Behåll inställningen och dess default. Se till att nya rader använder samma `MacRowInteraction` (en `Button` utan den tappar tangentbordsfokus, Return/Space och ↑/↓). **Får inte brytas.** | M/L | – | V |
| 6 | Tangentbord, Space | Radens `.onKeyPress(.space)` spelar raden (`Common.swift:~1561`), fönstrets `MacTransportKeys` växlar play/paus (`MacShell.swift:369`). Inre handler körs först, så Space på fokuserad rad startar om raden i stället för att pausa (A). Kommentaren i koden säger motsatsen ("fallback"). | Space är den vanligaste musikappstangenten. Nu varierar den med fokus. | Testa i riktig körning. Om det stämmer: låt rad-Space vara `.ignored` när raden redan spelas (`active`), eller ta bort rad-Space och låt fönstret ta den. | M/L | 2.1.4 | A |
| 7 | Tangentbord, pilar | Bara ←/→ = föregående/nästa spår för hela fönstret (`MacShell.swift:374-383`). Skyddet är `isEditingText`. Fokus på reglage, segment-väljare, horisontella kortlistor eller panelrad ger ändå spårbyte (A). | I ny layout med kort-rader och högerpanel blir pilarna ännu mer överlastade. En slider som man vill justera med ← byter låt. | Begränsa hanteraren till när fokus inte ligger i ett reglage/`List`/`Picker` (kolla `NSApp.keyWindow?.firstResponder` mot `NSSlider`/`NSTableView`), eller flytta till ⌘/⌥-kombinationer (finns redan som menyval). | M/M | 2.1.4 | A |
| 8 | Tangentbord, panelbyte | Inget sätt att hoppa mellan sidopanel, innehåll, höger panel och spelarfält (ingen `focusSection`, F6, `defaultFocus`). `@FocusState` finns bara i Search, UpNext, Onboarding, ListenTogether (grep). | Tre paneler plus bottenfält utan hopp = många Tab-tryck. | Lägg `.focusSection()` på varje panel och en View-menyknapp "Focus Library/Content/Now Playing" med ⌥⌘1–3 (lediga? ⌘1–5 är upptagna, så välj ⌥⌘-serien). Se till att tabbordning är vänster→mitten→höger→spelare. | H/M | 2.4.3, 2.4.1 | V (frånvaro) |
| 9 | Spelarfält (pill) | Repeat-knappen på Mac saknar `accessibilityLabel` och `.isSelected`-läge, bara `.help` (`PlaybackPill.swift:231-239`). Shuffle har label men inget valt-tillstånd (färg bara). | VO läser symbolnamn, och läget (av/alla/en) syns bara som färg. | Label "Repeat" + `accessibilityValue("Off/All/One")`. Shuffle: `.accessibilityAddTraits(isSelected)` när på. Behåll `.help`. | M/L | 1.4.1, 4.1.2 | V |
| 10 | Spelarfält, sökreglage | `SlotSeekLine` är 2 pt hög tills pekaren hovrar (8 pt träffyta), har ingen label, inget `accessibilityAdjustableAction`, ingen tangentbordsstyrning (`PlaybackPill.swift:~1012-1042`). Tid visas bara vid hover (`scrubbing`). Det finns en annan seek-komponent med label/value (`Common.swift:1291-1297`) som spelaren i helskärm använder. | Mac-pillens huvudreglage går bara att nå med mus. Spotify-fältet ska visa tid alltid och ha större träffyta. | Använd samma komponent som `Common.swift:1291` i nya bottenfältet, visa `0:00 / 3:45` alltid, träffyta ≥ 16 pt hög. Behåll ⌥⌘←/→. | H/M | 1.3.1, 2.1.1, 2.5.8 | V |
| 11 | Spelarfält, volym | Volympopover öppnas på hover med fördröjd stängning (`PlaybackPill.swift:~378-430`). Klick "pinnar". Fungerar, men volymreglaget i popovern (`PillSlider`) har label/value (`:1088-1091`). | I Spotify sitter volymen alltid synlig i fältet. Behåll `adjustable`, mute-knappen med Mute/Unmute-label, ⌘↑/⌘↓. | Ta inte bort adjustable-action och labels när reglaget flyttas ut ur popover. | M/L | 4.1.2 | V |
| 12 | Träffytor, pill | De flesta knappar är 32×32 (`PlaybackPill.swift:204,233,311,344,370…`). Kontakt 15-pt-glyfer. Tillräckligt för 2.5.8 (24), men play är 34 och party 40. | Spotify-play är större, men övriga ikoner brukar bli 32. Bryt inte under 24 när fältet tätas. | Håll ≥ 32. Gör play ≥ 40. | L/L | 2.5.8 | V |
| 13 | Lyrics/Queue | Öppnas med ett klick på pillen (`inspectorToggle`, `PlaybackPill.swift:~295-315`, label + `.isSelected`) eller ⌘L/⌘U. Panelen är 340 pt bred, ren kolumn (`RootView.swift:~478-485`) med tvingat mörkt schema (`MacShell.swift:418`). Kommentaren varnar: systemets `.inspector` gav toolbar-loop som kraschade appen. | 1 klick, bra. Redesignens högerpanel **ska fortsätta vara vanlig kolumn**, inte `.inspector`. | Bygg högerpanelen som befintlig `HStack`-kolumn, behåll `macInspectorSelection`-miljövärdet och `.accessibilityHidden(nowPlayingPresented)`. | H/L | – | V |
| 14 | Verktygsfält | Sök, källväxlare, konto, Downloads och bakåt/framåt (⌘[ ⌘]) ligger i `NSToolbar` med omfattande AppKit-fix (`RootView.swift:~1019-1115`, `MacShell.swift:8-13`). Spotify har ingen toolbar-sökning på samma sätt. | Redesignen kan frestas ta bort toolbar. Då försvinner sök, konto, nedladdningar, historik. | Behåll alla fyra funktionerna och deras ⌘-genvägar. Flytta visuellt, men rör inte toolbar-fixarna utan körtest. | H/H | – | V |
| 15 | Konto/Logga in | Kontoknappen är en `Menu` med **ett enda** menyval "Sign In"/"Account and Profiles" (`MacShell.swift:176-207`). Det kräver två klick för vad som borde vara ett. Tomma sidor har egen direkt "Sign In"-knapp (t.ex. `Library/SavedPlaylistsView.swift:324`, `LibraryLandingView.swift:144`). | Inloggning är första uppgiften för ny användare. Onödigt extra klick. | Gör kontoknappen till `Button` som öppnar kontosheeten direkt (sätt `isPresented.wrappedValue = true`). Behåll `.help` och label. Visa "Sign in"-knapp med text i vänsterpanelen när utloggad. | H/L | 2.4.x | V |
| 16 | Lägg till i spellista | Högerklick → "Add to Playlist…" → sheet → bocka → "Add" = **4 steg**. Inga hover-genvägar. Sheeten har sök, flerval, felmeddelande, Cancel/Add (`ActionMenus.swift:~1190-1260`). Ingen "Ny spellista" i sheeten (A, ej sökt). Bara inloggad (`auth.signedIn`). | Vanlig uppgift. Spotifys rad har "+" på hover. | Lägg "+"/…-knapp på raden (hover **och** fokus) som öppnar samma sheet. Behåll flerval, felrad (färgen röd bara, men har text, OK). | H/M | 2.1.1 | V |
| 17 | Hitta och spela låt | ⌘F → skriv → Return → klicka rad = 3 åtgärder. Efter Return sätts `searchFieldFocused = false` (`SearchView.swift:~782`), så fokus hamnar ingenstans och ↓ når inte första raden förrän man klickar eller tabbar (A). Sökfältet är en egen `TextField` 240×28 (`:~160-185`) med bara placeholder "Search" som namn (A för VO). | Tangentbordsflödet är trasigt precis där det behövs mest. | Efter sökning: flytta fokus till första resultatraden (`rowSelection.select(first)`) eller låt ↓ i fältet gå dit. Lägg `.accessibilityLabel("Search")`. Fältbredd bör kunna växa i ny layout. | H/M | 2.4.3 | V (fokus) / A (följd) |
| 18 | Tomma tillstånd | Det finns 59 `EmptyStateView`/`ContentUnavailableView`-användningar, "No results" med söktermen (`SearchView.swift:881,1082,1241`) och inloggnings-CTA. Bra. | Behåll texterna och CTA-knapparna när sidor görs om. | Ta inte bort `buttonTitle: "Sign In"` i redesignen. | – | – | V |
| 19 | Ladda/vänta | `PlayingBars` och skelett respekterar Reduce Motion (`Common.swift:371-386,550-557`), "Loading"-label finns (`:431`). `Motion.once(reduceMotion…)` finns. 15 filer läser `accessibilityReduceMotion`. | Redesignens hover-animationer (play-knapp som glider in, kort som lyfter) måste gå via samma `Motion`-hjälp. | Använd `Motion.once` eller `reduceMotion ? nil : …` på alla nya övergångar. Bara `PlaybackPill`/`Theme` läser Reduce Transparency, så nya `.regularMaterial`/blur i paneler behöver samma kontroll. | M/L | 2.3.3 | V |
| 20 | Dynamic Type | 44 fasta `.font(.system(size:))`. `scaledFont` finns (`Theme.swift:263`). `SongRow` ger 2 rader vid tillgänglighetsstorlekar (`Common.swift:~890`). Mac saknar i praktiken Dynamic Type, men `@ScaledMetric` används i 4 filer. | Rader i redesignen är fasta 56 pt med 48 pt omslag. Då bryts det bra beteendet i `titleLines`. | Behåll `titleLines`-logiken. Gör radhöjd `minHeight`, inte fast. | L/M | 1.4.4 | V |
| 21 | Nedladdning | Ikon "Downloaded" har label (`Common.swift:~1042`). Start via högerklick → "Download", eller Controls-menyn (`PlaybackCommands.swift:~176`), eller popover från verktygsfält (`MacShell.swift:337-354`, 420×520). Ingen nedladdningsknapp på rad/sida i Mac-raden. | 2 klick, ok. Spotify har pil-ikon i sidhuvudets åtgärdsrad: flytta, rör inte funktionen. | Åtgärdsraden i album/spellista ska ha Download med label, status och `Show Downloads`. | M/L | – | V |
| 22 | Ljudinställningar | Nås från spelarens sheet (`NowPlayingView.swift:137`) eller Settings-fönstret ⌘, → Audio (`AudioSettingsPageView.swift:78,184`). Ingen direkt knapp i Mac-fältet (A, ej alla pill-knappar lästa). Settings har sök med nyckelord (`SettingsView.swift:~304-460`). | 3+ steg. Sökbar inställning är bra, behåll. | Om "Audio quality"-ikon finns i nya högerpanel/fältet: länka till `AudioPipelineSheet`. Ta inte bort Settings-sökningen. | M/L | – | A |
| 23 | Toasts | Auto-döljs efter `dwell` (`Toast.swift:~88`), annonseras inte, ligger över pillens 88-pt-band (`bottomClearance`). Har `.help` med hela texten. | Tidsstyrd text utan VO-annonsering. Flyttar man bottenfältet måste `bottomClearance` följa med, annars täcker toasten transporten. | `AccessibilityNotification.Announcement(message).post()` när toasten visas. Justera `bottomClearance` till nya fältets höjd. Behåll "Undo/action"-knappar. | H/L | 4.1.3 | V |
| 24 | Fokusmarkering | `.focusEffectDisabled` används inte (grep), men raderna använder egen `.focusable()` utan egen fokusring; bakgrund vid val 0,16 accent (`Common.swift:~1100`). På #121212 med grön 16 % blir markeringen svagt synlig (A). | Tangentbordsanvändare ser inte var de är. | Lägg synlig fokusring (2 pt, vit/grön) på rader, kort och panelrader. | M/L | 2.4.7, 2.4.11 | A |
| 25 | Kontrast, dämpad text | Spotify-text `#B3B3B3` på `#121212` ≈ 8:1 (OK). `#B3B3B3` på hover `#2A2A2A` ≈ 5,6:1 (OK). `.tertiary` för chevron/ikoner (`Common.swift:1089`) på mörkt blir ~2:1. Spelarens `.secondary` ikoner (`PlaybackPill.swift:~611-650`) ≈ 60 % vit. | Ikoner kräver 3:1. | Ge inaktiva ikoner minst `#B3B3B3`, aldrig `.tertiary`/`.quaternary`. | M/L | 1.4.11 | V (kod) / A (värden) |
| 26 | Mini-player/menyrad | `MiniPlayerView` (`MacMiniPlayer.swift`, ⌥⌘M) och MenuBarExtra finns som egna fönster och ligger utanför redesignens huvudfönster. | Glöms lätt: får gröna accenten automatiskt men kan få svart-på-svart. | Kontrollera båda efter accentbytet. | L/L | – | A |

---

## 3. Får inte brytas (checklista för redesignen)

Allt detta finns idag och fungerar enligt koden:

- **Radens interaktion**: `MacRowInteraction` (`Common.swift:~1545-1600`): Return, Space, ↑/↓ mellan rader, `mac_single_click_play`, `rowSelection`, `rowKeyboardNavigation(ids:)`. Rad = `accessibilityElement(children: .ignore)` med full etikett, `.isButton`, `.isSelected`, åtgärd "Play" (`Common.swift:941-950`). Etiketten läser titel, artist, tid osv. i talordning, bra.
- **Alla menyer och genvägar** i `PlaybackCommands.swift`: Space, ←/→, ⌘P, ⇧⌘P, ⌘U, ⌘L, ⌘F, ⌘1–5, ⌥⌘←/→, ⇧⌘S/R, ⌘↑/↓, ⇧⌘I, ⌃⌘F, ⌘[ ⌘], ⌥⌘M. Menystrukturen är hela tangentbordsalternativet till musen.
- **Inspektören som vanlig kolumn** (inte `.inspector`), se rad 13.
- **Etiketter på pillens knappar** (Play/Pause, Previous, Next, Lyrics, Queue, Like, Connect devices, AirPlay, Volume med value): flytta, men tappa inga. Lyrics/Queue har `.isSelected` när öppna.
- **Seek-komponenten med `accessibilityAdjustableAction`** (`Common.swift:1291-1297`) och `PillSlider` (`PlaybackPill.swift:1088-1091`).
- **Sök-fältets "Clear search"-label**, "No results"-texter, inloggnings-CTA på tomma bibliotekssidor.
- **Reduce Motion/Transparency**: `Motion.once`, `chromeFill`, `reduceTransparency || reduceBlur` (`PlaybackPill.swift:~660-680`). Ny `.ultraThinMaterial`/blur utan denna kontroll är en regression.
- **Kontextmenyn på låtar** (`songContextMenu`, `ActionMenus.swift:902`): enda vägen till "Add to Playlist", Download m.fl. för VO och tangentbord (⌃-klick/Menu-tangent). Behåll på alla nya rad-/kortvarianter, även kort i shelves (`shelfCardContextMenu`).
- **Hjälptexter** (`.help`) på ikonknappar: enda förklaringen för mus-användare.
- **Sheets/popovers**: Escape stänger (`.cancelAction` i flera sheets, `AutomixModelsSheet.swift:556`, `YtMusicLoginView.swift:68`). Nedladdningspopovern stängs med klick utanför (`MacShell.swift:334`).
- **Settings som eget fönster** (`Settings { }` i `BitChordApp.swift:373`) med unified titlebar-fix.

---

## 4. Snabba vinster (≈15 min vardera)

```swift
// A. Sidopanelsrad: valt-tillstånd + rubrik   (RootView.swift ~ MacSidebarRow, efter .onHover)
.accessibilityAddTraits(isSelected ? .isSelected : [])
// macSectionHeader(...) -> Text(...).accessibilityAddTraits(.isHeader)

// B. Repeat-knapp   (PlaybackPill.swift ~239, efter .help)
.accessibilityLabel("Repeat")
.accessibilityValue(controller.repeatMode == .one ? "One" : controller.repeatMode == .all ? "All" : "Off")

// C. Shuffle-läge    (PlaybackPill.swift ~ efter pillButton("Shuffle"…))
.accessibilityAddTraits(controller.shuffleEnabled ? .isSelected : [])

// D. Radens extra VO-åtgärder   (Common.swift ~949)
.accessibilityAction(named: "Play Next") { (playNext ?? { controller.playNext(entry) })() }
.accessibilityAction(named: "Add to Queue") { (addToQueue ?? { controller.addToQueue(entry) })() }

// E. Toast-annonsering   (Toast.swift, där current sätts)
AccessibilityNotification.Announcement(notice.message).post()

// F. Kontoknapp: direkt knapp i stället för Menu med ett val   (MacShell.swift:176)
Button { isPresented.wrappedValue = true } label: { /* samma label */ }

// G. Sökfält     (SearchView.swift ~170)
TextField("Search", text: $text).accessibilityLabel("Search")

// H. Primärknapp med svart text på grönt (DS)
struct DSPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.black).padding(.horizontal, 16).padding(.vertical, 8)
            .background(Capsule().fill(Color.accentColor.opacity(configuration.isPressed ? 0.8 : 1)))
    }
}
```

Dessa är förslag, inga ändringar gjorda (uppdraget var skrivskyddat).

---

## 5. Verifierat vs. antaget, och vad som inte granskades

**Verifierat (läst i kod):** sidopanelens radstruktur, valt-tillstånd, rad-interaktion och tangentbordsmodell, hover-knappar, VO-etiketter på pill, repeat-etikettens frånvaro, seek-linjens frånvaro av tillgänglighet, toast utan annonsering, kontoknappens enda-val-meny, add-to-playlist-flödet, menykommandon, Reduce Motion/Transparency-användning, antal `.borderedProminent`/`.white`/fasta fonter, AccentColor-värden i xcassets, inspektörsstrukturen och varningskommentaren om `.inspector`.

**Antaget (inte körd):** exakta kontrastvärden (räknade från hex, inte uppmätta), Space/pil-prioritet mellan rad- och fönsterhanterare, fokus efter sökning, hur VO läser panelerna, fokusringens synlighet, vad `Menu` med ett val renderar som, mini-player/menyrad efter accentbytet, om "Ny spellista" saknas i add-to-playlist-sheeten, om ljudinställningar har direktväg i Mac-fältet.

**Inte granskat:** ListenTogether, Replay, Radio, Spotify-import, SMB/WebDAV-vyer, onboarding i detalj, helskärmsspelaren (`NowPlayingView*`) utöver spot-checkar, iOS/iPad-grenarna, lokalisering (språk), tangentbordsnavigering i alla Settings-sidor, faktiska radnummer efter redesignens ändringar.

**Bra, rör inte:** rad-VO-etiketten är komplett och i talordning. Tomma tillstånd har text + CTA. Reduce Motion respekteras konsekvent. Menystrukturen ger full tangentbordsstyrning. Dynamic Type ger tvårads titlar. Add-to-playlist-sheeten visar partiella fel i text.
