/* BitChord TV logic tests. Run with tests/run-tests.sh (JavaScriptCore). */
var C = JSON.parse(readFile('tests/fixtures/contract.json'));
var BC = this.BC;

function track(id, extra) {
  var t = JSON.parse(JSON.stringify(C.track));
  t.id = id; t.title = 'Song ' + id;
  for (var k in (extra || {})) { t[k] = extra[k]; }
  return t;
}
function tracks(n) { var out = []; for (var i = 0; i < n; i++) { out.push(track('t' + i)); } return out; }
function ids(list) { return list.map(function (t) { return t.id; }); }
function seeded(seed) { return function () { seed = (seed * 16807) % 2147483647; return (seed - 1) / 2147483646; }; }

// ---------------------------------------------------------------- keys
test('keys: Samsung remote codes map to actions', function () {
  var k = new BC.Keys();
  eq(k.action({ keyCode: 10009 }), 'back');
  eq(k.action({ keyCode: 13 }), 'enter');
  eq(k.action({ keyCode: 37 }), 'left');
  eq(k.action({ keyCode: 10252 }), 'playpause');
  eq(k.action({ keyCode: 415 }), 'play');
  eq(k.action({ keyCode: 19 }), 'pause');
  eq(k.action({ keyCode: 413 }), 'stop');
  eq(k.action({ keyCode: 10233 }), 'next');
  eq(k.action({ keyCode: 10232 }), 'previous');
  eq(k.action({ keyCode: 417 }), 'forward');
  eq(k.action({ keyCode: 412 }), 'rewind');
  eq(k.action({ keyCode: 65376 }), 'imeDone');
  eq(k.action({ keyCode: 403 }), 'red');
  eq(k.action({ keyCode: 999 }), null);
  eq(k.action({ key: 'MediaTrackNext' }), 'next');
});

test('keys: register uses tizen.tvinputdevice and learns device codes', function () {
  var registered = null;
  var fakeTizen = { tvinputdevice: {
    getKey: function (name) { return name === 'MediaPlayPause' ? { name: name, code: 7777 } : null; },
    registerKeyBatch: function (list) { registered = list; }
  } };
  var k = new BC.Keys();
  var out = k.register(fakeTizen);
  eq(registered, BC.Keys.REGISTERED);
  eq(out.length, BC.Keys.REGISTERED.length);
  eq(k.action({ keyCode: 7777 }), 'playpause');
});

test('keys: register falls back to one-by-one and survives missing keys', function () {
  var got = [];
  var fakeTizen = { tvinputdevice: {
    registerKeyBatch: function () { throw new Error('unsupported'); },
    registerKey: function (n) { if (n === 'ColorF3Blue') { throw new Error('no key'); } got.push(n); }
  } };
  var out = new BC.Keys().register(fakeTizen);
  eq(out.length, BC.Keys.REGISTERED.length - 1);
  ok(out.indexOf('MediaPlayPause') >= 0);
  eq(new BC.Keys().register(undefined), []);
});

// ---------------------------------------------------------------- queue
test('queue: sequential play, end of queue and repeat all/one', function () {
  var q = new BC.Queue();
  q.setTracks(tracks(3), 1);
  eq(q.current().id, 't1');
  eq(q.next(true).id, 't2');
  eq(q.next(true), null, 'repeat off stops at the end');
  eq(q.current().id, 't2');
  q.cycleRepeat();
  eq(q.repeat, 'all');
  eq(q.next(true).id, 't0');
  q.cycleRepeat();
  eq(q.repeat, 'one');
  eq(q.next(true).id, 't0', 'repeat one replays on auto-advance');
  eq(q.next(false).id, 't1', 'manual next still advances with repeat one');
  q.cycleRepeat();
  eq(q.repeat, 'off');
});

test('queue: previous restarts after 3 seconds, otherwise goes back', function () {
  var q = new BC.Queue();
  q.setTracks(tracks(3), 2);
  eq(q.previous(10), 'restart');
  eq(q.previous(1).id, 't1');
  eq(q.previous(0).id, 't0');
  eq(q.previous(0), 'restart', 'first track with repeat off restarts');
});

