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

// ---------------------------------------------------------------- Sign in with Google (google.js)
function tvTile(browseId, title, type) {
  return { tileRenderer: { contentType: type || 'TILE_CONTENT_TYPE_PLAYLIST', metadata: { tileMetadataRenderer: { title: { simpleText: title } } },
    onSelectCommand: { browseEndpoint: { browseId: browseId } } } };
}
/** The TV client's tabbed library page: only the selected tab counts. */
function tvLibrary(items, tabId) {
  return { contents: { tvBrowseRenderer: { content: { tvSecondaryNavRenderer: { sections: [{ tvSecondaryNavSectionRenderer: { tabs: [
    { tabRenderer: { selected: false, content: { tvSurfaceContentRenderer: { content: { gridRenderer: { items: [tvTile('VLPLother', 'Other tab')] } } } } } },
    { tabRenderer: { selected: true, endpoint: tabId ? { browseEndpoint: { browseId: tabId } } : undefined,
      content: { tvSurfaceContentRenderer: { content: { gridRenderer: { items: items } } } } } }
  ] } }] } } } } };
}
function google(answers) {
  var s = ytm(function (url, body) {
    var target = decodeURIComponent(url.split('url=')[1] || url);
    return answers(target, body);
  }, false);
  s.yt.oauthClient = { id: 'id', secret: 'secret' };
  s.store.set('google', { access: 'tok', refresh: 'ref', expires: 9e15 });
  return s;
}
function bearers(s) { return s.log.filter(function (x) { return x.headers['X-BC-Bearer']; }); }

test('google: the device code flow keeps the tokens on the TV', function () {
  var polls = 0;
  var s = ytm(function (url) {
    if (/device\/code$/.test(url)) { return { json: { device_code: 'd', user_code: 'ABC-DEF', verification_url: 'https://www.google.com/device', interval: 5 } }; }
    if (/oauth2\/token$/.test(url)) { return { json: ++polls === 1 ? { error: 'authorization_pending' } : { access_token: 'a', refresh_token: 'r', expires_in: 3600 } }; }
    return { json: {} };
  }, false);
  s.yt.oauthClient = { id: 'id', secret: 'secret' };
  var login;
  return s.yt.startLogin().then(function (l) {
    login = l;
    eq([l.code, l.url], ['ABC-DEF', 'google.com/device']);
    return s.yt.poll(l);
  }).then(function (state) {
    eq([state, s.yt.signedIn()], ['pending', false]);
    return s.yt.poll(login);
  }).then(function (state) {
    eq([state, s.yt.signedInWith(), s.store.get('google').refresh], ['ok', 'google', 'r']);
  });
});

test('google: the library is the YouTube Music one, asked of the TV client with the token', function () {
  var s = google(function () { return { json: tvLibrary([tvTile('VLPLa', 'A'), tvTile('VLLL', 'Liked videos')], 'FEmusic_liked_playlists') }; });
  return s.yt.library('playlists').then(function (res) {
    eq(res.items.map(function (p) { return p.id; }), ['LM', 'PLa']);
    var sent = bearers(s)[0];
    eq([sent.body.browseId, sent.body.context.client.clientName, sent.headers['X-BC-Bearer'], sent.headers['X-BC-Cookie']],
      ['FEmusic_liked_playlists', 'TVHTML5', 'tok', undefined]);
    ok(sent.url.indexOf(encodeURIComponent('https://www.youtube.com/youtubei/v1/browse')) > 0);
    return s.yt.library('albums');
  });
});

test('google: a refusal or another kind of page is said plainly, with no other list asked for', function () {
  var answers = [{ status: 400, json: {} },
    { json: { contents: { tvBrowseRenderer: { content: { tvSurfaceContentRenderer: { content: { sectionListRenderer: { contents: [tvTile('VLPLx', 'YouTube')] } } } } } } } },
    { json: tvLibrary([tvTile('VLPLx', 'YouTube')], 'FEplaylist_aggregation') }];
  var one = function (answer) {
    var s = google(function () { return answer; });
    return s.yt.library('playlists').then(function () { fail('should reject'); }, function (err) {
      eq(err.code, 'yt_music_refused');
      ok(/Link with your Mac/.test(err.message));
      eq(bearers(s).map(function (x) { return x.body.browseId; }), ['FEmusic_liked_playlists']);
      eq(s.yt.signedIn(), true);
    });
  };
  return one(answers[0]).then(function () { return one(answers[1]); }).then(function () { return one(answers[2]); });
});

