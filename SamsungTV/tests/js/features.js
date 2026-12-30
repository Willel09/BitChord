/* Queue modes and the YouTube Music pages (library.js), without a DOM. */
load('tests/js/harness.js');
load('app/js/util.js');
load('app/js/queue.js');
load('app/js/api.js');
load('app/js/ytm.js');
load('app/js/google.js');
load('app/js/player.js');
load('app/js/library.js');

var setTimeout = function (f) { f(); return 0; }, clearTimeout = function () {};

function seeded(n) { return function () { n = (n * 16807) % 2147483647; return (n - 1) / 2147483646; }; }
function tr(id, artist) { return { id: id, kind: 'song', title: 'T ' + id, artist: artist || 'A', duration: 100 }; }
function many(n, artists) { var out = []; for (var i = 0; i < n; i++) { out.push(tr('t' + i, 'Artist ' + (i % (artists || 5)))); } return out; }
function ids(l) { return l.map(function (t) { return t.id; }); }
function adjacent(l) { var n = 0; for (var i = 1; i < l.length; i++) { if (l[i].artist === l[i - 1].artist) { n++; } } return n; }
function flush() { for (var i = 0; i < 100; i++) { drainMicrotasks(); } }

test('shuffle: artists never back to back when avoidable, always a permutation', function () {
  for (var seed = 1; seed <= 200; seed++) {
    var list = many(30, 5);
    var q = new BC.Queue(seeded(seed));
    q.setTracks(list, 0, true);
    eq(ids(q.items).sort(), ids(list).sort());
    eq(adjacent(q.items), 0, 'seed ' + seed);
  }
});

test('shuffle: one dominant artist still spreads the others', function () {
  var list = many(8, 1).concat([tr('x', 'X'), tr('y', 'Y'), tr('z', 'Z')]);
  var q = new BC.Queue(seeded(3));
  q.setTracks(list, 0, true);
  eq(q.items.length, 11);
  ok(adjacent(q.items) <= 5);
});

test('shuffle: recently heard songs come later', function () {
  var total = 0;
  for (var seed = 1; seed <= 100; seed++) {
    var q = new BC.Queue(seeded(seed));
    q.history = { t1: Date.now() / 1000, t2: Date.now() / 1000 };
    q.setTracks(many(40, 40), 0, true);
    total += ids(q.items).indexOf('t1') + ids(q.items).indexOf('t2');
  }
  ok(total / 200 > 25, 'mean slot ' + total / 200);
});

test('shuffle: 3000 songs stay quick and complete', function () {
  var q = new BC.Queue(seeded(9));
  q.history = { t1: Date.now() / 1000 };
  var t0 = Date.now();
  q.setTracks(many(3000, 300), 0, true);
  eq(q.items.length, 3000);
  print('      3000 songs: ' + (Date.now() - t0) + ' ms');
});

test('shuffle: three states, and no smart state without suggestions', function () {
  var q = new BC.Queue(seeded(1));
  q.setTracks(many(5), 0);
  eq([q.cycleShuffle(), q.cycleShuffle(), q.cycleShuffle()], ['shuffle', 'smart', 'off']);
  eq([q.cycleShuffle(false), q.cycleShuffle(false)], ['shuffle', 'off']);
});

test('smart shuffle: one suggestion per three songs, removed when switched off', function () {
  var q = new BC.Queue(seeded(2));
  q.setTracks(many(10, 10), 0);
  q.setShuffleState('smart');
  var seed = q.suggestionSeed();
  ok(seed);
  eq(q.addSuggestions([tr('s1'), tr('t3'), tr('s2'), tr('s3'), tr('s4')]), 3);
  eq([3, 7, 11].map(function (i) { return q.items[i].suggestion; }), [true, true, true]);
  eq(q.suggestionSeed(), null, 'three are ahead');
  ok(q.keep(3));
  q.setShuffleState('shuffle');
  eq(q.items.length, 11, 'kept one stays, the other two go');
  q.setShuffleState('off');
  eq(q.items.filter(function (t) { return !t.queued; }).map(function (t) { return t.id; }), ids(many(10)));
});

test('queue: hand-queued rows keep their slots through shuffle and unshuffle', function () {
  var list = many(8, 8);
  var q = new BC.Queue(seeded(5));
  q.setTracks(list, 0);
  q.playNext(tr('mine'));
  ok(!list.some(function (t) { return t.queued; }), 'lists on screen are not marked');
  q.setShuffle(true);
  eq(q.items[1].id, 'mine');
  q.setShuffle(false);
  eq(ids(q.items), ['t0', 'mine', 't1', 't2', 't3', 't4', 't5', 't6', 't7']);
});

