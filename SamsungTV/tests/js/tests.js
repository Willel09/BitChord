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
  var played = ids(q.items.slice(0, q.index + 1));
  q.setShuffle(false);
  // As in the apps: what has played stays, what is to come returns to list order.
  eq(ids(q.items.slice(0, q.index + 1)), played);
  eq(ids(q.upcoming()), ids(list).filter(function (id) { return played.indexOf(id) < 0; }));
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
    eq(h.audio.currentTime, list[1].duration - 0.5, 'seek clamps before the end of the song, not of the element');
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

// ---------------------------------------------------------------- segmented audio
function box(type, payload) {
  var n = payload.length + 8;
  return [n >>> 24 & 255, n >>> 16 & 255, n >>> 8 & 255, n & 255].concat(type.split('').map(function (ch) { return ch.charCodeAt(0); }), payload);
}
function be32(v) { return [v >>> 24 & 255, v >>> 16 & 255, v >>> 8 & 255, v & 255]; }

test('stream: the segment index gives every segment its time and bytes, and the full length', function () {
  // version 0, track 1, timescale 1000, first offset 0, two segments
  var body = [].concat(be32(0), be32(1), be32(1000), be32(0), be32(0), [0, 0, 0, 2],
    be32(500), be32(9980), be32(0), be32(700), be32(5020), be32(0));
  var bytes = box('sidx', body);
  var list = BC.Stream.parseSidx(bytes, 723);
  var first = 723 + bytes.length;
  eq(list, [{ start: 0, end: 9.98, from: first, to: first + 499 }, { start: 9.98, end: 15, from: first + 500, to: first + 1199 }]);
  eq(BC.Stream.parseSidx([0, 0, 0, 1, 1, 1, 1, 1], 0), null);
});

test('player: the song\'s own length wins over whatever the TV\'s element says', function () {
  var list = tracks(2);
  list[0].duration = 248;
  var h = playerWith(list);
  return h.player.playList(list, 0).then(function () {
    drainMicrotasks();
    [10, 20, 40, Infinity, NaN, 0, 497].forEach(function (said) { // ten seconds, growing, unknown, doubled
      h.audio.duration = said;
      h.audio.fire('durationchange');
      h.audio.currentTime = 60;
      h.audio.fire('timeupdate');
      eq(h.player.duration(), 248, 'element says ' + said);
    });
    eq(h.player.current().id, 't0', 'passing a bogus length must not move on');
    eq(h.player.state, 'playing');
    h.player.seek(200);
    eq(h.audio.currentTime, 200);
    h.player.seek(900);
    eq(h.audio.currentTime, 247.5);
    h.audio.currentTime = 248;
    h.audio.fire('ended');
    drainMicrotasks();
    eq(h.player.current().id, 't1');
  });
});

test('player: without metadata only a finite, settled length is shown', function () {
  var list = tracks(1);
  list[0].duration = 0;
  var h = playerWith(list);
  return h.player.playList(list, 0).then(function () {
    drainMicrotasks();
    [Infinity, NaN].forEach(function (said) { h.audio.duration = said; eq(h.player.duration(), 0); });
    h.audio.duration = 10;
    h.audio.fire('durationchange');
    eq(h.player.duration(), 10);
    h.audio.currentTime = 30; // played past it, so it was not the length
    eq(h.player.duration(), 0);
    h.audio.duration = 40;
    h.audio.fire('durationchange');
    eq(h.player.duration(), 0, 'still growing');
  });
});