test('google: a playlist opens with its songs and pages on through the TV client', function () {
  var tile = function (id, title, set) {
    return { tileRenderer: { contentType: 'TILE_CONTENT_TYPE_VIDEO', onSelectCommand: { watchEndpoint: { videoId: id } },
      header: { tileHeaderRenderer: { thumbnailOverlays: [{ thumbnailOverlayTimeStatusRenderer: { text: { simpleText: '3:05' } } }] } },
      metadata: { tileMetadataRenderer: { title: { simpleText: title }, lines: [{ lineRenderer: { items: [{ lineItemRenderer: { text: { simpleText: 'Artist' } } }] } }] } },
      onLongPressCommand: { x: [{ playlistEditEndpoint: { actions: [{ setVideoId: set }] } }] } } };
  };
  var s = google(function (url, body) {
    if (body.continuation) { return { json: { continuationContents: { playlistVideoListContinuation: { contents: [tile('v2', 'Two', 's2')] } } } }; }
    return { json: { contents: { a: { entityMetadataRenderer: { title: { simpleText: 'Mine' } } },
      b: { playlistVideoListRenderer: { playlistId: 'PLa', isEditable: true, contents: [tile('v1', 'One', 's1')], continuations: [{ nextContinuationData: { continuation: 'c' } }] } } } } };
  });
  return s.yt.page('VLPLa').then(function (pg) {
    var t = pg.tracks[0];
    eq([pg.title, pg.editable, pg.playlistId, t.id, t.artist, t.duration, t.setVideoId, pg.continuation], ['Mine', true, 'PLa', 'v1', 'Artist', 185, 's1', 'tv:c']);
    var got = [];
    return s.yt.rest(pg.continuation, function (songs) { got = got.concat(songs); }).then(function () { eq(got.map(function (x) { return x.id; }), ['v2']); });
  });
});

test('google: home and search never carry the token; likes and edits do', function () {
  var s = google(function () { return { json: { contents: {} } }; });
  return s.yt.home().then(function () { return s.yt.search('x'); }).then(function () {
    eq(bearers(s), []);
    return s.yt.like('v', true);
  }).then(function () { return s.yt.addToPlaylist('PLa', 'v'); }).then(function () {
    eq(bearers(s).map(function (x) { return decodeURIComponent(x.url).replace(/.*v1\/|\?.*/g, ''); }), ['like/like', 'browse/edit_playlist']);
  });
});

test('google: removing the sign-in revokes it, and a Mac link replaces it', function () {
  var s = google(function () { return { json: {} }; });
  s.yt.setExtras({ pins: ['VLPLa'] });
  s.yt.setSession(null);
  eq([s.yt.signedIn(), s.store.get('google'), s.extras.get('extras')], [false, undefined, undefined]);
  ok(/oauth2\/revoke\?token=ref$/.test(s.log[s.log.length - 1].url));
  var m = google(function () { return { json: {} }; });
  m.yt.setSession({ cookie: 'SAPISID=s' });
  eq([m.yt.signedInWith(), m.store.get('google')], ['mac', undefined]);
});

test('google: a sign-in removed at Google ends here too', function () {
  var s = google(function (url) { return /oauth2\/token$/.test(url) ? { status: 400, json: { error: 'invalid_grant' } } : { json: {} }; });
  s.store.set('google', { access: 'old', refresh: 'ref', expires: 0 });
  var told = 0;
  s.yt.onSignedOut = function () { told++; };
  return s.yt.library('playlists').then(function () { fail('should reject'); }, function (err) {
    eq([err.code, told, s.yt.signedIn()], ['yt_signed_out', 1, false]);
  });
});