test('autoplay: fills a short tail to eight, hand-queued songs go ahead of it', function () {
  var q = new BC.Queue();
  q.setTracks(many(2), 0);
  ok(q.autoplaySeed());
  eq(q.appendAutoplay(many(20)), 7);
  eq(q.autoplaySeed(), null);
  q.append(tr('mine'));
  eq(q.items[2].id, 'mine');
  q.removeAutoplay();
  eq(ids(q.items), ['t0', 't1', 'mine']);
  q.cycleRepeat();
  eq(q.autoplaySeed(), null, 'repeat needs no autoplay');
});

// ---- library.js -----------------------------------------------------------

function rig(yt) {
  var queue = new BC.Queue(seeded(4));
  var audio = new FakeAudio();
  var store = { data: {}, get: function (k) { return this.data[k]; }, set: function (k, v) { this.data[k] = v; } };
  var r = { toasts: [], sheets: [], shown: [], reloads: 0, view: null, yt: yt, queue: queue, store: store };
  yt.signedIn = yt.signedIn || function () { return true; };
  yt.source = function () { return Promise.resolve({ url: 'https://x/a', mime: 'audio/mp4' }); };
  yt.radio = yt.radio || function () { return Promise.resolve([]); };
  r.player = new BC.Player(audio, yt, queue);
  r.views = {};
  var el = function () { return { insertAdjacentHTML: function (w, h) { this.html += h; }, html: '' }; };
  r.rows = el();
  r.box = { innerHTML: '' };
  var card = function (x) { return '<card ' + x.id + '>'; };
  r.lib = BC.Library.install({
    views: r.views, youtube: yt, queue: queue, player: r.player, settings: store,
    isYouTube: function () { return true; }, api: function () { return yt; }, view: function () { return r.view; },
    ui: {
      esc: BC.escape, artHtml: function () { return ''; }, albumCard: card, artistCard: card, quickTile: card,
      greeting: function () { return 'Hi'; }, message: function (t) { return '<msg>' + t + '</msg>'; },
      errorText: function (e) { return e.message || String(e); },
      trackRow: function (t, i, list) { return '<row ' + list + ' ' + i + ' ' + t.id + '>'; },
      toast: function (t) { r.toasts.push(t); }, openSheet: function (t, s, a) { r.sheets.push(a); },
      addToQueue: function (l) { queue.append(l); }, show: function (n, p) { r.shown.push([n, p]); },
      reload: function () { r.reloads++; }, play: function (l, i, s) { r.player.playList(l, i, s); },
      byId: function (id) { return id === 'lib-rows' ? r.rows : id === 'search-results' ? r.box : id === 'search-input' ? { addEventListener: function () {} } : null; }, one: function () { return null; }, all: function () { return []; }
    }
  });
  r.open = function (name, params) {
    var out;
    return r.views[name](params).then(function (res) {
      r.view = { name: name, params: params, state: res.state };
      if (res.after) { res.after(); }
      out = res;
      return out;
    });
  };
  r.press = function (attrs) {
    return r.lib.activate({ getAttribute: function (k) { return attrs[k] === undefined ? null : String(attrs[k]); } });
  };
  return r;
}

function pagedYt(total) {
  var all = many(total, 50);
  return {
    page: function () {
      return Promise.resolve({ id: 'VLPL1', title: 'Big', subtitle: '', tracks: all.slice(0, 100), shelves: [], continuation: '100', playlistId: 'PL1', editable: true, saved: null });
    },
    rest: function (token, onPage) {
      var at = +token;
      var step = function () {
        if (at >= total) { return Promise.resolve(); }
        var part = all.slice(at, at + 100);
        at += 100;
        return Promise.resolve().then(function () { return onPage(part) === false ? null : step(); });
      };
      return step();
    }
  };
}

test('library: a playlist loads past 600 songs and the playing queue grows with it', function () {
  var r = rig(pagedYt(1450));
  return r.open('playlist', { id: 'PL1' }).then(function () {
    ok(r.press({ 'data-action': 'play', 'data-list': 'tracks', 'data-index': 2 }));
    flush();
    eq(r.view.state.lists.tracks.length, 1450);
    eq(r.queue.items.length, 1450);
    eq(r.queue.current().id, 't2');
  });
});

