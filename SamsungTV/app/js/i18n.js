/* BitChord TV: the app's words in the TV's language.
 *
 * English is written where it is used: BC.t('Added {0}', title). A language is a
 * table from that English text to its own; what it lacks stays English. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  var SV = {
    // Navigation and pages
    'Home': 'Hem', 'Search': 'Sök', 'Library': 'Bibliotek', 'Your library': 'Ditt bibliotek', 'Your Library': 'Ditt bibliotek',
    'Playlists': 'Spellistor', 'Albums': 'Album', 'Artists': 'Artister', 'Songs': 'Låtar', 'Videos': 'Videor', 'Queue': 'Kö', 'Settings': 'Inställningar',
    'Subscriptions': 'Prenumerationer', 'History': 'Historik', 'All': 'Alla', 'For you': 'För dig', 'Recently added': 'Nyligen tillagt',
    'Playlist': 'Spellista', 'Album': 'Album', 'Artist': 'Artist', 'Liked Music': 'Gillad musik',
    'Good morning': 'God morgon', 'Good afternoon': 'God eftermiddag', 'Good evening': 'God kväll',
    'See all': 'Visa alla', 'All songs': 'Alla låtar', 'Show earlier': 'Visa tidigare', 'Show more': 'Visa fler', 'More': 'Mer',
    'Cannot load this page': 'Sidan kan inte visas', 'Something went wrong.': 'Något gick fel.', 'Try again': 'Försök igen', 'Refresh': 'Uppdatera',
    'Nothing here yet': 'Inget här än', 'Save music in YouTube Music and it shows up here.': 'Spara musik i YouTube Music så visas den här.',
    'Not the whole list was loaded: {0}': 'Hela listan kunde inte hämtas: {0}',

    // Playing
    'Play': 'Spela', 'Play now': 'Spela nu', 'Play next': 'Spela härnäst', 'Shuffle': 'Blanda', 'Shuffle all': 'Blanda alla', 'Resume {0}': 'Fortsätt {0}',
    'Previous': 'Föregående', 'Next': 'Nästa', 'Repeat': 'Upprepa', 'Nothing playing': 'Inget spelas', 'Pick something to play': 'Välj något att spela',
    'Nothing is playing.': 'Inget spelas.', 'Now playing': 'Spelas nu', 'Now playing · {0}': 'Spelas nu · {0}', 'Loading…': 'Laddar…',
    'Playback problem': 'Uppspelningsfel', 'Shuffle on': 'Blanda på', 'Shuffle off': 'Blanda av', 'Smart Shuffle on': 'Smart blandning på',
    'Repeat off': 'Upprepa av', 'Repeat queue': 'Upprepa kön', 'Repeat this song': 'Upprepa låten', 'Autoplay on': 'Autospel på', 'Autoplay off': 'Autospel av',
    'Start radio': 'Starta radio', 'Radio from {0}': 'Radio från {0}', 'Go to album': 'Gå till albumet', 'Go to artist': 'Gå till artisten',
    'Shuffling your library…': 'Blandar ditt bibliotek…', 'Shuffling your liked songs…': 'Blandar dina gillade låtar…',
    'No music to shuffle.': 'Det finns ingen musik att blanda.', 'No liked songs yet.': 'Inga gillade låtar än.', 'Sign in to shuffle your library.': 'Logga in för att blanda ditt bibliotek.',
    'This track could not be played.': 'Låten kunde inte spelas.', 'Playback could not start.': 'Uppspelningen kunde inte starta.', 'The audio stream failed.': 'Ljudströmmen bröts.',
    'This TV cannot play {0} files.': 'TV:n kan inte spela {0}-filer.', 'No connection. Trying again…': 'Ingen anslutning. Försöker igen…',
    'No connection. The song continues when it is back.': 'Ingen anslutning. Låten fortsätter när den är tillbaka.',
    'This TV cannot play animated covers with music, so they are now off.': 'TV:n klarar inte rörliga omslag ihop med musik, så de är nu av.',
    'YouTube will not play this one on the TV.': 'YouTube spelar inte den här på TV:n.',

    // Queue
    'Up next': 'Näst på tur', 'Next up': 'Näst på tur', 'Played': 'Spelat', 'Autoplay': 'Autospel', 'From your queue': 'Från din kö', 'Smart Shuffle': 'Smart blandning',
    'Add to queue': 'Lägg till i kön', 'Keep in queue': 'Behåll i kön', 'Remove from queue': 'Ta bort från kön', 'Move up': 'Flytta upp', 'Move down': 'Flytta ner',
    'Playing next: {0}': 'Spelas härnäst: {0}', 'Added {0}': 'Lade till {0}', 'Clear': 'Rensa',
    'The queue is empty': 'Kön är tom', 'Play an album, artist or song and it will show up here.': 'Spela ett album, en artist eller en låt så visas den här.',
    'The queue repeats from the start.': 'Kön börjar om från början.', 'Nothing queued after this song.': 'Inget mer i kön efter den här låten.',

    // Lyrics and sleep timer
    'Lyrics': 'Låttext', 'Loading lyrics…': 'Hämtar låttext…', 'Lyrics could not be loaded.': 'Låttexten kunde inte hämtas.', 'No lyrics for this song.': 'Det finns ingen låttext till den här låten.',
    'Sleep timer': 'Insomningstimer', 'Sleep in {0} min': 'Pausar om {0} min', 'Sleep after this song': 'Pausar efter låten', 'End of this song': 'När låten är slut',
    'Turn off': 'Stäng av', 'Sleep timer off': 'Insomningstimern är av', 'The music pauses by itself.': 'Musiken pausas av sig själv.',
    'The music pauses in {0} min': 'Musiken pausas om {0} min', 'The music pauses after this song': 'Musiken pausas efter den här låten', 'Sleep timer: the music is paused.': 'Insomningstimer: musiken är pausad.',

    // Search
    'Search YouTube Music': 'Sök i YouTube Music', 'Songs, albums or artists': 'Låtar, album eller artister', 'Recent searches': 'Senaste sökningar',
    'Press OK to type. Results appear as you type.': 'Tryck OK för att skriva. Resultaten visas medan du skriver.',
    'No matches': 'Inga träffar', 'Nothing matches "{0}".': 'Inget matchar "{0}".', 'Search failed': 'Sökningen misslyckades',

    // Likes, library and playlists
    'Like': 'Gilla', 'Remove like': 'Sluta gilla', 'Added to Liked songs': 'Tillagd i Gillad musik', 'Removed from Liked songs': 'Borttagen från Gillad musik',
    'Add to playlist': 'Lägg till i spellista', 'Added to {0}': 'Tillagd i {0}', 'Remove from this playlist': 'Ta bort från spellistan', 'Removed from {0}': 'Borttagen från {0}',
    'You have no playlists yet. Create one on your phone.': 'Du har inga spellistor än. Skapa en på mobilen.',
    'New playlist': 'Ny spellista', 'Create': 'Skapa', 'Created {0}': 'Skapade {0}', 'Rename': 'Byt namn', 'Rename playlist': 'Byt namn på spellistan', 'Renamed to {0}': 'Heter nu {0}',
    'Save': 'Spara', 'Name': 'Namn', 'Type a name first.': 'Skriv ett namn först.', 'Delete playlist': 'Radera spellistan', 'Delete {0}?': 'Radera {0}?', 'Deleted {0}': 'Raderade {0}',
    'The playlist is deleted from your YouTube Music account, on all your devices. This cannot be undone.': 'Spellistan raderas från ditt YouTube Music-konto, på alla dina enheter. Det går inte att ångra.',
    'With the Google sign-in, playlists are created, renamed and deleted on your phone. To do it here, choose Link with your Mac in Settings.': 'Med Google-inloggningen skapar, ändrar och raderar du spellistor på mobilen. Vill du göra det på TV:n väljer du Länka med din Mac i Inställningar.',
    'Save to library': 'Spara i biblioteket', 'Saved to library': 'Sparad i biblioteket', 'Remove from library': 'Ta bort från biblioteket', 'Removed from library': 'Borttagen från biblioteket',
    'Subscribe': 'Prenumerera', 'Subscribed': 'Du prenumererar nu', 'Unsubscribe': 'Sluta prenumerera', 'Unsubscribed': 'Prenumerationen är avslutad',
    'That playlist is no longer on this TV.': 'Spellistan finns inte längre på TV:n.', 'YouTube Music refused the change.': 'YouTube Music nekade ändringen.',
    'YouTube Music refused the change with the Google sign-in.': 'YouTube Music nekade ändringen med Google-inloggningen.', 'Create and delete playlists on your phone.': 'Skapa och radera spellistor på mobilen.',

    // Signing in
    'Plays straight on the TV. Sign in once to get your library.': 'Spelar direkt på TV:n. Logga in en gång för att få ditt bibliotek.',
    'Sign in': 'Logga in', 'Sign in with Google': 'Logga in med Google', 'Link with your Mac instead': 'Länka med din Mac i stället', 'Link with your Mac': 'Länka med din Mac', 'Use without signing in': 'Använd utan att logga in',
    'Not signed in': 'Inte inloggad', 'Sign in to YouTube Music to see your library.': 'Logga in på YouTube Music för att se ditt bibliotek.',
    'Signed in with Google. The sign-in is stored on this TV only. Home shows general YouTube Music picks, not yours.': 'Inloggad med Google. Inloggningen sparas bara på den här TV:n. Hem visar allmänna förslag från YouTube Music, inte dina egna.',
    'Linked with your Mac. The sign-in is stored on this TV only.': 'Länkad med din Mac. Inloggningen sparas bara på den här TV:n.',
    'Not signed in: search and public music only.': 'Inte inloggad: bara sökning och offentlig musik.',
    'Remove sign-in': 'Ta bort inloggningen', 'Remove the sign-in?': 'Ta bort inloggningen?', 'This TV forgets your YouTube Music account.': 'TV:n glömmer ditt YouTube Music-konto.', 'Sign-in removed': 'Inloggningen är borttagen',
    'The YouTube Music sign-in has expired. Sign in again.': 'Inloggningen på YouTube Music har gått ut. Logga in igen.',
    'The YouTube Music sign-in has expired. Send it again from your Mac.': 'Inloggningen på YouTube Music har gått ut. Skicka den igen från din Mac.',
    'In BitChord on the Mac: Settings, Samsung TV, then type this code': 'I BitChord på datorn: Inställningar, Samsung-TV, och skriv sedan koden',
    'Linking is not available in this build.': 'Länkning finns inte i den här versionen.', 'Link your Mac to do this.': 'Länka din Mac för att göra det här.',
    'Starting…': 'Startar…', 'Waiting for your Mac…': 'Väntar på din Mac…', 'Getting a code…': 'Hämtar en kod…', 'Waiting for your phone…': 'Väntar på din mobil…',
    'On your phone open {0} and enter': 'Öppna {0} på mobilen och ange',
    'Too many wrong codes. Choose Link with your Mac again.': 'För många fel koder. Välj Länka med din Mac igen.', 'The code has expired. Choose Link with your Mac again.': 'Koden har gått ut. Välj Länka med din Mac igen.',
    'YouTube Music would not give this TV your library with the Google sign-in. Choose Link with your Mac instead.': 'YouTube Music lämnar inte ut ditt bibliotek till TV:n med Google-inloggningen. Välj Länka med din Mac i stället.',
    'YouTube changed its TV sign-in. BitChord needs an update.': 'YouTube har ändrat sin TV-inloggning. BitChord behöver uppdateras.', 'YouTube did not give a sign-in code. Try again.': 'YouTube gav ingen inloggningskod. Försök igen.',
    'Sign-in was declined on the phone.': 'Inloggningen nekades på mobilen.', 'The code expired. Choose Sign in with Google again.': 'Koden gick ut. Välj Logga in med Google igen.', 'Sign-in failed. Try again.': 'Inloggningen misslyckades. Försök igen.',
    'Sign in with Google again.': 'Logga in med Google igen.', 'Signed out.': 'Utloggad.', 'The Google sign-in has ended. Sign in again.': 'Google-inloggningen har upphört. Logga in igen.', 'Could not reach your Google account. Try again.': 'Ditt Google-konto kunde inte nås. Försök igen.',

    // Network
    'No connection. Check the TV\'s internet.': 'Ingen anslutning. Kontrollera TV:ns internet.', 'YouTube Music did not answer in time.': 'YouTube Music svarade inte i tid.',
    'YouTube Music refused the request ({0}).': 'YouTube Music nekade förfrågan ({0}).', 'YouTube Music did not answer ({0}). Try again.': 'YouTube Music svarade inte ({0}). Försök igen.',
    'The TV helper did not start. Close BitChord and open it again.': 'TV:ns hjälptjänst startade inte. Stäng BitChord och öppna det igen.', 'The TV helper refused the request.': 'TV:ns hjälptjänst nekade förfrågan.',
    'Request failed ({0})': 'Förfrågan misslyckades ({0})',

    // Settings
    'Animated covers: On': 'Rörliga omslag: på', 'Animated covers: Off': 'Rörliga omslag: av', 'Play from a computer': 'Spela från en dator', 'Playback check': 'Uppspelningskontroll',
    'Segmented playback.': 'Segmenterad uppspelning.', 'Plain playback.': 'Enkel uppspelning.', 'Song {0}, TV reports {1}.': 'Låt {0}, TV:n anger {1}.', 'Segment list {0}.': 'Segmentlista {0}.', 'Last problem: {0}.': 'Senaste problem: {0}.',
    'playback stopped at {0} of {1}': 'uppspelningen stannade vid {0} av {1}',
    'Remote': 'Fjärrkontroll', 'Arrows move, OK selects, Back returns. Play/Pause, ⏮ ⏭ and ⏪ ⏩ work everywhere.': 'Pilarna flyttar, OK väljer, Tillbaka går tillbaka. Spela/Paus, ⏮ ⏭ och ⏪ ⏩ fungerar överallt.',
    'On a song, press Right to {0} and OK for play next, add to queue and more.': 'På en låt: tryck Höger till {0} och OK för att spela härnäst, lägga till i kön och mer.',
    'Phones and computers': 'Mobiler och datorer', 'Play and control this TV from BitChord on your phone or computer: open Connect there and choose this TV.': 'Spela på och styr TV:n från BitChord på mobilen eller datorn: öppna Connect där och välj den här TV:n.',
    'If it is not listed, enter {0}.': 'Om den inte syns, ange {0}.', 'Remove {0}': 'Ta bort {0}', 'Remove {0}?': 'Ta bort {0}?', 'It must be paired again to control this TV.': 'Den måste parkopplas igen för att styra TV:n.',
    'Code {0}': 'Kod {0}', '{0} wants to control this TV': '{0} vill styra den här TV:n', 'No': 'Nej', 'Yes, the codes match': 'Ja, koderna stämmer',
    '{0} can now control this TV': '{0} kan nu styra den här tv:n',
    'Cancel': 'Avbryt', 'Remove': 'Ta bort', 'Leave BitChord?': 'Lämna BitChord?', 'The music stops.': 'Musiken stannar.', 'Stay': 'Stanna kvar', 'Leave': 'Lämna', 'Use the Home button to leave BitChord.': 'Använd hemknappen för att lämna BitChord.',

    // The companion on a computer
    'Your computer': 'Din dator', 'Plays your own files. Start sharing on the computer, then enter what it shows.': 'Spelar dina egna filer. Starta delningen på datorn och skriv sedan in det som visas där.',
    'Companion address': 'Datorns adress', 'Pairing PIN': 'PIN-kod', '6 digits': '6 siffror', 'Connect': 'Anslut', 'Connecting…': 'Ansluter…', 'Pairing with {0}…': 'Parkopplar med {0}…',
    'Enter the address the companion shows, like 192.168.1.20:8765. Only local network addresses work.': 'Skriv adressen som visas på datorn, till exempel 192.168.1.20:8765. Bara adresser i det lokala nätverket fungerar.',
    'That address is not a BitChord TV Companion.': 'Det finns ingen BitChord TV Companion på den adressen.',
    'Companion': 'Dator', 'Address': 'Adress', 'Computer': 'Namn', 'Version': 'Version', 'Not reachable': 'Går inte att nå', '(scanning…)': '(söker igenom…)',
    'Rescan library': 'Sök igenom igen', 'Change companion': 'Byt dator', 'Use YouTube Music': 'Använd YouTube Music', 'Forget this TV': 'Glöm den här TV:n', 'Forget this TV?': 'Glömma den här TV:n?',
    'Rescanning. New music appears in a moment.': 'Söker igenom. Ny musik visas strax.', 'You will need a new PIN from the companion to connect again.': 'Du behöver en ny PIN-kod från datorn för att ansluta igen.',
    'This TV was removed from the companion.': 'TV:n är borttagen från datorn.', 'The companion no longer knows this TV. Pair again with the PIN it shows.': 'Datorn känner inte längre igen TV:n. Parkoppla igen med PIN-koden som visas där.',
    'Scanning your library': 'Söker igenom ditt bibliotek', 'No music found': 'Ingen musik hittades', 'The companion is still reading your music folders. This takes a moment the first time.': 'Datorn läser fortfarande in dina musikmappar. Det tar en stund första gången.',
    'The companion found no audio files. Check the --music folder it was started with.': 'Datorn hittade inga ljudfiler. Kontrollera mappen --music som den startades med.',
    'Add music to the companion\'s folders, then choose Rescan in Settings.': 'Lägg musik i datorns mappar och välj sedan Sök igenom igen i Inställningar.', 'No playlists yet': 'Inga spellistor än',
    'Put .m3u playlist files in your music folder, then choose Rescan in Settings.': 'Lägg .m3u-filer i din musikmapp och välj sedan Sök igenom igen i Inställningar.',
    'Cannot reach the companion. Check that it is running and on this network.': 'Datorn går inte att nå. Kontrollera att delningen är igång och att den är på samma nätverk.', 'The companion did not answer in time.': 'Datorn svarade inte i tid.',
    'No companion is set up.': 'Ingen dator är inställd.', 'The companion sent an unreadable answer.': 'Datorn skickade ett oläsligt svar.', 'The PIN has six digits.': 'PIN-koden har sex siffror.', 'Pairing answer had no token.': 'Parkopplingen gav inget giltigt svar.',
    'The companion sent no playable source.': 'Datorn skickade inget spelbart ljud.',
    // Said by the companion itself
    'Pair this TV with the PIN shown by the companion.': 'Parkoppla TV:n med PIN-koden som visas på datorn.', 'That PIN is not right. Check the companion window.': 'PIN-koden stämmer inte. Titta i fönstret på datorn.',
    'The PIN expired. Restart the companion for a new PIN.': 'PIN-koden har gått ut. Starta om delningen för en ny.', 'Too many wrong PINs. Wait for the new PIN.': 'För många fel PIN-koder. Vänta på den nya.', 'Pairing failed.': 'Parkopplingen misslyckades.',
    'Album not found.': 'Albumet hittades inte.', 'Artist not found.': 'Artisten hittades inte.', 'Playlist not found.': 'Spellistan hittades inte.', 'Track not found.': 'Låten hittades inte.', 'Track file is missing.': 'Låtens fil saknas.',
    'This media link expired or was revoked.': 'Länken till låten har gått ut.'
  };

  /** One and many; a language's own pair for the English word. */
  var SV_COUNTS = { song: ['låt', 'låtar'], album: ['album', 'album'] };

  var tv = (root.navigator && root.navigator.language) || 'en';
  BC.lang = /^sv\b/i.test(tv) ? 'sv' : 'en';
  var words = BC.lang === 'sv' ? SV : {}, counts = BC.lang === 'sv' ? SV_COUNTS : {};

  /** `english` in the TV's language, with {0}, {1}… filled in. Anything unknown comes back as it is. */
  BC.t = function (english) {
    var args = arguments;
    var s = words.hasOwnProperty(english) ? words[english] : english;
    return args.length < 2 ? s : s.replace(/\{(\d)\}/g, function (all, i) { return args[+i + 1]; });
  };

  BC.plural = function (n, one) {
    var w = counts[one] || [one, one + 's'];
    return n + ' ' + w[n === 1 ? 0 : 1];
  };

  /** The words written in index.html. Once, before anything else is drawn. */
  BC.translatePage = function (doc) {
    if (BC.lang === 'en') { return; }
    doc.documentElement.lang = BC.lang;
    var walk = doc.createTreeWalker(doc.body, 4 /* text */, null, false), node;
    while ((node = walk.nextNode())) {
      var s = node.nodeValue.replace(/^\s+|\s+$/g, '');
      if (words.hasOwnProperty(s)) { node.nodeValue = words[s]; }
    }
    ['placeholder', 'title'].forEach(function (a) {
      Array.prototype.forEach.call(doc.querySelectorAll('[' + a + ']'), function (el) { el.setAttribute(a, BC.t(el.getAttribute(a))); });
    });
  };
  BC.SV = SV;
})(this);