test('covers: real square art first, else a video picture without its bars', function () {
  var yt = 'https://i.ytimg.com/vi/abc/', sq = '//lh3.googleusercontent.com/x=w60-h60-l90-rj';
  var t = function (url, w, h) { return { url: url, width: w, height: h }; };
  var hq = t(yt + 'hqdefault.jpg?sqp=1&rs=2', 480, 360), wide = t(yt + 'hq720.jpg', 1280, 720), mq = t(yt + 'mqdefault.jpg', 320, 180);
  eq(BC.bestCover([t(sq, 60, 60), hq, wide]), 'https://lh3.googleusercontent.com/x=w544-h544-l90-rj');
  eq(BC.bestCover([mq, wide, t(yt + 'sddefault.jpg', 640, 480)]), wide.url);
  eq(BC.bestCover([mq, hq]), hq.url);
  eq([BC.bestCover([{ url: 'a' }, { url: 'b' }]), BC.bestCover([]), BC.bestCover(null)], ['b', null, null]);
  eq([BC.coverSide(1280, 720), BC.coverSide(480, 360), BC.coverSide(544, 544)], [720, 270, 544]);
  eq([BC.wideCover(hq.url), BC.wideCover(wide.url), BC.wideCover(wide.url, true), BC.wideCover(sq), BC.wideCover(null)],
    [mq.url, mq.url, wide.url, sq, null]);
});

test('google: a song tile takes the best cover it is given', function () {
  var s = google(function () {
    return { json: { contents: { a: { entityMetadataRenderer: { title: { simpleText: 'Mine' } } }, b: { playlistVideoListRenderer: { playlistId: 'PLa', contents: [
      { tileRenderer: { contentType: 'TILE_CONTENT_TYPE_VIDEO', onSelectCommand: { watchEndpoint: { videoId: 'v1' } },
        header: { tileHeaderRenderer: { thumbnail: { thumbnails: [{ url: 'https://i.ytimg.com/vi/v1/hq720.jpg', width: 1280, height: 720 },
          { url: 'https://i.ytimg.com/vi/v1/sddefault.jpg', width: 640, height: 480 }] } } },
        metadata: { tileMetadataRenderer: { title: { simpleText: 'One' }, lines: [] } } } }] } } } } };
  });
  return s.yt.page('VLPLa').then(function (pg) { eq(pg.tracks[0].artUrl, 'https://i.ytimg.com/vi/v1/hq720.jpg'); });
});

test('ytm: creating, renaming and deleting a playlist sends what the Mac sends; the Google sign-in cannot', function () {
  var s = ytm(function () { return { json: { status: 'STATUS_SUCCEEDED', playlistId: 'PLnew' } }; }, true);
  var sent = function () { var x = s.log[s.log.length - 1]; delete x.body.context; return [decodeURIComponent(x.url).replace(/.*v1\/|\?.*/g, ''), x.body]; };
  ok(s.yt.canManage());
  return s.yt.createPlaylist('Ö', 'v1').then(function (id) {
    eq([id, sent()], ['PLnew', ['playlist/create', { title: 'Ö', description: '', privacyStatus: 'PRIVATE', videoIds: ['v1'] }]]);
    return s.yt.renamePlaylist('PLa', 'N');
  }).then(function () {
    eq(sent(), ['browse/edit_playlist', { playlistId: 'PLa', actions: [{ action: 'ACTION_SET_PLAYLIST_NAME', playlistName: 'N' }] }]);
    return s.yt.deletePlaylist('PLa');
  }).then(function () {
    eq(sent(), ['playlist/delete', { playlistId: 'PLa' }]);
    var g = google(function () { return { json: {} }; });
    eq(g.yt.canManage(), false);
    return g.yt.deletePlaylist('PLa').then(function () { fail('should reject'); }, function (err) { eq([err.code, bearers(g)], ['yt_refused', []]); });
  });
});
