/* BitChord TV: YouTube Music straight from the TV, no computer needed.
 *
 * Unofficial InnerTube API. Three identities, each for the part that works:
 *   TVHTML5     sign-in (device code), library, playlists, home (takes the TV OAuth token)
 *   WEB_REMIX   song search (anonymous)
 *   VISIONOS    audio stream URLs (anonymous; plain URLs, no cipher, no PO token)
 * Tokens stay in the TV's localStorage and are only sent to youtube.com / google.com.
 * Nothing here logs. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var YT = 'https://www.youtube.com';
  var MUSIC = 'https://music.youtube.com';
  var SCOPE = 'http://gdata.youtube.com https://www.googleapis.com/auth/youtube-paid-content';
  var GRANT = 'http://oauth.net/grant_type/device/1.0';
  var SONGS_ONLY = 'EgWKAQIIAWoMEA4QChADEAQQCRAF';
  var MAX_TRACKS = 600;
  var RELAY = 'http://127.0.0.1:8769'; // service/service.js

  var CLIENTS = {
    tv: { clientName: 'TVHTML5', clientVersion: '7.20260707.07.00' },
    music: { clientName: 'WEB_REMIX', clientVersion: '1.20260707.12.00' },
    player: { clientName: 'VISIONOS', clientVersion: '1.02', deviceMake: 'Apple', deviceModel: 'RealityDevice17,1', osName: 'visionOS', osVersion: '26.5.23O471' }
  };

  function fail(code, message, status) { return new BC.Api.ApiError(status || 0, code, message); }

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

  function findAll(o, key, out) {
    if (!o || typeof o !== 'object') { return out; }
    for (var k in o) {
      if (o.hasOwnProperty(k)) {
        if (k === key) { out.push(o[k]); } else { findAll(o[k], key, out); }
      }
    }
    return out;
  }

  function text(t) {
    if (!t) { return ''; }
    if (t.simpleText) { return t.simpleText; }
    var s = '';
    for (var i = 0; t.runs && i < t.runs.length; i++) { s += t.runs[i].text || ''; }
    return s;
  }

  function seconds(label) {
    if (!/^\d+(:\d\d)+$/.test(label || '')) { return 0; }
    return label.split(':').reduce(function (a, b) { return a * 60 + (+b); }, 0);
  }

  function thumb(o) {
    var list = find(o, 'thumbnails');
    if (!list || !list.length) { return null; }
    var url = list[list.length - 1].url || '';
    return url.indexOf('//') === 0 ? 'https:' + url : url;
  }

  function song(id, title, artist, art, duration) {
    return { id: id, title: title, artist: artist, album: '', artUrl: art, duration: duration, format: '' };
  }

  /** A TV "tile": a song ({kind:'song'}) or a playlist ({kind:'playlist'}), else null. */
  function parseTile(tile) {
    var meta = tile.metadata && tile.metadata.tileMetadataRenderer;
    if (!meta) { return null; }
    var title = text(meta.title);
    var line = meta.lines && meta.lines[0] && meta.lines[0].lineRenderer;
    // The first item is the artist; views and age follow it.
    var sub = text(find(line && line.items && line.items[0], 'text'));
    var art = thumb(tile.header);
    // onLongPressCommand holds the context menu, whose targets are not this tile.
    var target = [tile.onSelectCommand, meta.title];
    var watch = find(target, 'watchEndpoint');
    var overlay = find(tile.header, 'thumbnailOverlayTimeStatusRenderer');
    if (watch && watch.videoId && tile.contentType !== 'TILE_CONTENT_TYPE_PLAYLIST') {
      var t = song(watch.videoId, title, sub, art, seconds(text(overlay && overlay.text)));
      t.kind = 'song';
      return t;
    }
    var list = find(target, 'watchPlaylistEndpoint') || watch;
    var id = list && list.playlistId;
    var browse = find(target, 'browseEndpoint');
    if (!id && browse && /^VL/.test(browse.browseId)) { id = browse.browseId.slice(2); }
    if (!id && /PLAYLIST/.test(tile.contentType || '')) { id = tile.contentId; }
    return id ? { kind: 'playlist', id: id, title: title, subtitle: sub, artUrl: art } : null;
  }

  function parseTiles(data) {
    var tiles = findAll(data, 'tileRenderer', []), out = [];
    for (var i = 0; i < tiles.length; i++) {
      var item = parseTile(tiles[i]);
      if (item) { out.push(item); }
    }
    return out;
  }

  function parseShelves(data) {
    var shelves = findAll(data, 'shelfRenderer', []), out = [];
    for (var i = 0; i < shelves.length; i++) {
      var head = shelves[i].headerRenderer || {};
      var title = text(find(head, 'title'));
      var items = parseTiles(shelves[i].content);
      if (items.length) { out.push({ title: title || 'For you', items: items }); }
    }
    return out;
  }

  function parseSearch(data) {
    var rows = findAll(data, 'musicResponsiveListItemRenderer', []), out = [];
    for (var i = 0; i < rows.length; i++) {
      var cols = rows[i].flexColumns || [];
      var watch = find(rows[i].overlay, 'watchEndpoint') || find(cols[0], 'watchEndpoint');
      if (!watch || !watch.videoId || cols.length < 2) { continue; }
      var parts = text(find(cols[1], 'text')).split(' • ');
      if (parts[0] === 'Song' || parts[0] === 'Video') { parts.shift(); }
      out.push(song(watch.videoId, text(find(cols[0], 'text')), parts[0] || '', thumb(rows[i].thumbnail),
        seconds(parts[parts.length - 1])));
    }
    return out;
  }

  function form(method, url, body, transport) {
    return transport(method, url, body ? { 'Content-Type': 'application/json' } : {}, body ? JSON.stringify(body) : null)
      .then(function (res) {
        var data = null;
        try { data = JSON.parse(res.body); } catch (e) { /* not JSON */ }
        return { status: res.status, data: data, body: res.body };
      });
  }

  /**
   * @param options.store      BC.Settings; tokens live under 'youtube'
   * @param options.transport  like BC.Api's (method, url, headers, body) -> Promise<{status, body}>
   */
  function YouTube(options) {
    this.store = options.store;
    this.transport = options.transport || BC.Api.xhrTransport;
    this.now = options.now || function () { return Date.now(); };
    this.visitor = null;
    this.client = null;
    this.onSignedOut = null;
    this.startRelay = options.startRelay || null;
    this.relay = false;
    this.wait = options.wait || function (ms) { return new Promise(function (r) { setTimeout(r, ms); }); };
  }

  /** An API POST, direct if YouTube accepts that, otherwise through the TV's relay service. */
  YouTube.prototype._send = function (url, headers, body) {
    var self = this;
    var relayed = function () { return self.transport('POST', RELAY + '/yt?url=' + encodeURIComponent(url), headers, body); };
    if (this.relay) {
      return relayed().then(null, function (err) { self.relay = false; throw err; });
    }
    var direct = this.transport('POST', url, headers, body);
    return direct.then(function (res) {
      return res.status === 403 ? self._viaRelay(relayed, res) : res;
    }, function (err) {
      return self._viaRelay(relayed, null, err);
    });
  };

  YouTube.prototype._viaRelay = function (relayed, res, err) {
    var self = this;
    var giveUp = function () { if (res) { return res; } throw err; };
    var tries = 15;
    var ready = function () {
      return self.transport('GET', RELAY + '/ping', {}, null).then(function (p) { return p.status === 200; }, function () { return false; })
        .then(function (up) {
          if (up || --tries <= 0) { return up; }
          return self.wait(400).then(ready);
        });
    };
    return Promise.resolve(this.startRelay && this.startRelay()).then(ready).then(function (up) {
      if (!up) { return giveUp(); }
      return relayed().then(function (out) { self.relay = out.status !== 403; return out; });
    });
  };

  YouTube.prototype.signedIn = function () {
    var t = this.store.get('youtube');
    return !!(t && t.refresh);
  };

  /** The TV app's own OAuth client, read from youtube.com/tv. */
  YouTube.prototype._client = function () {
    var self = this;
    if (this.client) { return Promise.resolve(this.client); }
    var broken = function () { throw fail('yt_changed', 'YouTube changed its TV sign-in. BitChord needs an update.'); };
    return this.transport('GET', YT + '/tv', {}, null).then(function (page) {
      var m = /<script[^>]+id="base-js"[^>]+src="([^"]+)"/.exec(page.body || '');
      if (!m) { broken(); }
      return self.transport('GET', m[1].charAt(0) === '/' ? YT + m[1] : m[1], {}, null);
    }).then(function (js) {
      var c = /clientId:"([^"]+\.apps\.googleusercontent\.com)",\s*[\w$]+:"([^"]+)"/.exec(js.body || '');
      if (!c) { broken(); }
      self.client = { id: c[1], secret: c[2] };
      return self.client;
    });
  };

  /** Start the "enter this code on your phone" flow. */
  YouTube.prototype.startLogin = function () {
    var self = this;
    return this._client().then(function (c) {
      var device = 'bitchord-' + self.now().toString(36) + '-' + Math.floor(Math.random() * 1e9).toString(36);
      return form('POST', YT + '/o/oauth2/device/code', { client_id: c.id, scope: SCOPE, device_id: device, device_model: 'ytlr::' }, self.transport);
    }).then(function (res) {
      var d = res.data;
      if (!d || !d.device_code || !d.user_code) { throw fail('yt_login', 'YouTube did not give a sign-in code. Try again.', res.status); }
      return { device: d.device_code, code: d.user_code, url: (d.verification_url || 'https://www.google.com/device').replace(/^https:\/\//, ''), interval: d.interval || 5, expires: d.expires_in || 1800 };
    });
  };

  /** One poll. Resolves 'pending', 'slow' or 'ok'. */
  YouTube.prototype.poll = function (login) {
    var self = this;
    return this._client().then(function (c) {
      return form('POST', YT + '/o/oauth2/token', { client_id: c.id, client_secret: c.secret, code: login.device, grant_type: GRANT }, self.transport);
    }).then(function (res) {
      var d = res.data || {};
      if (d.access_token && d.refresh_token) { self._keep(d, d.refresh_token); return 'ok'; }
      if (d.error === 'authorization_pending') { return 'pending'; }
      if (d.error === 'slow_down') { return 'slow'; }
      if (d.error === 'access_denied') { throw fail('yt_denied', 'Sign-in was declined on the phone.'); }
      if (d.error === 'expired_token') { throw fail('yt_expired', 'The code expired. Get a new one.'); }
      throw fail('yt_login', 'Sign-in failed. Try again.', res.status);
    });
  };

  YouTube.prototype._keep = function (d, refresh) {
    this.store.set('youtube', { access: d.access_token, refresh: refresh, expires: this.now() + ((d.expires_in || 3600) - 60) * 1000 });
  };

  YouTube.prototype._token = function (force) {
    var self = this;
    var t = this.store.get('youtube');
    if (!t || !t.refresh) { return Promise.resolve(null); }
    if (!force && t.access && this.now() < t.expires) { return Promise.resolve(t.access); }
    return this._client().then(function (c) {
      return form('POST', YT + '/o/oauth2/token', { client_id: c.id, client_secret: c.secret, refresh_token: t.refresh, grant_type: 'refresh_token' }, self.transport);
    }).then(function (res) {
      var d = res.data || {};
      if (d.access_token) { self._keep(d, d.refresh_token || t.refresh); return d.access_token; }
      // Revoked from the Google account; anything else is temporary.
      if (d.error === 'invalid_grant') {
        self.store.set('youtube', null);
        if (self.onSignedOut) { self.onSignedOut(); }
        throw fail('yt_signed_out', 'You were signed out of YouTube. Sign in again.', 401);
      }
      throw fail('yt_refresh', 'Could not reach your YouTube account. Try again.', res.status);
    });
  };

  YouTube.prototype.signOut = function () {
    var t = this.store.get('youtube');
    this.store.set('youtube', null);
    this.visitor = null;
    if (!t || !t.refresh) { return Promise.resolve(); }
    var done = function () {};
    return this.transport('POST', YT + '/o/oauth2/revoke?token=' + encodeURIComponent(t.refresh), {}, null).then(done, done);
  };

  YouTube.prototype._post = function (who, endpoint, body, token) {
    var self = this;
    var client = {}, k;
    for (k in CLIENTS[who]) { if (CLIENTS[who].hasOwnProperty(k)) { client[k] = CLIENTS[who][k]; } }
    client.hl = 'en';
    if (this.visitor) { client.visitorData = this.visitor; }
    var payload = { context: { client: client } };
    for (k in body) { if (body.hasOwnProperty(k)) { payload[k] = body[k]; } }
    var headers = { 'Content-Type': 'application/json' };
    if (token) { headers.Authorization = 'Bearer ' + token; }
    var url = (who === 'music' ? MUSIC : YT) + '/youtubei/v1/' + endpoint + '?prettyPrint=false';
    return this._send(url, headers, JSON.stringify(payload)).then(function (res) {
      var data = null;
      try { data = JSON.parse(res.body); } catch (e) { /* not JSON */ }
      if (res.status !== 200 || !data) { throw fail('yt_http', 'YouTube refused the request (' + res.status + ').', res.status); }
      var v = data.responseContext && data.responseContext.visitorData;
      if (v) { self.visitor = v; }
      return data;
    });
  };

  /** A TV request as the signed-in user (or anonymously), refreshing the token once. */
  YouTube.prototype._tv = function (endpoint, body) {
    var self = this;
    return this._token().then(function (token) {
      return self._post('tv', endpoint, body, token).then(null, function (err) {
        if (!token || err.status !== 401) { throw err; }
        return self._token(true).then(function (fresh) { return self._post('tv', endpoint, body, fresh); });
      });
    });
  };

  /** All tiles of a browse page, following its continuations. */
  YouTube.prototype._tiles = function (data, have) {
    var self = this;
    var all = have.concat(parseTiles(data));
    var next = find(data, 'nextContinuationData');
    if (!next || !next.continuation || all.length >= MAX_TRACKS || all.length === have.length) { return Promise.resolve(all); }
    return this._tv('browse', { continuation: next.continuation }).then(function (more) { return self._tiles(more, all); },
      function () { return all; });
  };

  YouTube.prototype.home = function () {
    return this._tv('browse', { browseId: 'FEtopics_music' }).then(function (data) { return { shelves: parseShelves(data) }; });
  };

  /** Playlists copied from BitChord on the Mac (see app.js syncBitChord). */
  YouTube.prototype._bitchord = function () { return this.store.get('bitchord') || []; };

  /** Liked Music first, then the account's playlists, then BitChord's own. */
  YouTube.prototype.playlists = function () {
    var self = this;
    var own = this._bitchord().map(function (p) {
      return { kind: 'playlist', id: 'bc:' + p.id, title: p.title, subtitle: 'BitChord · ' + BC.plural(p.tracks.length, 'song'),
        artUrl: p.tracks.length ? p.tracks[0].artUrl : null };
    });
    if (!this.signedIn()) { return Promise.resolve({ items: own, signedOut: true }); }
    var liked = { kind: 'playlist', id: 'LM', title: 'Liked Music', subtitle: 'Songs you liked', artUrl: null, liked: true };
    return this._tv('browse', { browseId: 'FEplaylist_aggregation' }).then(function (data) { return self._tiles(data, []); })
      .then(function (items) {
        var mine = items.filter(function (i) { return i.kind === 'playlist' && i.id !== 'LM' && i.id !== 'LL'; });
        return { items: [liked].concat(mine, own) };
      });
  };

  YouTube.prototype.playlist = function (id) {
    var self = this;
    var done = function (title, tracks) {
      return { id: id, title: title, trackCount: tracks.length, tracks: tracks, artUrl: tracks.length ? tracks[0].artUrl : null, liked: id === 'LM' };
    };
    if (id.indexOf('bc:') === 0) {
      var own = this._bitchord().filter(function (p) { return 'bc:' + p.id === id; })[0];
      return own ? Promise.resolve(done(own.title, own.tracks)) : Promise.reject(fail('not_found', 'That playlist is gone.'));
    }
    var load = function (list) {
      return self._tv('browse', { browseId: 'VL' + list }).then(function (data) {
        var meta = find(data, 'entityMetadataRenderer') || find(data, 'overlayPanelHeaderRenderer') || {};
        return self._tiles(data, []).then(function (items) {
          return { title: text(meta.title), tracks: items.filter(function (i) { return i.kind === 'song'; }) };
        });
      });
    };
    return load(id).then(function (p) {
      if (id !== 'LM') { return done(p.title || 'Playlist', p.tracks); }
      if (p.tracks.length) { return done('Liked Music', p.tracks); }
      // Some accounts get no Liked Music on a TV; liked videos holds the same likes.
      return load('LL').then(function (all) { return done('Liked Music', all.tracks); });
    });
  };

  YouTube.prototype.search = function (q) {
    return this._post('music', 'search', { query: q, params: SONGS_ONLY }).then(function (data) {
      return { tracks: parseSearch(data), albums: [], artists: [] };
    });
  };

  /** Stream URL for a video id, AAC first (every Samsung TV plays it). */
  YouTube.prototype.source = function (videoId) {
    var self = this;
    var ask = function () {
      return self._post('player', 'player', { videoId: videoId, contentCheckOk: true, racyCheckOk: true });
    };
    var ready = this.visitor ? Promise.resolve() : this._post('tv', 'search', { query: 'music' });
    return ready.then(ask).then(function (data) {
      if (data.playabilityStatus && data.playabilityStatus.status === 'LOGIN_REQUIRED') {
        // A stale visitor id can trip the bot check: get a new one once.
        self.visitor = null;
        return self._post('tv', 'search', { query: 'music' }).then(ask);
      }
      return data;
    }).then(function (data) {
      var status = data.playabilityStatus || {};
      var formats = (data.streamingData && data.streamingData.adaptiveFormats) || [];
      var pick = null;
      [140, 251, 250, 139].some(function (itag) {
        return formats.some(function (f) {
          if (f.itag !== itag || !f.url) { return false; }
          pick = f;
          return true;
        });
      });
      if (status.status !== 'OK' || !pick || !/^https:\/\/[^\/]+\.googlevideo\.com\//.test(pick.url)) {
        throw fail('yt_unplayable', status.reason || 'YouTube will not play this one on the TV.');
      }
      return { url: pick.url, mime: pick.mimeType.split(';')[0], format: '', expires: 0 };
    });
  };

  /** Artwork URLs: only Google's image hosts. */
  YouTube.prototype.media = function (url) {
    return typeof url === 'string' && /^https:\/\/[^\/]+\.(ytimg|googleusercontent|ggpht|gstatic)\.com\//.test(url) ? url : null;
  };

  YouTube.parseTiles = parseTiles;
  YouTube.parseShelves = parseShelves;
  YouTube.parseSearch = parseSearch;
  BC.YouTube = YouTube;
})(this);
