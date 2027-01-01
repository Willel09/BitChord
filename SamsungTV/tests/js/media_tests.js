/* Lyrics and animated covers. Run by tests/run-tests.sh. */
var BC = this.BC;
function wait() { return new Promise(function (r) { var n = 0; (function spin() { if (++n > 40) { r(); } else { Promise.resolve().then(spin); } })(); }); }
function store() { var d = {}; return new BC.Settings({ getItem: function () { return null; }, setItem: function (k, v) { d[k] = v; } }); }
function yt(route) {
  var y = { log: [], helper: function () { return Promise.resolve(); } };
  y.transport = function (method, url, headers, body) {
    y.log.push(url);
    var r = route(decodeURIComponent(url), body ? JSON.parse(body) : null, headers);
    if (r === 'offline') { return Promise.reject(new Error('offline')); }
    return Promise.resolve(r === undefined ? { status: 404, body: '' } : { status: 200, body: typeof r === 'string' ? r : JSON.stringify(r) });
  };
  return y;
}
var SONG = { id: 'fHI8X4OXluQ', title: 'Blinding Lights (Official Audio)', artist: 'The Weeknd - Topic', album: 'After Hours', duration: 200 };
var WORDS = 'alpha bravo charlie delta echo foxtrot golf hotel india juliett kilo lima mike';
var NEXT = { a: { tabRenderer: { endpoint: { browseEndpoint: { browseId: 'MPLYx', c: { pageType: 'MUSIC_PAGE_TYPE_TRACK_LYRICS' } } } } } };
var PLAIN = { c: { musicDescriptionShelfRenderer: { description: { runs: [{ text: WORDS + '\nnovember' }] } } } };
function record(words, extra) {
  var r = { trackName: 'Blinding Lights', artistName: 'The Weeknd', duration: 200, syncedLyrics: '[00:10.00]' + words + '\n[02:40.50]november' };
  for (var k in (extra || {})) { r[k] = extra[k]; }
  return r;
}
function lyricsRoute(opts) {
  return function (url, body) {
    if (url.indexOf('/next') >= 0) { return NEXT; }
    if (url.indexOf('/browse') >= 0) { return body.context.client.clientName === 'ANDROID_MUSIC' ? (opts.timed || {}) : (opts.plain || {}); }
    if (url.indexOf('/api/get') >= 0) { return opts.get; }
    if (url.indexOf('/api/search') >= 0) { return opts.search ? opts.search(url) : []; }
  };
}

test('lyrics: YouTube titles are cleaned like the app cleans them', function () {
  var c = BC.Lyrics.cleanTitle;
  eq(c('Dracula (feat. JENNIE)'), 'Dracula');
  eq(c('Song ft. Someone'), 'Song');
  eq(c('夜に駆ける 歌詞'), '夜に駆ける');
  eq(c('Blinding Lights (Official Audio)'), 'Blinding Lights');
  eq(c('Song (Live)'), 'Song (Live)');
  eq(c('AIKA & NAHREEL FORTY (AUDIO) FT AZAWI', 'Aika & Nahreel'), 'FORTY');
  eq(c('Aika Song', 'Aika'), 'Aika Song');
  eq(BC.Lyrics.cleanArtist('The Weeknd - Topic'), 'The Weeknd');
});

test('lyrics: only the same recording scores', function () {
  var s = BC.Lyrics.score, want = { title: 'One', artist: 'A & B', duration: 200 };
  ok(s(want, { title: 'One', artist: 'B', duration: 201 }) > 0);
  eq(s(want, { title: 'One', artist: 'C', duration: 200 }), null);
  eq(s(want, { title: 'Two', artist: 'A', duration: 200 }), null);
  eq(s(want, { title: 'One', artist: 'A', duration: 230 }), null);
  eq(s(want, { title: 'One', duration: 200 }), null);
});