test('queue: shuffle keeps current first and restores order', function () {
  var q = new BC.Queue(seeded(42));
  var list = tracks(8);
  q.setTracks(list, 3);
  q.setShuffle(true);
  eq(q.current().id, 't3');
  eq(q.items.length, 8);
  eq(ids(q.items).slice().sort(), ids(list).slice().sort(), 'same tracks');
  q.next(false);
  var cur = q.current().id;
  q.setShuffle(false);
  eq(ids(q.items), ids(list));
  eq(q.current().id, cur, 'current track survives unshuffle');
});

test('queue: shuffled start from setTracks picks the chosen track or random', function () {
  var q = new BC.Queue(seeded(7));
  q.setTracks(tracks(5), 4, true);
  eq(q.current().id, 't4');
  eq(q.index, 0);
  q.setTracks(tracks(5), undefined, true);
  ok(q.current() !== null);
  eq(q.items.length, 5);
});

test('queue: play next, append, remove, move', function () {
  var q = new BC.Queue();
  q.setTracks(tracks(3), 0);
  q.playNext(track('x'));
  eq(ids(q.items), ['t0', 'x', 't1', 't2']);
  q.append([track('y'), track('z')]);
  eq(ids(q.upcoming()), ['x', 't1', 't2', 'y', 'z']);
  q.jump(2);
  q.remove(0);
  eq(q.current().id, 't1', 'removing before current keeps current');
  q.move(q.index, 0);
  eq(q.index, 0);
  eq(q.current().id, 't1');
  q.remove(q.items.length - 1);
  q.jump(q.items.length - 1);
  q.remove(q.index);
  eq(q.index, q.items.length - 1, 'removing the last current clamps');
  ok(!q.remove(99));
});

test('queue: moving keeps the playing row when a song is queued twice', function () {
  var q = new BC.Queue();
  var same = track('s');
  q.setTracks([track('a'), same, track('b'), same], 3);
  q.move(0, 2);
  eq(q.index, 3, 'a row moved past others leaves the current one in place');
  q.move(3, 0);
  eq(q.index, 0, 'the current row follows its own move');
  q.move(2, 0);
  eq(q.index, 1, 'a row moved in front shifts the current one down');
});

test('queue: append to an empty queue selects the first track', function () {
  var q = new BC.Queue();
  eq(q.current(), null);
  q.append(track('a'));
  eq(q.current().id, 'a');
});

// ---------------------------------------------------------------- focus geometry
function rect(x, y, w, h) { return { left: x, top: y, width: w, height: h }; }

test('focus: arrows pick the nearest aligned neighbour', function () {
  var grid = [];
  for (var r = 0; r < 3; r++) { for (var c = 0; c < 4; c++) { grid.push({ id: r + '' + c, rect: rect(c * 300, r * 300, 260, 260) }); } }
  var from = rect(300, 300, 260, 260); // row 1, col 1
  var others = grid.filter(function (g) { return g.id !== '11'; });
  eq(BC.findNext(from, others, 'right').id, '12');
  eq(BC.findNext(from, others, 'left').id, '10');
  eq(BC.findNext(from, others, 'up').id, '01');
  eq(BC.findNext(from, others, 'down').id, '21');
  eq(BC.findNext(rect(900, 0, 260, 260), grid.filter(function (g) { return g.id !== '03'; }), 'right'), null);
});

test('focus: moving left from content reaches the rail; overlap beats distance', function () {
  var rail = [{ id: 'home', rect: rect(40, 100, 220, 70) }, { id: 'search', rect: rect(40, 180, 220, 70) }, { id: 'albums', rect: rect(40, 260, 220, 70) }];
  var card = rect(400, 150, 260, 140); // centre y=220, nearest to "search" (215)
  eq(BC.findNext(card, rail, 'left').id, 'search');
  eq(BC.findNext(rect(400, 250, 260, 140), rail, 'left').id, 'albums');
  var near = { id: 'near-diag', rect: rect(700, 600, 100, 100) };
  var aligned = { id: 'aligned-far', rect: rect(1400, 200, 200, 200) };
  eq(BC.findNext(card, [near, aligned], 'right').id, 'aligned-far');
});

