// ---------------------------------------------------------------- YouTube Music (ytm.js)
function ytmStore() {
  var data = {};
  return { get: function (k) { return data[k]; }, set: function (k, v) { if (v === null || v === undefined) { delete data[k]; } else { data[k] = JSON.parse(JSON.stringify(v)); } } };
}
/** `answers(url, body)` returns the YouTube Music JSON for one relayed request. */
function ytm(answers, signedIn) {
  var log = [], store = ytmStore(), extras = ytmStore();
  var yt = new BC.YouTube({ store: store, extras: extras, random: function (n) { var out = []; for (var i = 0; i < n; i++) { out.push(i); } return out; },
    transport: function (method, url, headers, body) {
      var sent = body ? JSON.parse(body) : null;
      log.push({ method: method, url: url, headers: headers, body: sent });
      if (/\/ping$/.test(url)) { return Promise.resolve({ status: 200, body: '{}' }); }
      var res = answers(url, sent);
      return Promise.resolve({ status: res.status || 200, body: JSON.stringify(res.json), setCookie: res.setCookie || null });
    } });
  if (signedIn) { yt.setSession({ cookie: 'SAPISID=s; SIDCC=old', authUser: '1' }); }
  return { yt: yt, log: log, store: store, extras: extras };
}
function card(browseId, title) {
  return { musicTwoRowItemRenderer: { title: { runs: [{ text: title }] }, navigationEndpoint: { browseEndpoint: { browseId: browseId } } } };
}
function grid(cards) { return { json: { contents: { gridRenderer: { items: cards } } } }; }

test('ytm: the session goes with WEB_REMIX requests only, and refreshed cookies are kept', function () {
  var s = ytm(function () { return { json: { contents: {} }, setCookie: ['SIDCC=new'] }; }, true);
  return s.yt.library('albums').then(function () {
    var sent = s.log[s.log.length - 1];
    eq(sent.body.context.client.clientName, 'WEB_REMIX');
    eq(sent.body.browseId, 'FEmusic_liked_albums');
    eq([sent.headers['X-BC-Cookie'], sent.headers['X-BC-AuthUser']], ['SAPISID=s; SIDCC=old', '1']);
    ok(sent.url.indexOf('http://127.0.0.1:8769/yt?url=') === 0);
    eq(s.store.get('session').cookie, 'SAPISID=s; SIDCC=new');
  });
});

test('ytm: playlists come pinned first, with the covers, order and imports from the Mac', function () {
  var s = ytm(function () { return grid([card('VLPLa', 'A'), card('VLPLb', 'B'), card('VLPLc', 'C'), card('VLSE', 'Episodes')]); }, true);
  s.yt.setExtras({ pins: ['VLPLc'], homePins: [{ id: 'VLPLb', kind: 'playlist', title: 'B' }], covers: { PLc: 'AAAA' },
    playlists: [{ id: 'x', title: 'Imported', tracks: [{ kind: 'song', id: 'v', title: 'T', artist: 'Ar', album: '', duration: 1 }] }] });
  return s.yt.library('playlists').then(function (res) {
    eq(res.items.map(function (p) { return p.id; }), ['PLb', 'LM', 'PLc', 'PLa', 'bc:x']);
    eq(res.items[2].artUrl, 'data:image/jpeg;base64,AAAA');
    ok(s.yt.media(res.items[2].artUrl));
    return s.yt.page('VLbc:x');
  }).then(function (page) {
    eq([page.title, page.tracks.length, page.continuation], ['Imported', 1, null]);
  });
});

test('ytm: a sorted playlist is loaded whole and sorted like on the Mac', function () {
  var row = function (id, title) {
    return { musicResponsiveListItemRenderer: { playlistItemData: { videoId: id }, flexColumns: [{ a: { text: { runs: [{ text: title }] } } }] } };
  };
  var s = ytm(function (url, body) {
    if (body.continuation) { return { json: { continuationContents: { musicPlaylistShelfContinuation: { contents: [row('v2', 'Alpha')] } } } }; }
    return { json: { contents: { musicPlaylistShelfRenderer: { contents: [row('v1', 'Zulu')], continuations: [{ nextContinuationData: { continuation: 'more' } }] } } } };
  }, true);
  s.yt.setExtras({ sorts: { VLPLa: 'title' } });
  return s.yt.page('VLPLa').then(function (page) {
    eq(page.tracks.map(function (t) { return t.title; }), ['Alpha', 'Zulu']);
    eq(page.continuation, null);
  });
});

test('ytm: removing the sign-in also removes everything copied from the Mac', function () {
  var s = ytm(function () { return { json: {} }; }, true);
  s.yt.setExtras({ pins: ['VLPLa'] });
  s.yt.setSession(null);
  eq([s.yt.signedIn(), s.extras.get('extras'), s.store.get('session')], [false, undefined, undefined]);
});

test('ytm: a signed-out answer ends the session visibly', function () {
  var s = ytm(function () { return { status: 401, json: {} }; }, true);
  var told = 0;
  s.yt.onSignedOut = function () { told++; };
  return s.yt.home().then(function () { fail('should reject'); }, function (err) { eq([err.code, told], ['yt_signed_out', 1]); });
});

test('ytm: the link code is sent to the TV helper and the Mac\'s answer is stored once', function () {
  var s = ytm(function (url) {
    if (/link\/start$/.test(url)) { return { json: { ok: true } }; }
    return { json: { state: 'done', payload: { session: { cookie: 'SAPISID=z', authUser: '0' }, extras: { pins: ['VLPLa'] } } } };
  }, false);
  return s.yt.startLink().then(function (link) {
    ok(/^[A-Z0-9]{12}$/.test(link.code));
    eq(s.log[s.log.length - 1].body, { code: link.code, secret: link.secret });
    return s.yt.pollLink(link);
  }).then(function (state) {
    eq([state, s.yt.signedIn(), s.yt.extras().pins], ['done', true, ['VLPLa']]);
  });
});
