/* BitChord TV: "Sign in with Google" on the TV (a code, confirmed on the phone at
 * google.com/device), for the YouTube Music library. No computer needed.
 *
 * Unofficial API. YouTube Music's own web client refuses this kind of sign-in;
 * only the TV client (TVHTML5) takes it. So the account is read and changed
 * through TVHTML5, asking for the same FEmusic_ library pages the Mac asks for,
 * and the public catalogue (home, search, albums, artists) is asked anonymously
 * through ytm.js. If the TV client will not give the Music library, that is said
 * on screen: plain YouTube playlists (FEplaylist_aggregation, "LL") are never
 * asked for.
 *
 * Tokens stay in this TV's localStorage and go to youtube.com only. Nothing here logs. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var TUBE = 'https://www.youtube.com';
  var RELAY = 'http://127.0.0.1:8769'; // service/service.js
  var SCOPE = 'http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content';
  var GRANT = 'http://oauth.net/grant_type/device/1.0';
  var CLIENT = { clientName: 'TVHTML5', clientVersion: '7.20260707.07.00', hl: BC.lang };
  var REFUSED = 'YouTube Music would not give this TV your library with the Google sign-in. Choose Link with your Mac instead.';
  var TABS = {
    playlists: ['FEmusic_liked_playlists'],
    songs: ['FEmusic_liked_videos'],
    albums: ['FEmusic_liked_albums'],
    artists: ['FEmusic_library_corpus_track_artists', 'FEmusic_library_corpus_artists'],
    subscriptions: ['FEmusic_library_corpus_artists'],
    history: ['FEmusic_last_played']
  };

  var YouTube = BC.YouTube;
  var proto = YouTube.prototype;
  var cookie = { signedIn: proto.signedIn, setSession: proto.setSession, library: proto.library, page: proto.page, more: proto.more, _write: proto._write };

  function fail(code, message, status) { return new BC.Api.ApiError(status || 0, code, message); }
  function refused() { return fail('yt_music_refused', REFUSED); }

  /** First value stored under `key`, anywhere below `o`. */
  function find(o, key) {
    if (!o || typeof o !== 'object') { return null; }
    if (o.hasOwnProperty(key)) { return o[key]; }
    for (var k in o) {
      if (o.hasOwnProperty(k)) {
        var r = find(o[k], key);
        if (r !== null) { return r; }
      }
    }
    return null;
  }

  function text(t) {
    if (!t) { return ''; }
    if (t.simpleText) { return t.simpleText; }
    if (t.content) { return t.content; }
    var s = '';
    for (var i = 0; t.runs && i < t.runs.length; i++) { s += t.runs[i].text || ''; }
    return s;
  }

  function seconds(label) {
    if (!/^\d+(:\d\d)+$/.test(label || '')) { return 0; }
    return label.split(':').reduce(function (a, b) { return a * 60 + (+b); }, 0);
  }

  function thumb(o) {
    return BC.bestCover(find(o, 'thumbnails'));
  }

  // ---- TV tiles -------------------------------------------------------------

  /** The text lines under a tile's title, separators left out. */
  function lines(meta) {
    return ((meta && meta.lines) || []).map(function (line) {
      return ((line.lineRenderer && line.lineRenderer.items) || []).map(function (i) {
        return text(i.lineItemRenderer && i.lineItemRenderer.text);
      }).filter(function (s) { return s && s !== '•' && s !== ' • '; });
    }).filter(function (l) { return l.length; });
  }

  /** One tile as a song, album, artist or playlist, else null. */
  function parseTile(tile) {
    var header = tile.header || {};
    var meta = (tile.metadata && tile.metadata.tileMetadataRenderer) || header.trackTileHeaderRenderer;
    if (!meta) { return null; }
    var title = text(meta.title);
    if (!title) { return null; }
    var sub = lines(meta);
    var subtitle = sub.map(function (l) { return l.join(' • '); }).join(' • ');
    var select = tile.onSelectCommand || {};
    var browse = (select.browseEndpoint && select.browseEndpoint.browseId) || '';
    var type = tile.contentType || '';
    var art = thumb(header);
    var video = (select.watchEndpoint && select.watchEndpoint.videoId) ||
      (type === 'TILE_CONTENT_TYPE_VIDEO' && tile.contentId) || null;
    if (video && type !== 'TILE_CONTENT_TYPE_PLAYLIST') {
      var time = text(header.trackTileHeaderRenderer && header.trackTileHeaderRenderer.duration) ||
        text(find(header.tileHeaderRenderer, 'thumbnailOverlayTimeStatusRenderer') &&
          find(header.tileHeaderRenderer, 'thumbnailOverlayTimeStatusRenderer').text);
      var musicType = find([select, meta.title], 'musicVideoType');
      var set = find(tile.onLongPressCommand, 'setVideoId');
      return { kind: 'song', id: video, title: title, artist: (sub[0] && sub[0][0]) || '', artistId: null, album: '', albumId: null,
        artUrl: art, duration: seconds(time), format: '', like: null, setVideoId: set,
        video: !!musicType && musicType !== 'MUSIC_VIDEO_TYPE_ATV' };
    }
    if (/^MPRE/.test(browse) || /^VLOLAK/.test(browse)) { return { kind: 'album', id: browse, title: title, subtitle: subtitle, artUrl: art }; }
    var channel = /^(MPLA)?UC/.test(browse) ? browse.replace(/^MPLA/, '') : (/^UC/.test(tile.contentId || '') ? tile.contentId : '');
    if (channel) { return { kind: 'artist', id: channel, title: title, subtitle: subtitle, artUrl: art }; }
    var list = /^VL/.test(browse) ? browse.slice(2)
      : (find(select, 'watchPlaylistEndpoint') || find(select, 'watchEndpoint') || {}).playlistId ||
        (type === 'TILE_CONTENT_TYPE_PLAYLIST' ? tile.contentId : null);
    return list ? { kind: 'playlist', id: list, title: title, subtitle: subtitle, artUrl: art } : null;
  }

  function parseTiles(items) {
    var out = [];
    (items || []).forEach(function (x) {
      var item = x && x.tileRenderer && parseTile(x.tileRenderer);
      if (item) { out.push(item); }
    });
    return out;
  }

  function nextToken(holder) {
    var found = holder && find(holder.continuations, 'nextContinuationData');
    return found && found.continuation ? found.continuation : null;
  }

  /**
   * One library page of the TV client: {items, continuation}, or null when the
   * answer is not a Music library page (then nothing of it is shown).
   */
  function parseLibrary(data) {
    var content = data && data.contents && data.contents.tvBrowseRenderer && data.contents.tvBrowseRenderer.content;
    if (!content) { return null; }
    var surface = content.tvSurfaceContentRenderer;
    var nav = content.tvSecondaryNavRenderer;
    if (nav) {
      surface = null;
      (nav.sections || []).forEach(function (section) {
        ((section.tvSecondaryNavSectionRenderer || {}).tabs || []).forEach(function (t) {
          var tab = t.tabRenderer;
          if (!tab || !tab.selected) { return; }
          var id = tab.endpoint && tab.endpoint.browseEndpoint && tab.endpoint.browseEndpoint.browseId;
          if (id && !/^FEmusic_/.test(id)) { return; }
          surface = tab.content && tab.content.tvSurfaceContentRenderer;
        });
      });
    }
    var body = surface && surface.content;
    if (!body) { return null; }
    var grid = body.gridRenderer;
    if (grid) { return { items: parseTiles(grid.items), continuation: nextToken(grid) }; }
    // An empty library is a message, not a list of other things.
    return body.messageRenderer || body.tvMessageRenderer ? { items: [], continuation: null } : null;
  }

  /** A playlist page of the TV client, or null when the answer is something else. */
  function parsePlaylist(data, id) {
    var list = find(data && data.contents, 'playlistVideoListRenderer');
    if (!list) { return null; }
    var head = find(data.contents, 'entityMetadataRenderer') || {};
    var tracks = parseTiles(list.contents).filter(function (x) { return x.kind === 'song'; });
    var by = [];
    (head.bylines || []).forEach(function (line) {
      lines({ lines: [line] }).forEach(function (l) { Array.prototype.push.apply(by, l); });
    });
    var bare = id.replace(/^VL/, '');
    if (bare === 'LM') { tracks.forEach(function (t) { t.like = 'LIKE'; }); }
    return { id: id, type: 'playlist', title: bare === 'LM' ? BC.t('Liked Music') : text(head.title), subtitle: by.join(' • '), artistId: null,
      description: text(head.description), artUrl: thumb(head.thumbnail) || (tracks[0] && tracks[0].artUrl) || null,
      editable: !!list.isEditable && bare !== 'LM', playlistId: list.playlistId || bare, saved: null, channelId: null, subscribed: null,
      tracks: tracks, shelves: [], continuation: nextToken(list) ? 'tv:' + nextToken(list) : null };
  }

  // ---- tokens -----------------------------------------------------------------

  proto._google = function () {
    var t = this.store.get('google');
    return t && t.refresh ? t : null;
  };

  /** 'mac' (the session sent from the Mac), 'google' (the code on this TV) or null. */
  proto.signedInWith = function () {
    return cookie.signedIn.call(this) ? 'mac' : this._google() ? 'google' : null;
  };

  proto.signedIn = function () { return !!this.signedInWith(); };

  proto._form = function (url, body) {
    return this.transport('POST', url, body ? { 'Content-Type': 'application/json' } : {}, body ? JSON.stringify(body) : null)
      .then(function (res) {
        var data = null;
        try { data = JSON.parse(res.body); } catch (e) { /* not JSON */ }
        return { status: res.status, data: data || {} };
      });
  };

  /** The TV app's own OAuth client, read from youtube.com/tv. */
  proto._client = function () {
    var self = this;
    if (this.oauthClient) { return Promise.resolve(this.oauthClient); }
    var broken = function () { throw fail('yt_changed', 'YouTube changed its TV sign-in. BitChord needs an update.'); };
    return this.transport('GET', TUBE + '/tv', {}, null).then(function (page) {
      var m = /<script[^>]+id="base-js"[^>]+src="([^"]+)"/.exec(page.body || '');
      if (!m) { broken(); }
      return self.transport('GET', m[1].charAt(0) === '/' ? TUBE + m[1] : m[1], {}, null);
    }).then(function (js) {
      var c = /clientId:"([^"]+\.apps\.googleusercontent\.com)",\s*[\w$]+:"([^"]+)"/.exec(js.body || '');
      if (!c) { broken(); }
      self.oauthClient = { id: c[1], secret: c[2] };
      return self.oauthClient;
    });
  };

  /** Starts the "enter this code on your phone" flow. */
  proto.startLogin = function () {
    var self = this;
    return this._client().then(function (c) {
      var device = 'bitchord-' + Date.now().toString(36) + '-' + Math.floor(Math.random() * 1e9).toString(36);
      return self._form(TUBE + '/o/oauth2/device/code', { client_id: c.id, scope: SCOPE, device_id: device, device_model: 'ytlr::' });
    }).then(function (res) {
      var d = res.data;
      if (!d.device_code || !d.user_code) { throw fail('yt_login', 'YouTube did not give a sign-in code. Try again.', res.status); }
      return { device: d.device_code, code: d.user_code, url: (d.verification_url || 'https://www.google.com/device').replace(/^https:\/\/(www\.)?/, ''),
        interval: d.interval || 5, expires: d.expires_in || 1800 };
    });
  };

  /** One poll. Resolves 'pending', 'slow' or 'ok'. */
  proto.poll = function (login) {
    var self = this;
    return this._client().then(function (c) {
      return self._form(TUBE + '/o/oauth2/token', { client_id: c.id, client_secret: c.secret, code: login.device, grant_type: GRANT });
    }).then(function (res) {
      var d = res.data;
      if (d.access_token && d.refresh_token) {
        // One account at a time: the Mac's session and another account's copies go.
        self.setSession(null);
        self._keep(d, d.refresh_token);
        return 'ok';
      }
      if (d.error === 'authorization_pending') { return 'pending'; }
      if (d.error === 'slow_down') { return 'slow'; }
      if (d.error === 'access_denied') { throw fail('yt_denied', 'Sign-in was declined on the phone.'); }
      if (d.error === 'expired_token') { throw fail('yt_expired', 'The code expired. Choose Sign in with Google again.'); }
      throw fail('yt_login', 'Sign-in failed. Try again.', res.status);
    });
  };

  proto._keep = function (d, refresh) {
    this.store.set('google', { access: d.access_token, refresh: refresh, expires: Date.now() + ((d.expires_in || 3600) - 60) * 1000 });
  };

  proto._token = function (force) {
    var self = this;
    var t = this._google();
    if (!t) { return Promise.reject(fail('yt_signed_out', 'Sign in with Google again.', 401)); }
    if (!force && t.access && Date.now() < t.expires) { return Promise.resolve(t.access); }
    return this._client().then(function (c) {
      return self._form(TUBE + '/o/oauth2/token', { client_id: c.id, client_secret: c.secret, refresh_token: t.refresh, grant_type: 'refresh_token' });
    }).then(function (res) {
      var d = res.data;
      if (!self._google() || self._google().refresh !== t.refresh) { throw fail('yt_signed_out', 'Signed out.', 401); }
      if (d.access_token) { self._keep(d, d.refresh_token || t.refresh); return d.access_token; }
      // Removed from the Google account; anything else is temporary.
      if (d.error === 'invalid_grant') {
        self.store.set('google', null);
        self.setExtras(null);
        if (self.onSignedOut) { self.onSignedOut(); }
        throw fail('yt_signed_out', 'The Google sign-in has ended. Sign in again.', 401);
      }
      throw fail('yt_refresh', 'Could not reach your Google account. Try again.', res.status);
    });
  };

  /** Forgets the Google tokens on this TV and revokes them at Google. */
  proto._dropGoogle = function () {
    var t = this._google();
    this.store.set('google', null);
    if (!t) { return Promise.resolve(); }
    var done = function () {};
    return this.transport('POST', TUBE + '/o/oauth2/revoke?token=' + encodeURIComponent(t.refresh), {}, null).then(done, done);
  };

  /** A new Mac session (or null: signing out) replaces a Google sign-in. */
  proto.setSession = function (session) {
    this._dropGoogle();
    cookie.setSession.call(this, session);
  };

  // ---- requests as the Google account ------------------------------------------

  /** A TVHTML5 request with the token, through the TV's relay. */
  proto._tv = function (endpoint, body) {
    var self = this;
    var send = function (token) {
      var payload = { context: { client: CLIENT } };
      for (var k in body) { if (body.hasOwnProperty(k)) { payload[k] = body[k]; } }
      var url = TUBE + '/youtubei/v1/' + endpoint + '?prettyPrint=false';
      return self.helper().then(function () {
        return self.transport('POST', RELAY + '/yt?url=' + encodeURIComponent(url),
          { 'Content-Type': 'application/json', 'X-BC-Bearer': token }, JSON.stringify(payload));
      });
    };
    return this._token().then(send).then(function (res) {
      return res.status === 401 ? self._token(true).then(send) : res;
    }).then(function (res) {
      var data = null;
      try { data = JSON.parse(res.body); } catch (e) { /* not JSON */ }
      if (res.status >= 400 && res.status < 500) { throw refused(); }
      if (res.status !== 200 || !data) { throw fail('yt_http', BC.t('YouTube Music did not answer ({0}). Try again.', res.status), res.status); }
      return data;
    });
  };

  /** A whole library tab, all pages. */
  proto._tvTab = function (ids) {
    var self = this;
    var body = { browseId: ids[0] };
    var out = [], seen = {}, pages = 0;
    var add = function (items) {
      items.forEach(function (x) {
        if (x.kind === 'playlist' && (x.id === 'SE' || x.id === 'RDPN' || x.id === 'LL')) { return; }
        if (!seen[x.kind + x.id]) { seen[x.kind + x.id] = true; out.push(x); }
      });
    };
    var step = function (token) {
      if (!token || ++pages > 30) { return Promise.resolve(out); }
      return self._tv('browse', { continuation: token }).then(function (data) {
        var grid = find(data.continuationContents, 'gridContinuation');
        if (!grid) { return out; }
        add(parseTiles(grid.items));
        return step(nextToken(grid));
      });
    };
    return this._tv('browse', body).then(function (data) {
      var page = parseLibrary(data);
      if (!page) { throw refused(); }
      add(page.items);
      return step(page.continuation);
    }).then(null, function (err) {
      if (ids.length > 1 && err.code === 'yt_music_refused') { return self._tvTab(ids.slice(1)); }
      throw err;
    });
  };

  proto.library = function (kind) {
    var self = this;
    if (this.signedInWith() !== 'google') { return cookie.library.call(this, kind); }
    return this._tvTab(TABS[kind]).then(function (items) {
      return { items: kind === 'playlists' ? self._arrange(items) : items, continuation: null };
    });
  };

  proto.page = function (id, params) {
    var self = this;
    var how = this.signedInWith();
    var bare = String(id).replace(/^VL/, '');
    // Albums (OLAK), mixes and artists are public: the Mac's kind of request, without the account.
    if (how !== 'google' || !/^VL/.test(id) || /^(OLAK|RD|bc:)/.test(bare)) {
      return cookie.page.call(this, id, params).then(function (pg) {
        // Asked without the account, YouTube cannot know what is saved or followed.
        if (how === 'google') { pg.saved = null; pg.channelId = null; }
        return pg;
      });
    }
    return this._tv('browse', { browseId: id }).then(function (data) {
      var pg = parsePlaylist(data, id);
      if (!pg) { throw refused(); }
      var extras = self.extras();
      var art = extras.covers[bare];
      if (art) { pg.artUrl = 'data:image/jpeg;base64,' + art; }
      var sort = extras.sorts[id];
      if (!sort) { return pg; }
      // A sorted list has to be complete before it can be shown.
      return self.rest(pg.continuation, function (songs) { pg.tracks = pg.tracks.concat(songs); return pg.tracks.length < 3000; }).then(function () {
        pg.tracks = YouTube.sortTracks(pg.tracks, sort);
        pg.continuation = null;
        return pg;
      });
    });
  };

  proto.more = function (token, endpoint) {
    if (!/^tv:/.test(token)) { return cookie.more.call(this, token, endpoint); }
    return this._tv('browse', { continuation: token.slice(3) }).then(function (data) {
      var list = find(data.continuationContents, 'playlistVideoListContinuation') || {};
      var next = nextToken(list);
      return { items: parseTiles(list.contents), shelves: [], continuation: next ? 'tv:' + next : null };
    });
  };

  /** YouTube's TV client only adds and removes songs; playlists themselves need the Mac's session. */
  proto.canManage = function () { return this.signedInWith() === 'mac'; };

  proto._write = function (endpoint, body) {
    if (this.signedInWith() !== 'google') { return cookie._write.call(this, endpoint, body); }
    if (/^playlist\//.test(endpoint)) { return Promise.reject(fail('yt_refused', 'Create and delete playlists on your phone.')); }
    return this._tv(endpoint, body).then(function (data) {
      if (data.status && data.status !== 'STATUS_SUCCEEDED') { throw fail('yt_refused', 'YouTube Music refused the change.'); }
      return data;
    }, function (err) {
      if (err.code === 'yt_music_refused') { throw fail('yt_refused', 'YouTube Music refused the change with the Google sign-in.'); }
      throw err;
    });
  };

  // ---- "Sign in with Google" (the setup screen) ---------------------------------

  var signing = null;
  var SignIn = {
    /** @param o {youtube, done, status, box, lede, code} from the setup screen */
    start: function (o) {
      SignIn.stop();
      var run = signing = { timer: null };
      var say = function (s) { o.status.textContent = s; };
      var end = function (s) {
        if (signing !== run) { return; }
        o.box.hidden = true;
        say(s);
        SignIn.stop();
      };
      say(BC.t('Getting a code…'));
      o.youtube.startLogin().then(function (login) {
        if (signing !== run) { return; }
        var wait = login.interval, until = Date.now() + login.expires * 1000;
        o.lede.textContent = BC.t('On your phone open {0} and enter', login.url);
        o.code.textContent = login.code;
        o.box.hidden = false;
        say(BC.t('Waiting for your phone…'));
        var tick = function () {
          if (signing !== run) { return; }
          o.youtube.poll(login).then(function (state) {
            if (signing !== run) { return; }
            if (state === 'ok') { signing = null; o.box.hidden = true; say(''); o.done(); return; }
            if (state === 'slow') { wait += 5; }
            run.timer = setTimeout(tick, wait * 1000);
          }, function (err) {
            // A dropped connection is retried until the code runs out.
            if ((err.code === 'network' || err.code === 'timeout') && Date.now() < until && signing === run) {
              run.timer = setTimeout(tick, wait * 1000);
              return;
            }
            end(err.message);
          });
        };
        run.timer = setTimeout(tick, wait * 1000);
      }, function (err) { end(err.message); });
    },
    stop: function () {
      if (signing) { clearTimeout(signing.timer); }
      signing = null;
    }
  };

  YouTube.parseTiles = parseTiles;
  YouTube.parseLibrary = parseLibrary;
  YouTube.parsePlaylist = parsePlaylist;
  BC.SignIn = SignIn;
})(this);