test('lyrics: LRC stamps, offsets, gaps and the current line', function () {
  var lines = BC.Lyrics.parseLrc('[offset:500]\n[00:06.00]<00:06.00>hi <00:07.00>there\n[00:08.00]\n[00:09.00][00:30.5]yo');
  eq(lines, [{ t: 0, text: '' }, { t: 6.5, text: 'hi there' }, { t: 9.5, text: 'yo' }, { t: 31, text: 'yo' }]);
  eq(BC.Lyrics.indexAt(lines, 0.2), 0);
  eq(BC.Lyrics.indexAt(lines, 10), 2);
  eq(BC.Lyrics.indexAt([{ t: 5 }], 1), -1);
});

test('lyrics: timed YouTube lines need every cue', function () {
  var page = function (entries) { return { x: { timedLyricsModel: { lyricsData: { timedLyricsData: entries } } } }; };
  var cue = function (t, ms) { return { lyricLine: t, cueRange: { startTimeMilliseconds: String(ms), endTimeMilliseconds: String(ms + 1) } }; };
  eq(BC.Lyrics.parseTimed(page([cue('b', 2000), cue('a', 1000)])), [{ t: 1, text: 'a' }, { t: 2, text: 'b' }]);
  eq(BC.Lyrics.parseTimed(page([cue('a', 1), { lyricLine: 'b' }])), []);
});

test('lyrics: LRCLIB synced wins over YouTube plain text when the words agree, and is cached', function () {
  var y = yt(lyricsRoute({ plain: PLAIN, get: record(WORDS) }));
  var l = new BC.Lyrics(y);
  return l.get(SONG).then(function (r) {
    eq([r.synced, r.source, r.lines.length], [true, 'LRCLIB', 3]);
    ok(y.log.some(function (u) { return u.indexOf('track_name=Blinding%20Lights&artist_name=The%20Weeknd&duration=200') > 0; }));
    var n = y.log.length;
    return l.get(SONG).then(function () { eq(y.log.length, n); });
  });
});

test('lyrics: disagreeing or wrong-artist LRCLIB words fall back to YouTube text', function () {
  var other = 'one two three four five six seven eight nine ten eleven twelve thirteen';
  return new BC.Lyrics(yt(lyricsRoute({ plain: PLAIN, get: record(other) }))).get(SONG).then(function (r) {
    eq([r.synced, r.source, r.lines.length], [false, 'YouTube Music', 2]);
    return new BC.Lyrics(yt(lyricsRoute({ get: record(WORDS, { artistName: 'Nobody' }) }))).get(SONG);
  }).then(function (r) { eq(r.lines, []); });
});

test('lyrics: search is retried with the first credited artist', function () {
  var y = yt(lyricsRoute({ search: function (u) { return /artist_name=The Weeknd$/.test(u) ? [record(WORDS)] : []; } }));
  return new BC.Lyrics(y).get({ id: 'abcdefghijk', title: 'Blinding Lights', artist: 'The Weeknd, Guest', duration: 200 })
    .then(function (r) { eq(r.source, 'LRCLIB'); });
});

test('lyrics: offline rejects and is asked again', function () {
  var down = true;
  var l = new BC.Lyrics(yt(function (u, b) { return down ? 'offline' : lyricsRoute({ get: record(WORDS) })(u, b); }));
  return l.get(SONG).then(function () { fail('resolved'); }, function () {
    down = false;
    return l.get(SONG).then(function (r) { eq(r.synced, true); });
  });
});