test('library: opening the playing playlist again does not queue it twice', function () {
  var r = rig(pagedYt(450));
  return r.open('playlist', { id: 'PL1' }).then(function () {
    r.press({ 'data-action': 'play', 'data-list': 'tracks', 'data-index': 0 });
    flush();
    return r.open('playlist', { id: 'PL1' });
  }).then(function () {
    flush();
    eq(r.queue.items.length, 450);
  });
});

test('library: rows are drawn a screenful at a time and follow the focus', function () {
  var r = rig(pagedYt(450));
  return r.open('playlist', { id: 'PL1' }).then(function (res) {
    flush();
    eq(res.html.match(/<row tracks/g).length, 100);
    r.lib.onFocus({ getAttribute: function (k) { return k === 'data-list' ? 'tracks' : '90'; } });
    eq(r.rows.html.match(/<row tracks/g).length, 100);
    eq(r.view.state.drawn, 200);
  });
});

test('library: like, unlike, add to and remove from a playlist call YouTube Music', function () {
  var log = [];
  var yt = pagedYt(3);
  yt.like = function (id, on) { log.push(['like', id, on]); return Promise.resolve(); };
  yt.library = function () { return Promise.resolve({ items: [{ kind: 'playlist', id: 'LM', title: 'Liked' }, { kind: 'playlist', id: 'PL2', title: 'Two' }] }); };
  yt.addToPlaylist = function (p, v) { log.push(['add', p, v]); return Promise.resolve(); };
  yt.removeFromPlaylist = function (p, s, v) { log.push(['remove', p, s, v]); return Promise.resolve(); };
  var r = rig(yt);
  return r.open('playlist', { id: 'PL1' }).then(function () {
    var t = r.view.state.lists.tracks[0];
    t.setVideoId = 'S1';
    var menu = function () { return r.lib.trackActions(t, [{ label: 'Play' }, { label: 'Go to album' }]); };
    var run = function (label) { menu().filter(function (a) { return a.label === label; })[0].run(); flush(); };
    eq(menu()[menu().length - 1].label, 'Go to album');
    run('Like');
    run('Remove like');
    run('Add to playlist');
    eq(r.sheets[0].map(function (a) { return a.label; }), ['Two'], 'Liked songs is not a target');
    r.sheets[0][0].run();
    run('Remove from this playlist');
    eq(log, [['like', 't0', true], ['like', 't0', false], ['add', 'PL2', 't0'], ['remove', 'PL1', 'S1', 't0']]);
  });
});

test('library: autoplay and smart shuffle ask for radio, and autoplay can be switched off', function () {
  var n = 0;
  var yt = pagedYt(2);
  yt.radio = function (id) { n++; return Promise.resolve(many(12).map(function (t) { return tr('r' + n + t.id); })); };
  var r = rig(yt);
  r.player.playList(many(2), 0, false);
  flush();
  eq(r.queue.items.length, 9);
  r.view = { name: 'queue', params: {}, state: {} };
  r.press({ 'data-action': 'lib-autoplay' });
  eq(r.queue.items.length, 2);
  r.player.playList(many(10, 10), 0, false);
  r.press({ 'data-action': 'shuffle' });
  r.press({ 'data-action': 'shuffle' });
  flush();
  eq(r.queue.shuffleState(), 'smart');
  ok(r.queue.items.filter(function (t) { return t.suggestion; }).length >= 3);
  return r.views.queue({}).then(function (res) {
    ok(res.html.indexOf('Smart Shuffle on') > 0);
    ok(res.html.indexOf('✦') > 0);
  });
});

test('library: search has YouTube Music filters and the library has tabs', function () {
  var asked = [];
  var r = rig({
    search: function (q, f) { asked.push(f); return Promise.resolve({ tracks: [tr('a')], videos: [], albums: [], artists: [], playlists: [], continuation: null }); },
    library: function (kind) { asked.push(kind); return Promise.resolve({ items: [{ kind: 'album', id: 'MPREx', title: 'Al' }] }); }
  });
  return r.open('search', { q: 'x', filter: 'songs' }).then(function (res) {
    eq((res.html.match(/data-action="lib-filter"/g) || []).length, 6);
    flush();
    ok(r.box.innerHTML.indexOf('<row results 0 a>') > 0);
    return r.open('playlists', { tab: 'albums' });
  }).then(function (res) {
    eq((res.html.match(/data-action="lib-tab"/g) || []).length, 6);
    ok(res.html.indexOf('data-kind="album"') > 0);
    eq(asked, ['songs', 'albums']);
  });
});

runAll();