test('focus: bottom bar is reachable from a list row and back', function () {
  var rows = [{ id: 'row', rect: rect(364, 800, 1400, 88) }];
  var bar = [{ id: 'track', rect: rect(40, 960, 520, 112) }, { id: 'toggle', rect: rect(800, 970, 76, 76) }];
  eq(BC.findNext(rect(364, 800, 1400, 88), bar, 'down').id, 'toggle');
  eq(BC.findNext(rect(800, 970, 76, 76), rows, 'up').id, 'row');
});

// ---------------------------------------------------------------- api
test('api: host normalisation accepts LAN addresses only', function () {
  var n = BC.Api.normalizeHost;
  eq(n('192.168.1.20'), 'http://192.168.1.20:8765');
  eq(n(' 192.168.1.20:9000 '), 'http://192.168.1.20:9000');
  eq(n('http://10.0.0.5:8765/'), 'http://10.0.0.5:8765');
  eq(n('172.16.4.2'), 'http://172.16.4.2:8765');
  eq(n('my-mac.local'), 'http://my-mac.local:8765');
  eq(n('[fd00::12]:8765'), 'http://[fd00::12]:8765');
  eq(n('8.8.8.8'), null, 'public IP');
  eq(n('172.32.0.1'), null, 'outside 172.16/12');
  eq(n('example.com'), null, 'public DNS name');
  eq(n('https://192.168.1.2'), null, 'other scheme');
  eq(n('192.168.1.2/../etc'), null, 'path');
  eq(n('user@192.168.1.2'), null, 'userinfo');
  eq(n('192.168.1.2:70000'), null, 'port range');
  eq(n('999.1.1.1'), null);
  eq(n(''), null);
});

test('api: pairing posts the PIN and stores the token', function () {
  var srv = new FakeServer({
    'POST /api/pair': function (p, h, body) {
      if (body.pin !== '123456') { return { status: 403, json: { error: 'pairing_wrong', message: 'wrong' } }; }
      return { json: C.pair };
    }
  });
  var api = new BC.Api({ base: 'http://192.168.1.20:8765', transport: srv.transport() });
  return api.pair('12 34 56', 'Living room').then(function (res) {
    eq(api.token, 'tok_abc');
    eq(res.clientId, C.pair.clientId);
    eq(srv.log[0].headers['Content-Type'], 'application/json');
    eq(JSON.parse(srv.log[0].body), { pin: '123456', device: 'Living room' });
    ok(!srv.log[0].headers.Authorization, 'no token before pairing');
    return api.pair('000000').then(function () { fail('should reject'); }, function (err) {
      eq(err.status, 403); eq(err.code, 'pairing_wrong');
    });
  });
});

test('api: PIN must have six digits before any request', function () {
  var srv = new FakeServer({});
  var api = new BC.Api({ base: 'http://192.168.1.20:8765', transport: srv.transport() });
  return api.pair('12a').then(function () { fail('should reject'); }, function (err) {
    eq(err.code, 'pin_format'); eq(srv.log.length, 0);
  });
});

test('api: authorised requests send the bearer token and query strings', function () {
  var srv = new FakeServer({ 'GET /api/albums': { json: C.page }, 'GET /api/search': { json: C.search } });
  var api = new BC.Api({ base: 'http://10.0.0.2:8765', token: 'tok', transport: srv.transport() });
  return api.albums({ sort: 'recent', limit: 20 }).then(function () {
    eq(srv.log[0].url, 'http://10.0.0.2:8765/api/albums?sort=recent&limit=20');
    eq(srv.log[0].headers.Authorization, 'Bearer tok');
    return api.search('a&b c');
  }).then(function () {
    eq(srv.log[1].url, 'http://10.0.0.2:8765/api/search?q=a%26b%20c');
  });
});

test('api: 401 triggers the unpaired callback', function () {
  var called = 0;
  var srv = new FakeServer({ 'GET /api/library': { status: 401, json: C.error } });
  var api = new BC.Api({ base: 'http://10.0.0.2:8765', token: 'old', transport: srv.transport(), onUnauthorized: function () { called++; } });
  return api.library().then(function () { fail('should reject'); }, function (err) {
    eq(err.status, 401); eq(err.code, 'unpaired'); eq(called, 1);
  });
});