// ---------------------------------------------------------------- canvas
var CLIP = 'https://mvod.itunes.apple.com/a/sq.m3u8', TALL = 'https://mvod.itunes.apple.com/a/tall.m3u8';
function jwt(exp) { return 'eyJh.' + 'ey' + base64('{"x":1,"exp":' + exp + '}').slice(2) + '.sig'; }
function base64(s) {
  var a = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/', out = '';
  for (var i = 0; i < s.length; i += 3) {
    var n = s.charCodeAt(i) << 16 | (s.charCodeAt(i + 1) || 0) << 8 | (s.charCodeAt(i + 2) || 0);
    for (var j = 0; j < 4; j++) { out += i + j <= s.length ? a.charAt(n >> (18 - 6 * j) & 63) : ''; }
  }
  return out;
}
this.atob = function (s) {
  var a = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/', bits = 0, n = 0, out = '';
  for (var i = 0; i < s.length; i++) {
    if (s[i] === '=') { break; }
    n = n << 6 | a.indexOf(s[i]); bits += 6;
    if (bits >= 8) { bits -= 8; out += String.fromCharCode(n >> bits & 255); }
  }
  return out;
};
function appleSong(extra) {
  var a = { name: 'Blinding Lights', artistName: 'The Weeknd', albumName: 'After Hours', durationInMillis: 200000,
    url: 'https://music.apple.com/us/album/blinding-lights/1499378108?i=1' };
  for (var k in (extra || {})) { a[k] = extra[k]; }
  return { id: '1', attributes: a };
}
var VIDEO = { motionDetailSquare: { video: CLIP }, motionDetailTall: { video: TALL } };
function canvasRoute(o) {
  return function (url, body, headers) {
    if (url.indexOf('/us/browse') >= 0) { return '<script src="/assets/index~abc.js">'; }
    if (url.indexOf('/assets/index~abc.js') >= 0) { return 'var t="' + jwt(4000000000) + '"'; }
    if (url.indexOf('/search?') >= 0) { ok(headers['X-BC-Bearer'], 'token sent'); return { results: { songs: { data: o.songs || [] } } }; }
    if (url.indexOf('/albums/1499378108') >= 0) { return { data: [{ attributes: { name: 'After Hours', editorialVideo: o.album } }] }; }
    if (url.indexOf('canvas.json') >= 0) { return { items: o.community || [] }; }
  };
}
function lookup(o, track) { return new BC.Canvas({ youtube: yt(canvasRoute(o)), store: store() }).lookup(track || SONG); }

test('canvas: matching rejects other versions, artists and lengths', function () {
  var q = { title: 'Blinding Lights', artist: 'The Weeknd', album: 'After Hours', duration: 200 };
  var c = function (extra) { var x = { title: 'Blinding Lights', artist: 'The Weeknd', duration: 200 }; for (var k in extra) { x[k] = extra[k]; } return BC.Canvas.accepts(q, x); };
  eq([c({}), c({ title: 'Blinding Lights (Remix)' }), c({ title: 'Blinding Lights Live' }), c({ artist: 'Other' }), c({ duration: 260 }), c({ title: 'Save Your Tears' })],
    [true, false, false, false, false, false]);
  eq(BC.Canvas.clean('Song (Official Video) | Label'), 'Song');
});

test('canvas: Apple song clip, then its album, then the community index', function () {
  return lookup({ songs: [appleSong({ editorialVideo: VIDEO })] }).then(function (r) {
    eq(r, { url: CLIP, fallback: TALL, source: 'apple' });
    return lookup({ songs: [appleSong()], album: VIDEO });
  }).then(function (r) {
    eq(r.url, CLIP);
    var url = 'https://vivimusicanvas.mkmdevilmi.workers.dev/Song/1.mp4';
    return lookup({ community: [{ song: 'Blinding Lights', artist: 'The Weeknd', url: url }] }).then(function (c) { eq(c, { url: url, fallback: null, source: 'community' }); });
  });
});

test('canvas: hits and misses are cached, network failures are not; foreign clip hosts are ignored', function () {
  var down = true, s = store();
  var y = yt(function (u, b, h) { return down ? 'offline' : canvasRoute({ songs: [appleSong({ editorialVideo: { motionDetailSquare: { video: 'https://evil.example/x.mp4' } } })] })(u, b, h); });
  var c = new BC.Canvas({ youtube: y, store: s });
  return c.lookup(SONG).then(function (r) {
    eq(r, null);
    eq(s.get('canvasCache'), undefined);
    down = false;
    return c.lookup(SONG);
  }).then(function (r) {
    eq(r, null);
    var n = y.log.length;
    return c.lookup(SONG).then(function () { eq(y.log.length, n); });
  });
});