test('player: a playhead that stops at the true end without "ended" moves on, once', function () {
  var list = tracks(2);
  list[0].duration = 100;
  var h = playerWith(list);
  var later = [];
  h.player.later = function (fn) { later.push(fn); };
  return h.player.playList(list, 0).then(function () {
    drainMicrotasks();
    h.audio.currentTime = 99.8;
    h.audio.fire('timeupdate');
    h.audio.fire('timeupdate');
    eq(later.length, 1);
    later[0]();
    drainMicrotasks();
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

// ---------------------------------------------------------------- network failures
/** A player whose network, song addresses and timers the test decides on. */
function shaky(list) {
  var net = { up: true, status: 0, asked: [] }, later = [];
  var api = { source: function (id) {
    net.asked.push(id);
    if (!net.up) { return Promise.reject(new BC.Api.ApiError(0, 'network', 'No connection.')); }
    if (net.status) { return Promise.reject(new BC.Api.ApiError(net.status, 'yt_http', 'refused')); }
    return Promise.resolve({ url: 'http://x/' + id + '?' + net.asked.length, mime: 'audio/mpeg' });
  } };
  var audio = new FakeAudio();
  var p = new BC.Player(audio, api, new BC.Queue());
  p.later = function (fn, ms) { later.push({ fn: fn, ms: ms }); };
  return { p: p, audio: audio, net: net, later: later, tick: function () { later.shift().fn(); drainMicrotasks(); },
    play: function (at) { p.playList(list, at || 0); drainMicrotasks(); } };
}

test('network: the song stays, waits longer each time and carries on from the same second', function () {
  var h = shaky(tracks(6));
  h.play(1);
  h.audio.currentTime = 42;
  h.net.up = false;
  h.p._mediaError();
  drainMicrotasks();
  eq([h.p.current().id, h.p.state, h.p.waiting, h.p.position()], ['t1', 'loading', true, 42]);
  var waits = [];
  for (var i = 0; i < 7; i++) { waits.push(h.later[0].ms); h.tick(); }
  eq(waits, [2000, 4000, 8000, 15000, 30000, 30000, 30000]);
  eq(h.p.current().id, 't1', 'never skips');
  h.net.up = true;
  h.p.retryNow();
  eq([h.p.state, h.p.error], ['loading', 'No connection. Trying again…'], 'says so until it plays');
  drainMicrotasks();
  eq(h.p.error, null);
  eq([h.p.current().id, h.p.state, h.audio.currentTime, h.p.startAt], ['t1', 'playing', 42, 0]);
});

test('network: a song that cannot be fetched starts at 0:00, not where the last one was', function () {
  var h = shaky(tracks(3));
  h.play(0);
  h.audio.currentTime = 90;
  h.net.up = false;
  h.p.next();
  drainMicrotasks();
  eq([h.p.current().id, h.p.waiting, h.p.position()], ['t1', true, 0]);
  h.net.up = true;
  h.p.retryNow();
  drainMicrotasks();
  eq([h.p.current().id, h.p.state, h.audio.currentTime], ['t1', 'playing', 0]);
  eq(h.net.asked.length, 3);
  h.tick(); // the old timer finds its song already playing
  eq(h.net.asked.length, 3);
});

test('network: pause while waiting stops the tries, Play resumes at the same second', function () {
  var h = shaky(tracks(2));
  h.play(0);
  h.audio.currentTime = 30;
  h.net.up = false;
  h.p._mediaError();
  drainMicrotasks();
  h.p.toggle();
  eq([h.p.state, h.p.position()], ['paused', 30]);
  h.net.up = true;
  h.tick();
  eq([h.p.state, h.net.asked.length], ['paused', 2]);
  h.p.seek(50);
  h.p.resume();
  drainMicrotasks();
  eq([h.p.state, h.audio.currentTime], ['playing', 50]);
});

test('network: a broken song is still skipped, and a server that only says "not now" after five tries', function () {
  var h = shaky(tracks(3));
  h.net.status = 404;
  h.play(0);
  eq(h.net.asked, ['t0', 't1', 't2']);
  h = shaky(tracks(3));
  h.net.status = 500;
  h.play(0);
  for (var i = 0; i < 4; i++) { h.tick(); }
  eq(h.p.current().id, 't0');
  h.tick();
  eq(h.p.current().id, 't1');
  h = shaky(tracks(3));
  h.net.status = 502; // the relay cannot reach YouTube
  h.play(0);
  for (i = 0; i < 9; i++) { h.tick(); }
  eq(h.p.current().id, 't0');
});

test('player: pause during loading holds even when that song turns out broken', function () {
  var h = shaky(tracks(3));
  h.net.status = 404;
  h.p.playList(tracks(3), 0);
  h.p.pause();
  h.net.status = 0;
  drainMicrotasks();
  eq([h.p.state, h.audio.paused], ['paused', true]);
});

runAll();