test('api: playback source becomes an absolute signed stream URL', function () {
  var srv = new FakeServer({ 'GET /api/tracks/t1/source': { json: C.source } });
  var api = new BC.Api({ base: 'http://10.0.0.2:8765', token: 'tok', transport: srv.transport() });
  return api.source('t1').then(function (src) {
    eq(src.url, 'http://10.0.0.2:8765' + C.source.url);
    eq(src.mime, 'audio/mpeg');
  });
});

test('api: sources and media paths outside /media are refused', function () {
  var bad = JSON.parse(JSON.stringify(C.source));
  bad.url = 'http://evil.example/x.mp3';
  var srv = new FakeServer({ 'GET /api/tracks/t1/source': { json: bad } });
  var api = new BC.Api({ base: 'http://10.0.0.2:8765', token: 'tok', transport: srv.transport() });
  eq(api.media('/media/art/a1?s=1'), 'http://10.0.0.2:8765/media/art/a1?s=1');
  eq(api.media('//evil.example/a'), null);
  eq(api.media('javascript:alert(1)'), null);
  eq(api.media(null), null);
  return api.source('t1').then(function () { fail('should reject'); }, function (err) { eq(err.code, 'bad_source'); });
});

test('api: track ids are path-encoded', function () {
  var srv = new FakeServer({});
  var api = new BC.Api({ base: 'http://10.0.0.2:8765', token: 'tok', transport: srv.transport() });
  return api.album('../../etc').then(null, function () {
    eq(srv.log[0].url, 'http://10.0.0.2:8765/api/albums/..%2F..%2Fetc');
  });
});

// ---------------------------------------------------------------- player
function playerWith(list, opts) {
  opts = opts || {};
  var counter = 0;
  var routes = {};
  list.forEach(function (t) {
    routes['GET /api/tracks/' + t.id + '/source'] = function () {
      counter++;
      if (opts.fail && opts.fail[t.id]) { return { status: 404, json: { error: 'not_found', message: 'Track not found.' } }; }
      var s = JSON.parse(JSON.stringify(C.source));
      s.id = t.id; s.url = '/media/stream/' + t.id + '?e=' + counter + '&c=c&s=sig'; s.mime = t.mime;
      return { json: s };
    };
  });
  var srv = new FakeServer(routes);
  var api = new BC.Api({ base: 'http://10.0.0.2:8765', token: 'tok', transport: srv.transport() });
  var audio = new FakeAudio(opts.supported);
  return { player: new BC.Player(audio, api, new BC.Queue()), audio: audio, srv: srv };
}

test('player: plays a list from the chosen index with a signed source', function () {
  var list = tracks(3);
  var h = playerWith(list);
  return h.player.playList(list, 1).then(function () {
    drainMicrotasks();
    eq(h.audio.src.indexOf('http://10.0.0.2:8765/media/stream/t1?'), 0);
    eq(h.player.state, 'playing');
    ok(!h.audio.paused);
    eq(h.srv.log[0].headers.Authorization, 'Bearer tok');
  });
});

test('player: ended advances, repeat one replays, end of queue goes idle', function () {
  var list = tracks(2);
  var h = playerWith(list);
  return h.player.playList(list, 0).then(function () {
    return h.player._ended();
  }).then(function () {
    eq(h.player.current().id, 't1');
    ok(h.audio.src.indexOf('/media/stream/t1') > 0);
    h.player.queue.repeat = 'one';
    h.audio.currentTime = 100;
    return h.player._ended();
  }).then(function () {
    eq(h.player.current().id, 't1');
    eq(h.audio.currentTime, 0);
    h.player.queue.repeat = 'off';
    return h.player._ended();
  }).then(function () {
    eq(h.player.state, 'idle');
  });
});

test('player: unplayable formats and missing tracks are skipped', function () {
  var list = [track('a', { mime: 'audio/ogg; codecs=opus' }), track('b'), track('c')];
  var h = playerWith(list, { supported: ['audio/mpeg'], fail: { b: true } });
  return h.player.playList(list, 0).then(function () {
    drainMicrotasks();
    eq(h.player.current().id, 'c');
    eq(h.player.state, 'playing');
  });
});

test('player: an expired stream URL is refreshed once, then skipped', function () {
  var list = tracks(2);
  var h = playerWith(list);
  return h.player.playList(list, 0).then(function () {
    var first = h.audio.src;
    h.audio.currentTime = 42;
    return h.player._mediaError().then(function () {
      ok(h.audio.src !== first, 'new signed URL');
      eq(h.player.current().id, 't0');
      eq(h.audio.currentTime, 42, 'resumes where it was');
      return h.player._mediaError();
    });
  }).then(function () {
    eq(h.player.current().id, 't1');
  });
});