function FakeVideo() { FakeAudio.call(this); this.style = {}; this.attributes = {}; this.parentNode = null; }
FakeVideo.prototype = Object.create(FakeAudio.prototype);
FakeVideo.prototype.setAttribute = function (k, v) { this.attributes[k] = v; };
FakeVideo.prototype.removeAttribute = function (k) { delete this.attributes[k]; if (k === 'src') { this.src = ''; } };

function rig() {
  var audio = new FakeAudio();
  var tracks = [{ id: 'a', title: 'A', artist: 'X' }, { id: 'b', title: 'B', artist: 'X' }];
  var player = new BC.Player(audio, { source: function () { return Promise.resolve({ url: 'u', mime: 'audio/mp4' }); } });
  var box = { kids: [], appendChild: function (v) { this.kids.push(v); v.parentNode = this; }, removeChild: function (v) { this.kids.splice(this.kids.indexOf(v), 1); } };
  var ticks = {}, r = { audio: audio, player: player, box: box, tracks: tracks, blocked: 0, asked: 0, later: [] };
  r.store = store();
  r.view = new BC.Canvas.View({
    canvas: { lookup: function () { r.asked++; return Promise.resolve({ url: CLIP, fallback: TALL }); } },
    player: player, box: box, store: r.store, doc: { hidden: false, createElement: function () { return new FakeVideo(); } },
    onBlocked: function () { r.blocked++; }, later: function (fn) { r.later.push(fn); },
    every: function (fn) { ticks.fn = fn; return 1; }, cancel: function () { ticks.fn = null; }
  });
  r.tick = function (n) { for (var i = 0; i < n && ticks.fn; i++) { ticks.fn(); } };
  r.start = function () { r.view.setVisible(true); return player.playList(tracks, 0).then(wait); };
  return r;
}

test('canvas view: muted loop only over playing fullscreen audio; app pauses are not a conflict', function () {
  var r = rig();
  r.view.setVisible(true);
  eq(r.box.kids.length, 0);
  return r.start().then(function () {
    var v = r.box.kids[0];
    eq([v.muted, v.loop, v.src, r.box.kids.length], [true, true, CLIP, 1]);
    r.player.pause();
    eq([v.paused, r.box.kids.length, r.blocked], [true, 1, 0]);
    r.player.resume();
    return wait().then(function () {
      eq(v.paused, false);
      r.view.setVisible(false);
      eq([r.box.kids.length, v.src, r.audio.paused], [0, '', false]);
    });
  });
});

test('canvas view: the old clip goes before the next song loads; broken video leaves the still cover', function () {
  var r = rig();
  return r.start().then(function () {
    var v = r.box.kids[0];
    var p = r.player.next();
    eq([r.player.state, r.box.kids.length], ['loading', 0]);
    return p.then(wait).then(function () {
      var w = r.box.kids[0];
      ok(w !== v);
      w.fire('error');
      eq(w.src, TALL);
      w.fire('error');
      eq([r.box.kids.length, r.audio.paused, r.blocked], [0, false, 0]);
    });
  });
});

test('canvas view: if the TV pauses the audio, the video goes for good and the music resumes', function () {
  var r = rig();
  return r.start().then(function () {
    r.audio.paused = true; r.audio.fire('pause'); // not asked for by the app
    eq([r.box.kids.length, r.blocked, r.store.get('canvasBlocked'), r.view.enabled()], [0, 1, true, false]);
    r.later.forEach(function (fn) { fn(); });
    return wait().then(function () {
      eq([r.audio.paused, r.player.state, r.box.kids.length], [false, 'playing', 0]);
      r.view.setEnabled(true);
      return wait().then(function () { eq(r.box.kids.length, 1); });
    });
  });
});

