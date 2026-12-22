# Lazy-user-audit: BitChord iPhone/iPad (kodbaserad)

Metod: kodgenomgång av SwiftUI-källan, ingen körning. Appen kunde inte startas, så ingenting är visuellt eller med VoiceOver verifierat.

- **Verifierat** = jag har läst raden och beteendet följer direkt av koden (fil:rad anges).
- **Antaget** = beror på körtidsbeteende hos SwiftUI/iOS eller på något jag inte läst.

Fokus: vad Spotify-liknande redesignen (mörk tab bar Home/Search/Library, flytande artwork-tintad mini-player, gradient-Now Playing, #121212, grön #1ED760) måste **fixa** eller **inte förstöra**. Smak är inte ett fynd.

Granskat: `RootView.swift` (iOS-delar), `PlaybackPill.swift`, `NowPlaying/*` (Transport, Pills, Stage, Layouts, PlayerControls), `OnboardingView.swift`, `Library/LibraryView.swift`, `Library/HomeView.swift`, `SearchView.swift` (delar), `Common.swift` (SongRow, ThinSlider, EmptyStateView), `AccountProfileSheet.swift` (TopBarAccountButton), `Toast.swift`, `Theme.swift`, `Widget/BitChordWidget.swift`.

Inte granskat: Settings-sidorna, Explore/Radio-innehåll, DetailView, UpNextPane-detaljer, LyricsPane-detaljer, IPadSidebar (bara via RootView), Live Activity, share-korten.

---

## 1. Topp 5 att fixa först

1. **Mini-playerns kontroller är för små och Previous saknas.** Play/Next har bara glyphen som träffyta (`PlaybackPill.swift:809-838`, ramen sitter utanför knappen utan `contentShape`) och är 34–40 pt. Previous finns bara som 72 pt-svep (`:149-162`). Redesignen måste ge play ≥44 pt med `contentShape` och behålla svepet **plus** en knappväg (eller `accessibilityAction`).
2. **Now Playing går bara att stänga uppe i skärmens topp.** Grabbern är 80×20 pt (`NowPlayingView+Layouts.swift:107-117`). Svep-ned-gesten gäller bara om den startar inom 48 pt från toppen (`:118-127`). Appen är en `fullScreenCover` (`RootView.swift:1503`), så systemets svep-ned finns inte. En enhandsanvändare når inte detta. Redesignen behöver en chevron-ned ≥44 pt och/eller svep-ned från hela artwork-ytan.
3. **Vit text/glyph på grön accent underskrider kontrast.** AccentColor blir #1ED760. Vit på #1ED760 är ca 1,8:1. Berörda ställen: partybadge (`PlaybackPill.swift:547-552`), kö-badge (`NowPlayingView+Pills.swift:238-243`), swipe-actions med `.tint(Color.accentColor)` (`Common.swift:971`). Brief:en säger redan "svart glyf på grönt". Det måste gälla alla dessa ställen och inte bara `DSPlayButton`.
4. **Mini-playern är ett systemobjekt (`tabViewBottomAccessory`) och mycket logik hänger på det.** Det gäller tangentbords-pillen, zoom-källan för övergången, `tabBarMinimizeBehavior` och inline-läget (`RootView.swift:1171-1290`). En egen flytande pill ersätter systemets tab-bar-väg, så tangentbordsläget (search) och `matchedTransitionSource` måste porteras, annars hamnar pillen bakom tangentbordet eller försvinner.
5. **Tab-baren har 5 flikar (Home, Explore, Radio, Library, Search) (`RootView.swift:790-804`), inte 3.** Spotify-mallen har 3. Funktionen ska bevaras, så Explore och Radio måste få en väg som inte tar fler tryck. Annars blir "hitta radio" ett extra steg eller försvinner. Search-fliken har dessutom specialbeteende (omtryck fokuserar fältet, `:894-896`) som måste överleva.

---

## 2. Kärnflöden: klickräkning (som lat enhandsanvändare)

| Uppgift | Dagens steg | Kommentar |
|---|---|---|
| Hitta & spela låt | Search-flik → tryck fält → skriv → tangentbord/Retur → tryck rad = **4–5** | Verifierat: `.searchable` i navigationBarDrawer (`SearchView.swift:304`), rad är en Button (`Common.swift:931`). Fältet sitter högst upp, långt från tummen. |
| Öppna Now Playing | Tryck mini-player (1) eller dra upp ≥10 pt (1) | Bra. Båda finns (`PlaybackPill.swift:73-80`, `:140-147`). Bevara båda. |
| Köa låt | Svep rad åt vänster (1, standard "Queue" eller "Play Next" via inställning) eller långtryck → meny | Verifierat (`Common.swift:954-972`). **Gestbaserad.** Se fynd #9. |
| Lyrics | Now Playing → Lyrics-glyph (44 pt) i nedre raden = **2**. Alt. långtryck på pill → "Lyrics" = 2 | Bra (`NowPlayingView+Pills.swift:113`, `PlaybackPill.swift:793`). |
| Lägg till i spellista | Rad → långtryck → meny (2) eller Now Playing → "…" → meny (2–3) | Antaget: innehållet i `SongActionButtons`/`NowPlayingMoreMenuContent` läste jag inte. Inget synligt "+" på rad eller i player. Spotify har "+"-knapp i player. |
| Ladda ner | Svep rad (1) eller meny (2) | Verifierat (`Common.swift:984-999`). |
| Logga in | Onboarding "Sign in with Google" (2–3 steg) eller Home-banner eller konto-cirkel uppe till höger → sheet | Verifierat (`OnboardingView.swift:269`, `HomeView.swift:187`, `AccountProfileSheet.swift:380`). Se fynd #12. |
| Onboarding | Namn (valfritt) → Continue → Sign in / Guest = **2 skärmar, 2–3 tryck** | Okej. Hoppa-över finns. |
| Pausa/nästa när spelande | Mini-player: 1 tryck | Bra, men träffyta är liten (fynd #1). |
| Gilla låt | Endast i Now Playing (stjärna), och bara om inloggad + har `videoId` (`NowPlayingView+Pills.swift:65`) | Ingen hjärta på iPhone-pillen (`PlaybackPill.swift:807-845`). Spotify-mallen har hjärta i mini-playern. |

---

## 3. Fullständig tabell

Effekt/Insats: H/M/L. Konventionen är Effekt ÷ Insats. "WCAG" är närmaste kriterium, och iOS-motsvarigheter anges i klartext.

| # | Skärm/flöde | Vad den lata fastnar på | Bevis | Varför det spelar roll | Konkret fix (redesignen) | Eff/Ins | WCAG |
|---|---|---|---|---|---|---|---|
| 1 | Mini-player | Play (34–40 pt) och Next har bara glyphens yta. Previous finns bara som svep. Iphone-pillen har ingen like och ingen kö-knapp (bara långtryck). | `PlaybackPill.swift:807-838` (Button + `.buttonStyle(.plain)` + `.frame` utanför, ingen `contentShape`); `:149-162` (prev bara svep); `:102` (kö bara contextMenu). **Verifierat** att ingen contentShape finns. Faktisk träffyta **antaget**. | Missade tryck på den mest använda kontrollen. VoiceOver-användare har ingen Previous i pillen. | Lägg `.contentShape(.rect)` inne i label och `.frame(minWidth:44,minHeight:44)`. Behåll svepet men lägg `accessibilityAction(named:"Previous"/"Next")` på pillen. Hjärta kan tillkomma (samma `toggleLike`), men ta inte bort partyknappen/kö-menyn. | H/L | 2.5.8, 2.5.1 |
| 2 | Now Playing: stäng | Grabber 80×20 pt högst upp. Svep-ned räknas bara från y<48 (iPhone). Ingen synlig Close-knapp (nav-baren är dold). | `NowPlayingView+Layouts.swift:107-127`, `:128` (`.toolbar(.hidden, for: .navigationBar)`). `RootView.swift:1503` (fullScreenCover). **Verifierat.** | Längst från tummen. Lat enhandsanvändare fastnar i spelaren. | Chevron-ned ≥44 pt uppe till vänster (som Spotify) behåller grabbern som sekundär. Utöka svep-ned till hela headerzonen/artwork (bevara att listor i Lyrics/Queue får scrolla först). Behåll `accessibilityLabel("Close")`. | H/L | 2.5.8, 2.5.1 |
| 3 | Kontrast: grön accent | Vit text/glyph på accent. #1ED760 + vit ≈ 1,8:1. Svart på grönt ≈ 11:1. | `PlaybackPill.swift:547-552`; `NowPlayingView+Pills.swift:238-243` (`.foregroundStyle(.white)` på `Theme.accent`); `Common.swift:971` `.tint(Color.accentColor)`. Siffran är min beräkning. **Verifierat** att koden är vit-på-accent. | Badgar blir oläsliga i solljus. | Alla fyllda accentytor: svart förgrund. Eller byt fyllning till `#2A2A2A` med grön glyf. | H/L | 1.4.3, 1.4.11 |
| 4 | Kontrast: grön som text i ljust läge | `preferredScheme` kan vara ljust (`BitChordApp.swift:501`). Grön `#1ED760` på vit ≈ 1,7:1. | `BitChordApp.swift:338,349,381`, `RootView.swift:282`. `Theme.accent` används som förgrundsfärg (`NowPlayingView+Pills.swift:191,300`). **Delvis verifierat** (att ljust läge finns). Att redesignen annars blir mörk-only är antaget. | Om redesignen inte tvingar mörkt läge blir all grön text i ljust läge oläslig. | Beslut: tvinga `.dark` på hela shellen (och ta bort/inaktivera utseendeväljaren) eller ge accenten ljus-variant (t.ex. `#169C46`) i Assets. Välj, men låt det inte vara odefinierat. | H/L | 1.4.3 |
| 5 | Systemtab-bar + egen pill | Egen flytande pill måste ersätta `tabViewBottomAccessory`. Tangentbords-pill, zoom-source, `tabBarMinimizeBehavior(.onScrollDown)` och inline-läge hänger på systemet. | `RootView.swift:1171-1290` (accessory, keyboardPill, probe), `PlaybackPill.swift:1103-1112` (zoom-source). **Verifierat** att logiken finns. | Regress om den droppas: pillen gömmer sig bakom tangentbordet vid sök; Now Playing-övergången tappar zoom. | Montera nya pillen med `safeAreaInset(.bottom)` ovanför tab-baren. Flytta `keyboardPill`-logiken oförändrad. Behåll `NowPlayingZoomSource`. Testa Search med tangentbord uppe. | H/M | 2.4.11 (ej skymd), 3.2.x |
| 6 | Tab-bar: 5 flikar | Spotify-mallen har 3. Explore och Radio får ingen plats. | `RootView.swift:790-804` (`Tab` Home/Explore/Radio/Library/Search); `:911` (Radio-migrering). **Verifierat.** | Funktion får inte försvinna. Gömda funktioner är det lata användaren aldrig hittar. | Behåll 5 flikar (Spotify-stil tolererar det) eller flytta Explore → Search-flikens browse-vy och Radio → Home-chip, men då med oförändrade vägar (`RadioView`, `ExploreView`) och samma antal tryck. Sluta inte gissa: beslutet är produktens. | H/M | 3.2.3, 2.4.5 |
| 7 | Tab-bar: omtryck på Search | Omtryck på aktiv Search-flik fokuserar fältet. Osynligt beteende. | `RootView.swift:884-896`. **Verifierat.** | Bra genväg. Egen tab-bar kan tappa den. | Bevara `noteSearchRetap` i egen tab-hantering. | M/L | – |
| 8 | Text: Dynamic Type XXL | Fasta fontstorlekar i flera ytor. Pillen använder `.font(.callout)` men glyph-knappar är fasta. Spelarens titel är `.system(size: 20)` fast. | `NowPlayingView+Pills.swift:30,54` (`size: 20` fast); `.font(.system(size:` finns i `DownloadsView` (8), `OnDeviceView` (8), `SearchView` (5), `NowPlayingView+Transport.swift` (2), `PlaybackPill.swift` (2). Räknat med grep. **Verifierat** att fasta storlekar finns. Hur det ser ut på XXL är **antaget**. Mini-playerns höjd vid XXL: `PlaybackPill.swift:93-94` använder fast padding och `lineLimit(1)`, så titeln trunkeras (**antaget** hur illa). | Redesignens "32 heavy / 22 bold / 15 / 13" är fasta tal i briefen. Fasta tal = Dynamic Type bryts. `SongRow` har däremot redan 2 rader vid access-storlek (`Common.swift:894`), bra, bevara. | Använd `DS.Typeface` via `@ScaledMetric`/`scaledFont` (finns: `Theme.swift:263`). Mini-player och rader: lägg `dynamicTypeSize.isAccessibilitySize`-gren (stack vertikalt, 2 rader). Bevara `SongRow`-logiken. | H/M | 1.4.4, 1.4.10 |
| 9 | Kö/ladda ner/gilla på rad = bara svep + långtryck | Core-åtgärder ligger i `swipeActions` och `contextMenu`. VoiceOver har inga namngivna actions på iOS-raden (de är `#if os(macOS)`). | `Common.swift:953-1000` (swipe, `#if os(iOS)`), `:945-951` (accessibilityAction bara macOS). `SongRow` har `.accessibilityElement(children: .ignore)` (`:942`). **Verifierat.** Att VoiceOver ändå visar swipe-actions i Actions-rotorn är **antaget** (SwiftUI exponerar normalt swipeActions så). contextMenu: samma. | Gestbaserat = osynligt. Redesignens "…" på raden (Spotify har det) hjälper alla. | Lägg trailing "…"-Menu på varje rad (samma `songContextMenu`-innehåll, inget nytt). Ta inte bort swipe. Lägg `accessibilityAction(named:)` för Play/Queue på iOS också. | H/M | 2.5.1, 4.1.2 |
| 10 | Now Playing: Like och More | 34 pt cirklar. Like syns bara om inloggad och `videoId` finns. Lägg-till-spellista finns bara via "…" (osynligt var). | `NowPlayingView+Pills.swift:65-77`, `PlayerControls.swift:37` (34 pt), `NowPlayingView+Transport.swift:253-300` (More 34 pt). **Verifierat** storlekarna. | Spotify har hjärta + "+" intill titeln. Under 44 pt. | Höj träffyta till 44 (behåll visuell storlek, lägg `contentShape` + frame). Behåll villkoret (`auth.signedIn`, `videoId`) men visa **disabled** + förklaring i stället för att dölja. | M/L | 2.5.8 |
| 11 | Now Playing: volym och scrubber | Volymraden har träffyta 14 pt hög. Scrubbern 34 pt hög men tunn. Båda drag-endast, men har `accessibilityAdjustableAction` (bra). | `NowPlayingView+Transport.swift:120-148` (`.frame(height: 14)`), `Common.swift:1290` (`.frame(height: 34)`), `:1297-1303` (adjustable). **Verifierat.** | Volymen är svår att träffa med skakig hand. Scrubbern är okej. | Volym: `.frame(height: 44)` på drag-ytan, behåll glyph-storlek. Scrubber: bevara adjustable och det 34→44-området. Bevara `accessibilityValue` ("x of y"). | M/L | 2.5.8 |
| 12 | Onboarding / inloggning | Primärknappen heter "Sign in with Google" men texten säger "Connect your YouTube Music account". Back-länken är vit 50 % på nästan svart. Skip/Guest 72 %. | `OnboardingView.swift:235,269,282` (`.white.opacity(0.5)`). Kontrast 50 % vit på ~svart ≈ 5:1 enligt min beräkning, alltså OK. **Antaget** att skuggan blir så mörk där. Sign-in-flödet själv ("requestLogin() + finish()") läser jag som verifierat: onboarding stängs direkt och inloggningen öppnas efteråt (`RootView.swift:67-70`). | Begriplighet: lat användare tvekar om "Google" eller "YouTube Music". Hårdkodad rosa (`Rose`) krockar med grön accent. | Byt knapptext till "Sign in with YouTube Music" eller "Continue with Google" **konsekvent** (innehåll, inte stil). Byt rosa skugga till redesignens palett. Behåll Skip/Guest, och att allt kan hoppas över. Bevara `interactiveDismissDisabled`+`done`-nyckeln. | M/L | 3.3.2, 1.4.3 |
| 13 | Konto/Inställningar | Inställningar nås via cirkel uppe till höger → sheet → "Settings" (2–3 tryck, långt från tummen). Cirkelns träffyta ~34 pt. | `AccountProfileSheet.swift:361-380,110-130`, `LibraryView.swift:55,105`. **Verifierat** att det är toppbar. Spotify flyttar profil till vänster/uppe. | Settings är sällan men viktigt (data, nedladdningar). Toppen är fel för en hand, men standard. | Behåll toppen, men ge ≥44 pt träffyta. Ingen ny väg behövs. | L/L | 2.5.8 |
| 14 | Library: toppbarsknappar | 40×34 pt (klocka, plus). Under 44 i höjd. "Recently Played" är gömd bakom klockan. | `LibraryView.swift:64-69,93-98` (`.frame(width: 40, height: 34)`). **Verifierat.** | Svårträffat. Spotify har "+" uppe höger, sökning uppe, så samma problem. | `.frame(minHeight: 44)`/`contentShape`. | M/L | 2.5.8 |
| 15 | Sök: tomma/felstate | Bra: "No results", "Search unavailable" med feltext, recents med "x" (28 pt). Recents-"x" är under 44. | `SearchView.swift:881-883,1241`, `:1776-1787` (`.frame(width: 28, height: 28)`). **Verifierat.** Tangentbordet tar bort sök-"x" i `.searchable` automatiskt (antaget). | Bevara state-texterna och "Remove … from recent searches"-etiketten. | `x`-knappen ≥44 träff. | L/L | 2.5.8 |
| 16 | Hem: laddning/fel | Skelett, "Your feed couldn't load" med Retry, "More items couldn't load" med Retry. Ingen särskild offline-indikator på Home. | `HomeView.swift:170-177,206-221`. **Verifierat.** Offline-banner/offline-läge på Home: **antaget** att det saknas (grep hittade ingen). | Offline = bara felmeddelande. Nedladdad musik är ändå spelbar. | Bevara allt ovan. Lägg en rad "Offline – visa Downloads" (länk till `DownloadsView`) i felstaten. Det är en genväg, ingen ny funktion. | M/L | 3.3.1 |
| 17 | Toast och flytande pill | Toast har fast `bottomClearance = 96` (iPhone). En flytande pill + tab-bar kan bli högre → toast hamnar under/över. Toast är `.isStaticText`, men annonseras den? | `Toast.swift:156,179-181,236-237`. **Verifierat** värdena. Att den inte annonseras via `AccessibilityNotification` är **antaget** (jag hittade ingen i grep). | Bekräftelser ("Added to queue") syns inte/hörs inte. | Räkna clearance från pillens faktiska höjd (eller `safeAreaInset`). Posta `AccessibilityNotification.Announcement` vid visning. | M/L | 4.1.3 |
| 18 | Reduce Motion / Transparency | Hanteras redan: pillen byter till solid fyllning (`PlaybackPill.swift:665-668`), Now Playing har `motionReduced` (`NowPlayingView.swift:118`), onboarding använder `Motion.once`. | **Verifierat.** | Redesignens artwork-tintade pill + gradient + parallax måste behålla det. Tint = färgad fyllning är opak, så den påverkas inte av transparency. Gradienten/mesh-animation: kolla att `legacy_mesh_gradient`/`reduce_dynamic_blur` fortfarande styr. | Bevara `MiniPlayerChrome(reduceTransparency:)` och `motionReduced`. Tillåt inte nya `.repeatForever` utan `motionReduced`-vakt. | M/L | 2.3.3 |
| 19 | Tint-kontrast i mini-player | Artwork-tintad pill: text/glyph måste klara 4,5:1 mot **vilken** omslagsfärg som helst, även vit eller gul. Dagens pill är genomskinlig/material, så problemet är nytt. Spelaren har redan scrim-logik (`needsReadabilityScrim`). | `NowPlayingView+Stage.swift:76-124,440-460`. **Verifierat** att scrim-logik finns för spelaren men ingen för pillen. | Gul/vit omslag → vit text försvinner. | Tint = mörk variant (t.ex. 35 % ljusstyrka, mixad mot `#121212`), alltid vit text. Eller välj text svart/vit efter luminans. Testa med rent vitt omslag. | H/M | 1.4.3 |
| 20 | Skärmläsarordning i spelaren | Pillen: en samlad knapp (titel+artist+hint) följd av play/next/party. Bra. Spelaren: hero-bilden har etikett men trycks inte. Svep-kommentaren på `stage` är `accessibilityHint` på hela stagen. | `PlaybackPill.swift:84-85`, `NowPlayingView+Stage.swift:213,275`. **Verifierat** att etiketterna finns. Faktisk läsordning: **antaget**. | Redesignens nya layout ändrar ordningen (titel vänster, hjärta höger). | Behåll `accessibilityLabel`/`Hint`. Sätt `accessibilitySortPriority` eller ordna vyn så titel → hjärta → scrubber → transport. | M/M | 1.3.2 |
| 21 | Widget | Medium-widgeten har previous/play/next. Small har inga knappar (bara `widgetURL` → spelaren). Knappar använder SF-symboler utan egen etikett, men är intents. Systemfärger, ingen hårdkodad accent förutom `Color.accentColor` (blir grön). | `BitChordWidget.swift:69,99-116,95`. **Verifierat.** | Grön accent i widget på `.fill.tertiary` bakgrund: kontrast i ljust läge (antaget låg). | Använd `.widgetAccentable()` eller primärfärg för statusraden. Rör inte widgetens funktion. | L/L | 1.4.3 |
| 22 | iPad | Pillen monteras per flik (620 pt bred), sidebar är `IPadSidebar`. Redesignens mobil-tab-bar gäller **bara compact width**. | `RootView.swift:1162-1170,1480-1490`, `:698-788` (`sizeClass == .regular`). **Verifierat.** | Redesign som ändrar `else`-grenen (compact) får inte läcka till regular. | Gäll Spotify-mallen på compact. iPad behåller sin sidebar/pill tills annat beslutas. | M/L | – |
| 23 | Träffyte-konstanten | `Theme.Metrics.minHitTarget = 32` med kommentaren "Apple's minimum comfortable hit target". Apple säger 44. | `Theme.swift:~46-47`, `:276-283`. **Verifierat.** | Alla `minimumHitTarget()`-anrop ger 32 pt. Redesignen ärver det. | `DS.Metrics`: sätt 44 (minst 24 enligt WCAG 2.2, men 44 är målet). Rör inte `Theme`, det är ur scope för redesignen, men `DS` ska inte kopiera 32. | M/L | 2.5.8 |

---

## 4. Snabba vinster (≈15 min vardera)

Läsbart som specifikation till redesign-agenterna. Inget är en ny funktion.

1. **Play/Next i mini-playern: träffyta.** I `PlaybackPill.swift:809-838`, flytta in `.frame(width: 44, height: 44).contentShape(.rect)` i label-vyn före `.buttonStyle(.plain)`.
2. **Svart glyf på grön fyllning.** Bytt `.foregroundStyle(.white)` → `.black` (eller `Color.black`) på de tre ställena i fynd #3.
3. **Volymens träffyta.** `NowPlayingView+Transport.swift:148`: `.frame(height: 14)` → `.frame(height: 44)`. Själva spåret ritas redan centrerat (`:137`).
4. **Close-knapp i spelaren.** Lägg en `Button { dismiss() }` med `chevron.down` 44×44 i övre vänstra hörnet bredvid grabbern (`NowPlayingView+Layouts.swift:107`). Behåll grabbern.
5. **Namngivna VoiceOver-actions på iOS-raden.** Spegla macOS-blocket (`Common.swift:945-951`) för iOS: `accessibilityAction(named: "Play")`, "Add to Queue", "Download".
6. **Toast-clearance.** Ersätt konstanten 96 (`Toast.swift:179`) med pillens uppmätta höjd + tab-bar.
7. **Library toppknappar.** `LibraryView.swift:67,96`: `height: 34` → `minHeight: 44`.

---

## 5. Bevara. Det som redan är bra (får inte "fixas sönder")

- **Transportknappar i spelaren:** Previous/Next 53 pt, Play 92 pt med `contentShape(Rectangle())` och etiketter (`NowPlayingView+Transport.swift:183-241`).
- **Alla alternativ till gester i spelaren:** Lyrics/Up Next-knappar 44 pt med `isSelected`-trait (`NowPlayingView+Pills.swift:180-199`), så svepet upp/ned är bara en genväg (`NowPlayingView+Stage.swift:192-213`).
- **Scrubber och volym** har `accessibilityAdjustableAction` och värde (`Common.swift:1291-1303`, `Transport.swift:155-164`).
- **`SongRow`**: hela raden är en Button, 2 rader text vid accessibility-storlek (`Common.swift:894,931`).
- **Mini-playerns långtrycksmeny** (nästa 4 låtar, Clear, Skip to Best Part, Queue, Lyrics, Open Player) (`PlaybackPill.swift:747-805`). Det är enda vägen till kön från pillen på iPhone, så den måste finnas kvar.
- **Haptics** på transport, och `Motion`/reduce-transparency-vakter.
- **Felstater med Retry** (Home, Search), och sökrecents med "Remove … from recent searches".
- **Onboarding:** alla steg hoppbara, "Continue as Guest", `accessibilityLabel` på fältet och sidindikatorn ("Step 1 of 2").
- **Tangentbords-pill-logiken** (`RootView.swift:1212-1261`) är ett genomtänkt fall; portera, skriv inte om.

---

## 6. Verifierat vs. antaget

**Verifierat (läst i kod, fil:rad angiven ovan):** tab-strukturen, accessory-monteringen, mini-playerns knappar/gester/storlekar, Now Playing-stängningens gestzon, accent-vit-på-grön-användningarna, fasta fontstorlekar (grep-antal), swipe/contextMenu-baserade åtgärder, `minHitTarget = 32`, toast-clearance, toppbarsknapparnas storlek, onboarding-flödet och texterna.

**Antaget (kräver enhet/simulator):**
- Faktisk träffyta för plain-knappar utan `contentShape` (SwiftUI-beteende).
- Dynamic Type XXL-utseende i pill, spelare och rader.
- VoiceOver-läsordning och om `swipeActions`/`contextMenu` visas som actions i rotorn.
- Alla kontrastsiffror är beräknade på hex, inte mätta på skärm.
- Innehållet i `SongActionButtons` / `NowPlayingMoreMenuContent` (var "Add to playlist" ligger).
- Att Home saknar offline-indikator (inget träff i grep, men jag läste inte alla filer).
- Att toast inte annonseras (ingen träff på `AccessibilityNotification` i grep).

**Inte granskat:** Settings-sidor, DetailView (album/spellista/artist-sidor, som är redesignens "page headers"), Explore, Radio, UpNextPane-detaljer, LyricsPane, Downloads-vyn i detalj, IPadSidebar, Live Activity, delningskorten, WebDAV/SMB.