test('player: previous restarts late in a track; toggle pauses and resumes', function () {
  var list = tracks(2);
  var h = playerWith(list);
  return h.player.playList(list, 1).then(function () {
    drainMicrotasks();
    h.audio.currentTime = 30;
    h.audio.duration = 200;
    return h.player.previous();
  }).then(function () {
    eq(h.player.current().id, 't1');
    eq(h.audio.currentTime, 0);
    h.player.toggle();
    eq(h.player.state, 'paused');
    ok(h.audio.paused);
    return h.player.resume();
  }).then(function () {
    drainMicrotasks();
    eq(h.player.state, 'playing');
    h.player.skipBy(500);
    eq(h.audio.currentTime, 199.5, 'seek clamps before the end');
    h.player.skipBy(-1000);
    eq(h.audio.currentTime, 0);
  });
});

test('player: a newer selection wins over a slow earlier load', function () {
  var list = tracks(3);
  var h = playerWith(list);
  var p1 = h.player.playList(list, 0);
  var p2 = h.player.playAt(2);
  return Promise.all([p1, p2]).then(function () {
    ok(h.audio.src.indexOf('/media/stream/t2') > 0);
    eq(h.player.current().id, 't2');
  });
});

test('player: Play/Pause while a track loads decides for that track', function () {
  var list = tracks(2);
  var h = playerWith(list);
  var loading = h.player.playList(list, 0);
  eq(h.player.state, 'loading');
  h.player.toggle();
  return loading.then(function () {
    drainMicrotasks();
    eq(h.player.state, 'paused', 'paused before the URL arrived stays paused');
    ok(h.audio.paused);
  });
});

test('player: clear stops and empties the queue', function () {
  var list = tracks(2);
  var h = playerWith(list);
  return h.player.playList(list, 0).then(function () {
    h.player.clear();
    eq(h.player.current(), null);
    eq(h.audio.src, '');
    eq(h.player.state, 'idle');
  });
});

// ---------------------------------------------------------------- util
test('util: time formatting, escaping, settings storage', function () {
  eq(BC.formatTime(0), '0:00');
  eq(BC.formatTime(61.9), '1:01');
  eq(BC.formatTime(3725), '1:02:05');
  eq(BC.formatTotal(3900), '1 hr 5 min');
  eq(BC.escape('<img src=x onerror="a">&\''), '&lt;img src=x onerror=&quot;a&quot;&gt;&amp;&#39;');
  var store = { data: {}, getItem: function (k) { return this.data[k] || null; }, setItem: function (k, v) { this.data[k] = v; } };
  var s = new BC.Settings(store);
  s.set('host', 'http://10.0.0.2:8765');
  s.set('token', 'x');
  s.set('token', null);
  var again = new BC.Settings(store);
  eq(again.get('host'), 'http://10.0.0.2:8765');
  eq(again.get('token', 'none'), 'none');
  store.data[s.key] = '{broken';
  eq(new BC.Settings(store).get('host', 'fallback'), 'fallback');
});

// ---------------------------------------------------------------- YouTube

function ytSetup(routes) {
  var data = {};
  var store = new BC.Settings({ getItem: function () { return null; }, setItem: function (k, v) { data[k] = v; } });
  var log = [];
  var yt = new BC.YouTube({ store: store, now: function () { return 1000; }, transport: function (method, url, headers, body) {
    log.push({ method: method, url: url, headers: headers, body: body });
    var key = Object.keys(routes).filter(function (k) { return url.indexOf(k) >= 0; })[0];
    var r = key ? routes[key] : { status: 404, json: {} };
    if (typeof r === 'function') { r = r(headers, body ? JSON.parse(body) : null); }
    return Promise.resolve({ status: r.status || 200, body: r.text !== undefined ? r.text : JSON.stringify(r.json) });
  } });
  return { yt: yt, store: store, log: log };
}