test('canvas view: stalled audio drops the video, twice switches covers off; off setting asks nothing', function () {
  var r = rig();
  return r.start().then(function () {
    r.audio.currentTime = 1; r.tick(1); r.tick(4);
    eq([r.box.kids.length, r.blocked], [0, 0]);
    return r.player.next().then(wait);
  }).then(function () {
    r.tick(8);
    eq([r.box.kids.length, r.blocked, r.view.enabled()], [0, 1, false]);
    var off = rig();
    off.view.setEnabled(false);
    return off.start().then(function () { eq([off.asked, off.box.kids.length], [0, 0]); });
  });
});

// ---- Swedish ---------------------------------------------------------------------

/** Every text the sources hand to BC.t, directly or as an error message, plus the page's own. */
function texts() {
  var out = {}, add = function (re, from) {
    var m; while ((m = re.exec(from))) { out[m[1].replace(/\\(.)/g, '$1')] = true; }
  };
  ['app', 'library', 'remote', 'player', 'ytm', 'google', 'api'].forEach(function (f) {
    var js = readFile('app/js/' + f + '.js').replace(/^ *(\/\/|\*|\/\*).*$/gm, '');
    add(/BC\.t\('((?:[^'\\]|\\.)*)'/g, js);
    add(/(?:fail|ApiError)\((?:\d+, )?'\w+', '((?:[^'\\]|\\.)*)'/g, js);
    add(/code: '\w+', message: '((?:[^'\\]|\\.)*)' \}\)/g, js);
    add(/(?:\|\||REFUSED =) '([A-Z](?:[^'\\]|\\.)*)'/g, js);
  });
  var page = readFile('app/index.html').replace(/<!--[^]*?-->|<title>.*<\/title>/g, '');
  add(/>\s*([A-Z0-9][^<>]*?)\s*</g, page);
  add(/(?:placeholder|title)="([^"]+)"/g, page);
  return Object.keys(out);
}
var readFile = typeof readFile === 'function' ? readFile : read;

test('swedish: every text on screen has a translation, with the same blanks', function () {
  var same = ['BitChord', 'YouTube Music', '0:00', '192.168.1.20:8765', 'Samsung TV'];
  var all = texts(), sv = BC.SV;
  ok(all.length > 200, all.length);
  eq(all.filter(function (s) { return !sv.hasOwnProperty(s) && same.indexOf(s) < 0; }), []);
  Object.keys(sv).forEach(function (en) {
    eq((sv[en].match(/\{\d\}/g) || []).sort(), (en.match(/\{\d\}/g) || []).sort(), en);
    ok(!/[\u00c3\ufffd]|a\u030a|[ao]\u0308/.test(sv[en]), 'broken letters: ' + en);
  });
  eq(['åäöÅÄÖ'.length, sv['Shuffle off']], [6, 'Blanda av']);
});

test('swedish: follows the language of the TV, everything else is English', function () {
  var as = function (lang) {
    var root = { navigator: lang && { language: lang }, BC: {} };
    new Function(readFile('app/js/i18n.js').replace(/\(this\);\s*$/, '(arguments[0]);')).call(null, root);
    return root.BC;
  };
  var sv = as('sv-SE');
  eq([sv.lang, sv.t('Queue'), sv.t('Added {0}', '$& Å'), sv.t('unknown')], ['sv', 'Kö', 'Lade till $& Å', 'unknown']);
  eq([sv.plural(1, 'song'), sv.plural(2, 'song'), sv.plural(0, 'song'), sv.plural(1, 'album'), sv.plural(3, 'album')], ['1 låt', '2 låtar', '0 låtar', '1 album', '3 album']);
  ['en-US', 'de-DE', 'svx', undefined].forEach(function (l) { eq([as(l).lang, as(l).t('Queue'), as(l).plural(2, 'song')], ['en', 'Queue', '2 songs']); });
});

runAll();