var YT_PAGES = {
  '/s/tv.js': { text: 'x={clientId:"123-abc.apps.googleusercontent.com",Xy:"shh"}' },
  'youtube.com/tv': { text: '<script id="base-js" src="/s/tv.js" nonce="n"></script>' }
};
function withPages(extra) { var o = {}, k; for (k in extra) { o[k] = extra[k]; } for (k in YT_PAGES) { o[k] = YT_PAGES[k]; } return o; }

test('youtube: tiles become songs and playlists, context menus are ignored', function () {
  var song = { tileRenderer: {
    header: { tileHeaderRenderer: { thumbnail: { thumbnails: [{ url: '//i.ytimg.com/a.jpg' }] },
      thumbnailOverlays: [{ thumbnailOverlayTimeStatusRenderer: { text: { simpleText: '4:03' } } }] } },
    metadata: { tileMetadataRenderer: { title: { simpleText: 'Song' }, lines: [{ lineRenderer: { items: [{ lineItemRenderer: { text: { runs: [{ text: 'Artist' }] } } }] } }] } },
    onSelectCommand: { watchEndpoint: { videoId: 'v1', playlistId: 'RDv1' } } } };
  var list = { tileRenderer: { metadata: { tileMetadataRenderer: { title: { simpleText: 'Mix' } } },
    onSelectCommand: { browseEndpoint: { browseId: 'VLPL9' } },
    onLongPressCommand: { watchEndpoint: { videoId: 'not-this' } } } };
  var items = BC.YouTube.parseTiles([song, list, { tileRenderer: {} }]);
  eq(items.length, 2);
  eq([items[0].kind, items[0].id, items[0].title, items[0].artist, items[0].duration, items[0].artUrl], ['song', 'v1', 'Song', 'Artist', 243, 'https://i.ytimg.com/a.jpg']);
  eq([items[1].kind, items[1].id], ['playlist', 'PL9']);
});

test('youtube: song search rows', function () {
  var col = function (t) { return { musicResponsiveListItemFlexColumnRenderer: { text: { runs: [{ text: t }] } } }; };
  var tracks = BC.YouTube.parseSearch({ a: [{ musicResponsiveListItemRenderer: {
    overlay: { watchEndpoint: { videoId: 'v2' } }, flexColumns: [col('Title'), col('Song • Band • Album • 3:05')] } }] });
  eq([tracks[0].id, tracks[0].title, tracks[0].artist, tracks[0].duration], ['v2', 'Title', 'Band', 185]);
});

test('youtube: device code sign-in keeps the tokens, sign out forgets and revokes them', function () {
  var polls = 0;
  var s = ytSetup(withPages({
    '/device/code': { json: { device_code: 'd', user_code: 'ABC-DEF', verification_url: 'https://www.google.com/device', interval: 5 } },
    '/o/oauth2/token': function () { polls++; return polls === 1 ? { status: 428, json: { error: 'authorization_pending' } } : { json: { access_token: 'a1', refresh_token: 'r1', expires_in: 3600 } }; },
    '/revoke': { json: {} }
  }));
  var login;
  return s.yt.startLogin().then(function (l) {
    login = l;
    eq([l.code, l.url], ['ABC-DEF', 'www.google.com/device']);
    return s.yt.poll(login);
  }).then(function (state) {
    eq(state, 'pending'); ok(!s.yt.signedIn());
    return s.yt.poll(login);
  }).then(function (state) {
    eq(state, 'ok'); ok(s.yt.signedIn());
    return s.yt.signOut();
  }).then(function () {
    ok(!s.yt.signedIn());
    ok(s.log[s.log.length - 1].url.indexOf('/revoke?token=r1') > 0);
  });
});

test('youtube: an expired token is refreshed; a revoked one signs out', function () {
  var revoked = false, told = 0;
  var s = ytSetup(withPages({
    '/o/oauth2/token': function () { return revoked ? { status: 400, json: { error: 'invalid_grant' } } : { json: { access_token: 'fresh', expires_in: 3600 } }; },
    '/youtubei/v1/browse': function (h) { eq(h.Authorization, 'Bearer fresh'); return { json: {} }; }
  }));
  s.yt.onSignedOut = function () { told++; };
  s.store.set('youtube', { access: 'old', refresh: 'r', expires: 0 });
  return s.yt.home().then(function () {
    eq(s.store.get('youtube').refresh, 'r');
    revoked = true;
    s.store.set('youtube', { access: 'old', refresh: 'r', expires: 0 });
    return s.yt.home().then(function () { fail('should reject'); }, function (err) {
      eq(err.code, 'yt_signed_out'); eq(told, 1); ok(!s.yt.signedIn());
    });
  });
});

test('youtube: streams are AAC first, never carry the token, and must be googlevideo', function () {
  var formats = [{ itag: 251, url: 'https://r1.googlevideo.com/o', mimeType: 'audio/webm; codecs="opus"' }, { itag: 140, url: 'https://r1.googlevideo.com/a', mimeType: 'audio/mp4; codecs="mp4a"' }];
  var s = ytSetup({
    '/youtubei/v1/search': { json: { responseContext: { visitorData: 'vis' } } },
    '/youtubei/v1/player': function (h, body) {
      ok(!h.Authorization); eq(body.context.client.clientName, 'VISIONOS'); eq(body.context.client.visitorData, 'vis');
      return { json: { playabilityStatus: { status: 'OK' }, streamingData: { adaptiveFormats: formats } } };
    }
  });
  s.store.set('youtube', { access: 'secret', refresh: 'r', expires: 999999999 });
  return s.yt.source('v1').then(function (src) {
    eq([src.url, src.mime], ['https://r1.googlevideo.com/a', 'audio/mp4']);
    formats = [{ itag: 140, url: 'https://evil.example/a', mimeType: 'audio/mp4' }];
    return s.yt.source('v1').then(function () { fail('should reject'); }, function (err) { eq(err.code, 'yt_unplayable'); });
  });
});

test('youtube: artwork only from Google image hosts', function () {
  var yt = ytSetup({}).yt;
  ok(yt.media('https://lh3.googleusercontent.com/x'));
  eq(yt.media('https://example.com/x.jpg'), null);
});

test('youtube: a refused direct call goes through the TV relay, and stays there', function () {
  var started = 0;
  var s = ytSetup({
    '127.0.0.1:8769/ping': { json: { ok: true } },
    '127.0.0.1:8769/yt': { json: { contents: {} } },
    'https://music.youtube.com/youtubei': { status: 403, json: {} }
  });
  s.yt.startRelay = function () { started++; };
  return s.yt.search('a').then(function () { return s.yt.search('b'); }).then(function () {
    eq(started, 1);
    eq(s.log.map(function (x) { return x.url.indexOf('http://127.0.0.1') === 0; }), [false, true, true, true]);
    ok(s.log[2].url.indexOf(encodeURIComponent('https://music.youtube.com/youtubei/v1/search')) > 0);
  });
});

test('youtube: BitChord playlists copied from the Mac are listed and play without it', function () {
  var s = ytSetup({});
  s.store.set('bitchord', [{ id: 'p', title: 'Mine', tracks: [{ id: 'v', title: 'A', artist: 'B', artUrl: null, duration: 1 }] }]);
  return s.yt.playlists().then(function (res) {
    eq(res.items.map(function (i) { return i.id; }), ['bc:p']);
    return s.yt.playlist('bc:p');
  }).then(function (p) {
    eq([p.title, p.tracks[0].id, s.log.length], ['Mine', 'v', 0]);
  });
});

test('player: a doubled duration still advances once at the known end', function () {
  var list = tracks(3);
  list.forEach(function (t) { t.duration = 100; });
  var h = playerWith(list);
  return h.player.playList(list, 0).then(function () {
    drainMicrotasks();
    h.player.later = function (fn) { fn(); };
    h.audio.duration = 200; h.audio.currentTime = 100; h.audio.fire('timeupdate'); h.audio.fire('timeupdate');
    eq(h.player.current().id, 't1');
  });
});

test('player: one failed start is retried, not skipped, when both error paths report it', function () {
  var list = tracks(2);
  var h = playerWith(list);
  var reject;
  h.audio.playResult = new Promise(function (r, j) { reject = j; });
  h.player.playList(list, 0);
  drainMicrotasks();
  h.audio.playResult = null;
  h.audio.fire('error');
  var err = new Error('x'); err.name = 'NotSupportedError';
  reject(err);
  drainMicrotasks();
  eq([h.player.current().id, h.player.state], ['t0', 'playing']);
});

runAll();
