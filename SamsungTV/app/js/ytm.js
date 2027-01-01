/* BitChord TV: YouTube Music, asked for the way the web player (and BitChord on
 * the Mac and iPhone) asks: the WEB_REMIX client with the listener's session.
 *
 * Unofficial API. The session comes from the Mac (see app.js "link"), stays in
 * this TV's localStorage and is only sent to the TV's own relay service, which
 * forwards it to music.youtube.com. Stream URLs come from the anonymous VISIONOS
 * client. Nothing here logs. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var MUSIC = 'https://music.youtube.com';
  var TUBE = 'https://www.youtube.com';
  var RELAY = 'http://127.0.0.1:8769'; // service/service.js
  var LRCLIB = 'https://lrclib.net/api';

  var CLIENTS = {
    music: { clientName: 'WEB_REMIX', clientVersion: '1.20260707.12.00' },
    player: { clientName: 'VISIONOS', clientVersion: '1.02', deviceMake: 'Apple', deviceModel: 'RealityDevice17,1', osName: 'visionOS', osVersion: '26.5.23O471' }
  };

  // The search chips of the Mac and iPhone apps (shared SearchFilter).
  var FILTERS = [
    { id: 'all', label: BC.t('All'), params: null },
    { id: 'songs', label: BC.t('Songs'), params: 'EgWKAQIIAWoKEAkQChAFEAMQBA==' },
    { id: 'videos', label: BC.t('Videos'), params: 'EgWKAQIQAWoKEAkQChAFEAMQBA==' },
    { id: 'albums', label: BC.t('Albums'), params: 'EgWKAQIYAWoKEAkQChAFEAMQBA==' },
    { id: 'artists', label: BC.t('Artists'), params: 'EgWKAQIgAWoKEAkQChAFEAMQBA==' },
    { id: 'playlists', label: BC.t('Playlists'), params: 'EgWKAQIoAWoKEAkQChAFEAMQBA==' }
  ];

  var LIBRARY = {
    playlists: 'FEmusic_liked_playlists',
    songs: 'FEmusic_liked_videos',
    albums: 'FEmusic_liked_albums',
    artists: 'FEmusic_library_corpus_track_artists',
    subscriptions: 'FEmusic_library_corpus_artists',
    history: 'FEmusic_history'
  };

  function fail(code, message, status) { return new BC.Api.ApiError(status || 0, code, message); }

  function walk(o, key, out) {
    if (!o || typeof o !== 'object') { return out; }
    for (var k in o) {
      if (o.hasOwnProperty(k)) {
        if (k === key) { out.push(o[k]); } else { walk(o[k], key, out); }
      }
    }
    return out;
  }

  /** First value stored under `key` anywhere below `o`. */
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
    var s = '';
    for (var i = 0; t.runs && i < t.runs.length; i++) { s += t.runs[i].text || ''; }
    return s;
  }

  function seconds(label) {
    if (!/^\d+(:\d\d)+$/.test(label || '')) { return 0; }
    return label.split(':').reduce(function (a, b) { return a * 60 + (+b); }, 0);
  }

  /** The best cover (util.js); Google's photo URLs are asked for at a TV-friendly size. */
  function thumb(o) {
    return BC.bestCover(find(o, 'thumbnails'));
  }

  function pageType(endpoint) {
    var id = (endpoint && endpoint.browseId) || '';
    if (/^MPRE/.test(id)) { return 'album'; }
    if (/^(UC|MPLAUC)/.test(id)) { return 'artist'; }
    if (/^VL/.test(id)) { return 'playlist'; }
    return null;
  }

  /** Runs of a subtitle → artist, album and duration, by where each run links to. */
  function credits(runs) {
    var out = { artist: '', artistId: null, album: '', albumId: null, duration: 0 };
    var names = [], plain = [];
    for (var i = 0; i < runs.length; i++) {
      var r = runs[i], s = r.text || '';
      var b = r.navigationEndpoint && r.navigationEndpoint.browseEndpoint;
      var type = pageType(b);
      if (type === 'artist') { names.push(s); out.artistId = out.artistId || b.browseId; }
      else if (type === 'album') { out.album = s; out.albumId = b.browseId; }
      else if (seconds(s)) { out.duration = seconds(s); }
      else if (s !== ' • ') { plain.push(s); } else { plain.push('|'); }
    }
    out.artist = names.join(', ');
    if (!out.artist) {
      // Uploads and videos name the artist without a link: the first part that is not a label.
      var parts = plain.join('').split('|').filter(function (p) {
        return p && !/^(Song|Video|Album|Single|EP|Playlist|Artist|Låt|Singel|Spellista)$/.test(p);
      });
      out.artist = parts[0] || '';
    }
    return out;
  }

  function likeOf(renderer) {
    var like = find(renderer.menu, 'likeButtonRenderer');
    return like && like.likeStatus ? like.likeStatus : null;
  }

  function isVideo(renderer) {
    var type = find([renderer.overlay, renderer.navigationEndpoint, renderer.flexColumns && renderer.flexColumns[0]], 'musicVideoType');
    return !!type && type !== 'MUSIC_VIDEO_TYPE_ATV';
  }

  function song(id, title, c, art, duration) {
    return { kind: 'song', id: id, title: title, artist: c.artist, artistId: c.artistId, album: c.album, albumId: c.albumId,
      artUrl: art, duration: duration || c.duration, format: '' };
  }

  /** A row (list item): a song, or a link to an album, artist or playlist. */
  function parseRow(r) {
    var cols = r.flexColumns || [];
    var col = function (i) { var t = find(cols[i], 'text'); return (t && t.runs) || []; };
    var title = text({ runs: col(0) });
    if (!title) { return null; }
    var rest = [];
    for (var i = 1; i < cols.length; i++) {
      if (rest.length && col(i).length) { rest.push({ text: ' • ' }); }
      rest = rest.concat(col(i));
    }
    var art = thumb(r.thumbnail);
    var nav = r.navigationEndpoint && r.navigationEndpoint.browseEndpoint;
    var watch = find(r.overlay, 'watchEndpoint') || find(cols[0], 'watchEndpoint');
    var video = (r.playlistItemData && r.playlistItemData.videoId) || (!nav && watch && watch.videoId);
    if (video) {
      var fixed = r.fixedColumns ? text(find(r.fixedColumns[0], 'text')) : '';
      var t = song(video, title, credits(rest), art, seconds(fixed));
      t.setVideoId = (r.playlistItemData && r.playlistItemData.playlistSetVideoId) || null;
      t.like = likeOf(r);
      t.video = isVideo(r);
      return t;
    }
    var type = pageType(nav);
    if (!type) { return null; }
    var sub = text({ runs: rest });
    if (type === 'artist') { return { kind: 'artist', id: nav.browseId, title: title, subtitle: sub, artUrl: art }; }
    return { kind: type, id: type === 'playlist' ? nav.browseId.slice(2) : nav.browseId, title: title, subtitle: sub, artUrl: art };
  }

  /** A card (two-row item). */
  function parseCard(r) {
    var title = text(r.title);
    var runs = (r.subtitle && r.subtitle.runs) || [];
    var art = thumb(r.thumbnailRenderer);
    var nav = r.navigationEndpoint || {};
    if (nav.watchEndpoint && nav.watchEndpoint.videoId) {
      var t = song(nav.watchEndpoint.videoId, title, credits(runs), art, 0);
      t.video = isVideo(r);
      return t;
    }
    var sub = text(r.subtitle);
    var type = pageType(nav.browseEndpoint);
    if (type === 'playlist') { return { kind: 'playlist', id: nav.browseEndpoint.browseId.slice(2), title: title, subtitle: sub, artUrl: art }; }
    if (type) { return { kind: type, id: nav.browseEndpoint.browseId, title: title, subtitle: sub, artUrl: art }; }
    var mix = nav.watchPlaylistEndpoint || nav.watchEndpoint;
    return mix && mix.playlistId ? { kind: 'playlist', id: mix.playlistId, title: title, subtitle: sub, artUrl: art } : null;
  }

  function parseQueueRow(r) {
    var by = (r.longBylineText && r.longBylineText.runs) || [];
    var watch = r.navigationEndpoint && r.navigationEndpoint.watchEndpoint;
    if (!r.videoId) { return null; }
    var t = song(r.videoId, text(r.title), credits(by), thumb(r.thumbnail), seconds(text(r.lengthText)));
    var type = find(watch, 'musicVideoType');
    t.video = !!type && type !== 'MUSIC_VIDEO_TYPE_ATV';
    return t;
  }

  /** Every item below `node`, in page order. */
  function parseItems(node, out) {
    out = out || [];
    if (!node || typeof node !== 'object') { return out; }
    for (var k in node) {
      if (!node.hasOwnProperty(k)) { continue; }
      var item = k === 'musicResponsiveListItemRenderer' ? parseRow(node[k]) :
        k === 'musicTwoRowItemRenderer' ? parseCard(node[k]) :
          k === 'playlistPanelVideoRenderer' ? parseQueueRow(node[k]) : undefined;
      if (item === undefined) { if (k !== 'menu') { parseItems(node[k], out); } } else if (item) { out.push(item); }
    }
    return out;
  }

  function tokenIn(node) {
    var next = find(node, 'nextContinuationData');
    if (next && next.continuation) { return next.continuation; }
    var command = find(find(node, 'continuationItemRenderer'), 'continuationCommand');
    return command ? command.token : null;
  }

  var SHELVES = ['musicCarouselShelfRenderer', 'musicShelfRenderer', 'musicPlaylistShelfRenderer', 'gridRenderer'];

  /** Titled groups of items, in page order. */
  function parseShelves(node, out) {
    out = out || [];
    if (!node || typeof node !== 'object') { return out; }
    for (var k in node) {
      if (!node.hasOwnProperty(k)) { continue; }
      if (SHELVES.indexOf(k) < 0) { parseShelves(node[k], out); continue; }
      var shelf = node[k];
      var head = shelf.header || {};
      var title = text(shelf.title) || text(find(head, 'title'));
      var items = parseItems(shelf.contents || shelf.items);
      var more = find(head, 'moreContentButton') || shelf.bottomEndpoint || null;
      var browse = more && find(more, 'browseEndpoint');
      if (items.length) {
        out.push({ title: title, items: items, playlist: k === 'musicPlaylistShelfRenderer',
          more: browse ? { id: browse.browseId, params: browse.params || null } : null });
      }
    }
    return out;
  }

  function parseChips(data) {
    return walk(data, 'chipCloudChipRenderer', []).map(function (c) {
      var b = c.navigationEndpoint && c.navigationEndpoint.browseEndpoint;
      return b && b.params ? { title: text(c.text), params: b.params } : null;
    }).filter(function (c) { return !!c; });
  }

  /** An album, playlist or artist page. */
  function parsePage(data, id) {
    var head = find(data, 'musicResponsiveHeaderRenderer') || find(data, 'musicImmersiveHeaderRenderer') ||
      find(data, 'musicVisualHeaderRenderer') || find(data, 'musicDetailHeaderRenderer') || find(data, 'musicHeaderRenderer') || {};
    var editable = !!find(data, 'musicEditablePlaylistDetailHeaderRenderer');
    var type = /^MPRE/.test(id) ? 'album' : /^(UC|MPLAUC)/.test(id) ? 'artist' : /^VL/.test(id) ? 'playlist' : 'list';
    var shelves = parseShelves(data.contents);
    var tracks = [], rest = [];
    for (var i = 0; i < shelves.length; i++) {
      var songs = shelves[i].items.filter(function (x) { return x.kind === 'song'; });
      // A playlist's or album's own list; its other shelves are suggestions.
      var own = (type === 'playlist' && shelves[i].playlist) || (type === 'album' && !tracks.length && songs.length);
      if (own || (type === 'artist' && !tracks.length && songs.length && !shelves[i].items[0].video)) {
        tracks = songs;
        if (type === 'artist') { rest.push(shelves[i]); }
      } else if (type !== 'playlist') { rest.push(shelves[i]); }
    }
    var owner = credits(((head.straplineTextOne || {}).runs) || []);
    var art = thumb(head.thumbnail || head.foregroundThumbnail);
    if (type === 'album') {
      tracks.forEach(function (t, n) {
        if (!t.artist) { t.artist = owner.artist; t.artistId = owner.artistId; }
        t.artUrl = t.artUrl || art;
        t.album = text(head.title); t.albumId = id;
        t.trackNumber = n + 1;
      });
    }
    var button = null;
    (head.buttons || []).forEach(function (b) { if (b.toggleButtonRenderer) { button = b.toggleButtonRenderer; } });
    var listId = find(head.buttons, 'watchPlaylistEndpoint') || find(head.buttons, 'watchEndpoint') || find(data.microformat, 'urlCanonical');
    var subscribe = find(head.subscriptionButton, 'subscribeButtonRenderer');
    var sectionList = find(data, 'musicPlaylistShelfRenderer') || find(data.contents, 'sectionListRenderer') || {};
    return {
      id: id, type: type, title: text(head.title) || '',
      subtitle: [owner.artist, text(head.subtitle), text(head.secondSubtitle)].filter(function (x) { return !!x; }).join(' • '),
      artistId: owner.artistId,
      description: text(find(head.description, 'description') || head.description),
      artUrl: art || (tracks.length ? tracks[0].artUrl : null),
      editable: editable,
      playlistId: (listId && listId.playlistId) || (type === 'playlist' ? id.slice(2) : null),
      saved: button ? !!button.isToggled : null,
      channelId: subscribe ? subscribe.channelId : null,
      subscribed: subscribe ? !!subscribe.subscribed : null,
      tracks: tracks, shelves: rest,
      // Only a playlist's own shelf pages on; anything else would be suggestions.
      continuation: type === 'playlist' ? tokenIn(sectionList.contents ? sectionList : data.continuationContents) : null
    };
  }

  function parseSearch(data) {
    var out = { tracks: [], videos: [], albums: [], artists: [], playlists: [], continuation: tokenIn(data) };
    var seen = {};
    parseItems(data).forEach(function (x) {
      if (seen[x.kind + x.id]) { return; }
      seen[x.kind + x.id] = true;
      (x.kind === 'song' ? (x.video ? out.videos : out.tracks) : out[x.kind + 's']).push(x);
    });
    return out;
  }

  /** "[mm:ss.xx] words" lines. */
  function parseLrc(body) {
    var lines = [];
    String(body || '').split('\n').forEach(function (raw) {
      var m = /^((?:\[\d+:\d+(?:[.:]\d+)?\])+)(.*)$/.exec(raw.replace(/\r/g, ''));
      if (!m) { return; }
      var words = m[2].replace(/<\d+:\d+(?:\.\d+)?>/g, '').replace(/^\s+|\s+$/g, '');
      (m[1].match(/\d+:\d+(?:[.:]\d+)?/g) || []).forEach(function (stamp) {
        var p = stamp.split(':');
        lines.push({ t: (+p[0]) * 60 + parseFloat(p[1] + (p[2] ? '.' + p[2] : '')), text: words });
      });
    });
    return lines.sort(function (a, b) { return a.t - b.t; });
  }

  function xhrTransport(method, url, headers, body) {
    return new Promise(function (resolve, reject) {
      var x = new XMLHttpRequest();
      x.open(method, url, true);
      x.timeout = 25000;
      for (var k in headers) { if (headers.hasOwnProperty(k)) { x.setRequestHeader(k, headers[k]); } }
      x.onload = function () {
        var fresh = null;
        try { if (url.indexOf(RELAY) === 0 && /x-bc-set-cookie/i.test(x.getAllResponseHeaders())) { fresh = JSON.parse(x.getResponseHeader('X-BC-Set-Cookie')); } } catch (e) { /* none */ }
        resolve({ status: x.status, body: x.responseText, setCookie: fresh });
      };
      x.onerror = function () { reject(fail('network', 'No connection. Check the TV\'s internet.')); };
      x.ontimeout = function () { reject(fail('timeout', 'YouTube Music did not answer in time.')); };
      x.send(body);
    });
  }

  /**
   * @param options.store       BC.Settings; the session lives under 'session'
   * @param options.transport   (method, url, headers, body) -> Promise<{status, body, setCookie}>
   * @param options.startRelay  asks Tizen to start the relay service
   */
  function YouTube(options) {
    this.store = options.store;
    this.transport = options.transport || xhrTransport;
    this.startRelay = options.startRelay || null;
    this.wait = options.wait || function (ms) { return new Promise(function (r) { setTimeout(r, ms); }); };
    this.visitor = null;
    this.ready = null;
    this.onSignedOut = null;
    this.random = options.random || function (n) {
      var out = new Uint8Array(n);
      root.crypto.getRandomValues(out);
      return out;
    };
    // Kept apart from the settings: covers are big, the session is rewritten often.
    this.extrasStore = options.extras ||
      (root.localStorage ? new BC.Settings(root.localStorage, 'bitchord.tv.extras.v1') : options.store);
  }

  YouTube.prototype.signedIn = function () {
    var s = this.store.get('session');
    return !!(s && s.cookie);
  };

  /** null removes the session and everything copied from the Mac from this TV.
   * It does not sign out at Google: that would end the Mac's session too. */
  YouTube.prototype.setSession = function (session) {
    var cookie = session && session.cookie;
    this.store.set('session', cookie ? { cookie: cookie, authUser: session.authUser || '0', pageId: session.pageId || null } : null);
    this.visitor = null;
    if (!cookie) { this.setExtras(null); }
  };

  /** Make sure the relay answers; it is started by the app and may take a moment. */
  YouTube.prototype.helper = function () {
    var self = this;
    var tries = 20;
    var ping = function () {
      return self.transport('GET', RELAY + '/ping', {}, null).then(function (p) { return p.status === 200; }, function () { return false; })
        .then(function (up) {
          if (up) { return true; }
          if (--tries <= 0) { self.ready = null; throw fail('helper', 'The TV helper did not start. Close BitChord and open it again.'); }
          return self.wait(400).then(ping);
        });
    };
    if (!this.ready) { this.ready = Promise.resolve(this.startRelay && this.startRelay()).then(ping); }
    return this.ready;
  };

  /** A request to the relay itself (the link endpoints). */
  YouTube.prototype.local = function (method, path, body) {
    var self = this;
    return this.helper().then(function () {
      return self.transport(method, RELAY + path, body ? { 'Content-Type': 'application/json' } : {}, body ? JSON.stringify(body) : null);
    }).then(function (res) {
      var data = null;
      try { data = JSON.parse(res.body); } catch (e) { /* not JSON */ }
      if (res.status !== 200 || !data) { throw fail('helper', 'The TV helper refused the request.', res.status); }
      return data;
    });
  };

  YouTube.prototype._keepCookies = function (fresh) {
    var s = this.store.get('session');
    if (!s || !fresh || !fresh.length) { return; }
    var jar = {}, order = [];
    s.cookie.split(';').concat(fresh).forEach(function (pair) {
      var i = pair.indexOf('=');
      if (i < 1) { return; }
      var name = pair.slice(0, i).replace(/^\s+/, ''), value = pair.slice(i + 1);
      if (!jar.hasOwnProperty(name)) { order.push(name); }
      jar[name] = value;
    });
    s.cookie = order.map(function (n) { return n + '=' + jar[n]; }).join('; ');
    this.store.set('session', s);
  };

  YouTube.prototype._post = function (who, endpoint, body) {
    var self = this;
    var client = {}, k;
    for (k in CLIENTS[who]) { if (CLIENTS[who].hasOwnProperty(k)) { client[k] = CLIENTS[who][k]; } }
    client.hl = BC.lang;
    if (this.visitor) { client.visitorData = this.visitor; }
    var payload = { context: { client: client } };
    for (k in body) { if (body.hasOwnProperty(k)) { payload[k] = body[k]; } }
    var headers = { 'Content-Type': 'application/json' };
    if (this.visitor) { headers['X-Goog-Visitor-Id'] = this.visitor; }
    var session = who === 'music' ? this.store.get('session') : null;
    if (session) {
      headers['X-BC-Cookie'] = session.cookie;
      headers['X-BC-AuthUser'] = session.authUser || '0';
      if (session.pageId) { headers['X-BC-PageId'] = session.pageId; }
    }
    var url = (who === 'music' ? MUSIC : TUBE) + '/youtubei/v1/' + endpoint + '?prettyPrint=false';
    return this.helper().then(function () {
      return self.transport('POST', RELAY + '/yt?url=' + encodeURIComponent(url), headers, JSON.stringify(payload));
    }).then(function (res) {
      var data = null;
      try { data = JSON.parse(res.body); } catch (e) { /* not JSON */ }
      var out = session && (res.status === 401 || (res.status === 200 && data && loggedOut(data)));
      if (out) {
        if (self.onSignedOut) { self.onSignedOut(); }
        throw fail('yt_signed_out', 'The YouTube Music sign-in has expired. Send it again from your Mac.', 401);
      }
      if (res.status !== 200 || !data) { throw fail('yt_http', BC.t('YouTube Music refused the request ({0}).', res.status), res.status); }
      var v = data.responseContext && data.responseContext.visitorData;
      if (v) { self.visitor = v; }
      self._keepCookies(res.setCookie);
      return data;
    }, function (err) {
      if (err && (err.code === 'network' || err.code === 'timeout')) { self.ready = null; } // the helper may have been stopped
      throw err;
    });
  };

  function loggedOut(data) {
    var params = walk(data.responseContext, 'params', []);
    return params.some(function (list) {
      return list && list.some && list.some(function (p) { return p.key === 'logged_in' && p.value === '0'; });
    });
  }

  YouTube.prototype._browse = function (id, params) {
    var body = { browseId: id };
    if (params) { body.params = params; }
    return this._post('music', 'browse', body);
  };

  // ---- BitChord's own extras ---------------------------------------------------

  /** Pins, track sorting, covers and imported playlists, as the Mac last sent them. */
  YouTube.prototype.extras = function () {
    var e = this.extrasStore.get('extras') || {};
    return { pins: e.pins || [], homePins: e.homePins || [], sorts: e.sorts || {}, covers: e.covers || {}, playlists: e.playlists || [] };
  };

  /** Each part that is present replaces the old copy, so removals carry over. */
  YouTube.prototype.setExtras = function (next) {
    if (!next) { this.extrasStore.set('extras', null); return; }
    var e = this.extras();
    ['pins', 'homePins', 'sorts', 'covers', 'playlists'].forEach(function (k) {
      if (next[k]) { e[k] = next[k]; }
    });
    this.extrasStore.set('extras', e);
  };

  function bare(id) { return String(id).replace(/^VL/, ''); }

  function cover(extras, id, fallback) {
    var data = extras.covers[bare(id)];
    return data ? 'data:image/jpeg;base64,' + data : fallback;
  }

  /** Playlist items wear the covers chosen on the Mac or iPhone. */
  YouTube.prototype._dress = function (items) {
    var extras = this.extras();
    items.forEach(function (x) {
      if (x.kind === 'playlist') { x.artUrl = cover(extras, x.id, x.artUrl); }
    });
    return items;
  };

  /**
   * The playlists in the order BitChord shows them: pinned to Home, Liked Music,
   * pinned to the Library, the account's own order, then imported ones.
   */
  YouTube.prototype._arrange = function (all) {
    var self = this;
    var extras = this.extras();
    var byId = {}, order = [], first = [], used = {}, others = [];
    var add = function (p) { if (!byId[p.id]) { byId[p.id] = p; order.push(p.id); } };
    all.forEach(function (x) { if (x.kind === 'playlist') { add(x); } else { others.push(x); } });
    add({ kind: 'playlist', id: 'LM', title: BC.t('Liked Music'), subtitle: BC.t('Playlist'), artUrl: null });
    var put = function (id) { if (byId[id] && !used[id]) { used[id] = true; first.push(byId[id]); } };
    extras.homePins.forEach(function (pin) {
      if (pin.kind !== 'playlist') { return; }
      var id = bare(pin.id);
      if (!byId[id]) { byId[id] = { kind: 'playlist', id: id, title: pin.title, subtitle: pin.subtitle || '', artUrl: self.media(pin.artworkUrl) }; }
      put(id);
    });
    put('LM');
    extras.pins.forEach(function (id) { put(bare(id)); });
    order.forEach(put);
    var local = extras.playlists.map(function (p) {
      return { kind: 'playlist', id: 'bc:' + p.id, title: p.title, subtitle: 'BitChord',
        artUrl: (p.tracks[0] && p.tracks[0].artUrl) || null };
    });
    return this._dress(first.concat(local)).concat(others);
  };

  function sortTracks(list, how) {
    var text = function (a, b) { return String(a).localeCompare(String(b)); };
    var out = list.slice();
    if (how === 'reversed') { return out.reverse(); }
    if (how === 'title') { out.sort(function (a, b) { return text(a.title, b.title); }); }
    if (how === 'artist') { out.sort(function (a, b) { return text(a.artist, b.artist) || text(a.title, b.title); }); }
    if (how === 'album') {
      out.sort(function (a, b) {
        if (a.album === b.album) { return text(a.title, b.title); }
        return !a.album ? 1 : !b.album ? -1 : text(a.album, b.album);
      });
    }
    if (how === 'duration') { out.sort(function (a, b) { return a.duration - b.duration; }); }
    return out;
  }

  // ---- the link to the Mac -----------------------------------------------------

  var LETTERS = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no 0/O or 1/I

  /** Opens the TV's short-lived listener. Resolves to {code, secret}. */
  YouTube.prototype.startLink = function () {
    var bytes = this.random(28), code = '', secret = '';
    for (var i = 0; i < 12; i++) { code += LETTERS.charAt(bytes[i] % 32); }
    for (var j = 12; j < 28; j++) { secret += LETTERS.charAt(bytes[j] % 32); }
    return this.local('POST', '/link/start', { code: code, secret: secret }).then(function () { return { code: code, secret: secret }; });
  };

  /** 'waiting', 'done' (session and extras are now stored), 'expired', 'failed' or 'none'. */
  YouTube.prototype.pollLink = function (link) {
    var self = this;
    return this.local('GET', '/link/result?secret=' + link.secret).then(function (res) {
      var p = res.payload;
      if (res.state !== 'done' || !p) { return res.state; }
      if (p.session) {
        self.setExtras(null); // another account's pins and covers must not stay
        self.setSession(p.session);
      }
      if (p.extras) { self.setExtras(p.extras); }
      return 'done';
    });
  };

  YouTube.prototype.stopLink = function (link) {
    return this.local('GET', '/link/stop?secret=' + link.secret).then(null, function () {});
  };

  // ---- reading ----------------------------------------------------------------

  YouTube.prototype.home = function (params) {
    var self = this;
    return this._browse('FEmusic_home', params).then(function (data) {
      var shelves = parseShelves(data.contents);
      shelves.forEach(function (shelf) { self._dress(shelf.items); });
      return { chips: parseChips(data), shelves: shelves, continuation: tokenIn(find(data.contents, 'sectionListRenderer')) };
    });
  };

  /** The next page of a home feed, library grid, playlist or search. */
  YouTube.prototype.more = function (token, endpoint) {
    return this._post('music', endpoint || 'browse', { continuation: token }).then(function (data) {
      var from = data.continuationContents || data.onResponseReceivedActions || data;
      return { items: parseItems(from), shelves: parseShelves(from), continuation: tokenIn(from) };
    });
  };

  /** One whole library tab: {items}. Playlists come in BitChord's order. */
  YouTube.prototype.library = function (kind) {
    var self = this;
    var out = [], seen = {}, pages = 0;
    var add = function (items) {
      items.forEach(function (x) {
        // Podcast queues are not playable here; rows can repeat across sections.
        if (x.kind === 'playlist' && (x.id === 'SE' || x.id === 'RDPN')) { return; }
        if (!seen[x.kind + x.id]) { seen[x.kind + x.id] = true; out.push(x); }
      });
    };
    var done = function () { return { items: kind === 'playlists' ? self._arrange(out) : out, continuation: null }; };
    var step = function (token) {
      if (!token || ++pages > 30) { return Promise.resolve(done()); }
      return self.more(token).then(function (res) { add(res.items); return res.items.length ? step(res.continuation) : done(); });
    };
    return this._browse(LIBRARY[kind]).then(function (data) {
      add(parseItems(data.contents));
      return step(tokenIn(data.contents));
    });
  };

  /** Every item behind a continuation token; used for Play on long lists. */
  YouTube.prototype.rest = function (token, onPage) {
    var self = this;
    var pages = 0;
    var step = function (next) {
      if (!next || ++pages > 200) { return Promise.resolve(); }
      return self.more(next).then(function (res) {
        var songs = res.items.filter(function (x) { return x.kind === 'song'; });
        if (!songs.length || onPage(songs, res.continuation) === false) { return null; }
        return step(res.continuation);
      });
    };
    return step(token);
  };

  /** An album, artist or playlist page, with the Mac's cover and track sorting. */
  YouTube.prototype.page = function (id, params) {
    var self = this;
    var extras = this.extras();
    var key = bare(id);
    if (/^bc:/.test(key)) {
      var mine = extras.playlists.filter(function (p) { return 'bc:' + p.id === key; })[0];
      if (!mine) { return Promise.reject(fail('not_found', 'That playlist is no longer on this TV.', 404)); }
      var tracks = sortTracks(mine.tracks, extras.sorts[id]);
      return Promise.resolve({ id: id, type: 'playlist', title: mine.title, subtitle: BC.plural(tracks.length, 'song'),
        artUrl: cover(extras, mine.id, (mine.tracks[0] && mine.tracks[0].artUrl) || null), tracks: tracks, shelves: [], continuation: null });
    }
    return this._browse(id, params).then(function (data) {
      var page = parsePage(data, id);
      page.shelves.forEach(function (shelf) { self._dress(shelf.items); });
      if (page.type !== 'playlist') { return page; }
      page.artUrl = cover(extras, id, page.artUrl);
      var how = extras.sorts[id];
      if (!how) { return page; }
      // A sorted list has to be complete before it can be shown.
      return self.rest(page.continuation, function (songs) { page.tracks = page.tracks.concat(songs); return page.tracks.length < 3000; })
        .then(function () {
          page.tracks = sortTracks(page.tracks, how);
          page.continuation = null;
          return page;
        });
    });
  };

  YouTube.prototype.search = function (q, filter) {
    var params = null;
    FILTERS.forEach(function (f) { if (f.id === filter) { params = f.params; } });
    var body = { query: q };
    if (params) { body.params = params; }
    var self = this;
    return this._post('music', 'search', body).then(function (data) {
      var found = parseSearch(data);
      self._dress(found.playlists);
      return found;
    });
  };

  YouTube.prototype.suggestions = function (q) {
    return this._post('music', 'music/get_search_suggestions', { input: q }).then(function (data) {
      return walk(data, 'searchSuggestionRenderer', []).map(function (s) { return text(s.suggestion); }).slice(0, 6);
    });
  };

  /** The autoplay queue YouTube Music builds from a song (music videos left out). */
  YouTube.prototype.radio = function (videoId) {
    return this._post('music', 'next', { videoId: videoId, playlistId: 'RDAMVM' + videoId, isAudioOnly: true }).then(function (data) {
      return parseItems(data).filter(function (x) { return x.kind === 'song' && !x.video && x.id !== videoId; });
    });
  };

  /** A mix or radio card: its queue. */
  YouTube.prototype.mix = function (playlistId) {
    return this._post('music', 'next', { playlistId: playlistId, isAudioOnly: true }).then(function (data) {
      return parseItems(data).filter(function (x) { return x.kind === 'song'; });
    });
  };

  // ---- writing ----------------------------------------------------------------

  YouTube.prototype._write = function (endpoint, body) {
    if (!this.signedIn()) { return Promise.reject(fail('yt_signed_out', 'Link your Mac to do this.')); }
    return this._post('music', endpoint, body).then(function (data) {
      if (data.status && data.status !== 'STATUS_SUCCEEDED') { throw fail('yt_refused', 'YouTube Music refused the change.'); }
      return data;
    });
  };

  YouTube.prototype.like = function (videoId, on) {
    return this._write(on ? 'like/like' : 'like/removelike', { target: { videoId: videoId } });
  };

  YouTube.prototype.save = function (playlistId, on) {
    return this._write(on ? 'like/like' : 'like/removelike', { target: { playlistId: playlistId } });
  };

  YouTube.prototype.subscribe = function (channelId, on) {
    return this._write(on ? 'subscription/subscribe' : 'subscription/unsubscribe', { channelIds: [channelId] });
  };

  YouTube.prototype.addToPlaylist = function (playlistId, videoId) {
    return this._write('browse/edit_playlist', { playlistId: playlistId, actions: [{ action: 'ACTION_ADD_VIDEO', addedVideoId: videoId }] });
  };

  YouTube.prototype.removeFromPlaylist = function (playlistId, setVideoId, videoId) {
    return this._write('browse/edit_playlist', { playlistId: playlistId, actions: [{ action: 'ACTION_REMOVE_VIDEO', setVideoId: setVideoId, removedVideoId: videoId }] });
  };

  YouTube.prototype.createPlaylist = function (title, videoId) {
    return this._write('playlist/create', { title: title, description: '', privacyStatus: 'PRIVATE', videoIds: videoId ? [videoId] : [] }).then(function (data) {
      var id = find(data, 'playlistId');
      if (!id) { throw fail('yt_refused', 'YouTube Music refused the change.'); }
      return id;
    });
  };

  /** Whether playlists can be created, renamed and deleted with this sign-in. */
  YouTube.prototype.canManage = function () { return this.signedIn(); };

  YouTube.prototype.renamePlaylist = function (playlistId, title) {
    return this._write('browse/edit_playlist', { playlistId: playlistId, actions: [{ action: 'ACTION_SET_PLAYLIST_NAME', playlistName: title }] });
  };

  YouTube.prototype.deletePlaylist = function (playlistId) {
    return this._write('playlist/delete', { playlistId: playlistId });
  };

  // ---- playing ----------------------------------------------------------------

  /** Synced lyrics from LRCLIB, else the plain lyrics YouTube Music shows. */
  YouTube.prototype.lyrics = function (videoId, track) {
    var self = this;
    var ask = function (path) {
      return self.transport('GET', LRCLIB + path, {}, null).then(function (res) {
        try { return res.status === 200 ? JSON.parse(res.body) : null; } catch (e) { return null; }
      }, function () { return null; });
    };
    var synced = function (hit) {
      var lines = hit ? parseLrc(hit.syncedLyrics) : [];
      return lines.length ? { synced: true, lines: lines, source: 'LRCLIB' } : null;
    };
    var plain = function () {
      return self._post('music', 'next', { videoId: videoId, isAudioOnly: true }).then(function (data) {
        var id = walk(data, 'browseId', []).filter(function (b) { return /^MPLY/.test(b); })[0];
        return id ? self._browse(id) : null;
      }).then(function (data) {
        var shelf = data && find(data, 'musicDescriptionShelfRenderer');
        var lines = shelf ? text(shelf.description).split(/\r?\n/).map(function (l) { return { t: 0, text: l }; }) : [];
        return { synced: false, lines: lines, source: 'YouTube Music' };
      });
    };
    if (!track) { return plain(); }
    var name = String(track.title).replace(/\s*[\(\[](feat|ft|official|with)[^\)\]]*[\)\]]/ig, '');
    var artist = String(track.artist).split(/,| & /)[0];
    var query = 'track_name=' + encodeURIComponent(name) + '&artist_name=' + encodeURIComponent(artist);
    return ask('/get?' + query + (track.album ? '&album_name=' + encodeURIComponent(track.album) : '') + (track.duration ? '&duration=' + track.duration : ''))
      .then(function (hit) {
        return synced(hit) || ask('/search?' + query).then(function (list) {
          var close = (list || []).filter(function (x) {
            return x.syncedLyrics && (!track.duration || Math.abs(x.duration - track.duration) <= 3);
          })[0];
          return synced(close) || plain();
        });
      });
  };

  /** Forget the visitor id, so the next stream address is a fresh one. */
  YouTube.prototype.renew = function () { this.visitor = null; };

  /** Stream URL for a video id, AAC first (every Samsung TV plays it). */
  YouTube.prototype.source = function (videoId) {
    var self = this;
    var ask = function () {
      return self._post('player', 'player', { videoId: videoId, contentCheckOk: true, racyCheckOk: true });
    };
    var visitor = function () { return self._post('music', 'search', { query: 'music' }); };
    var ready = this.visitor ? Promise.resolve() : visitor();
    return ready.then(ask).then(function (data) {
      if (data.playabilityStatus && data.playabilityStatus.status === 'LOGIN_REQUIRED') {
        // A stale visitor id can trip the bot check: get a new one once.
        self.visitor = null;
        return visitor().then(ask);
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
      var out = { url: pick.url, mime: pick.mimeType.split(';')[0], format: '', expires: 0 };
      if (out.mime === 'audio/mp4' && pick.initRange && pick.indexRange) {
        out.type = pick.mimeType;
        out.initEnd = +pick.initRange.end;
        out.indexEnd = +pick.indexRange.end;
        out.segments = function (from, to) {
          return RELAY + '/media?range=' + from + '-' + to + '&url=' + encodeURIComponent(pick.url);
        };
      }
      return out;
    });
  };

  /** Artwork: Google's image hosts, or a cover copied from the Mac. */
  YouTube.prototype.media = function (url) {
    if (typeof url !== 'string') { return null; }
    return /^https:\/\/[^\/]+\.(ytimg|googleusercontent|ggpht|gstatic)\.com\//.test(url) || /^data:image\/jpeg;base64,/.test(url) ? url : null;
  };

  // ---- "Link with your Mac" (the setup screen) ----------------------------------

  var linking = null;
  var Link = {
    /** @param o {youtube, done, status, box, code} from the setup screen */
    start: function (o) {
      Link.stop();
      var run = linking = { youtube: o.youtube, link: null, timer: null };
      var say = function (text) { o.status.textContent = text; };
      var end = function (text) {
        if (linking !== run) { return; }
        o.box.hidden = true;
        say(text);
        Link.stop();
      };
      var poll = function () {
        if (linking !== run) { return; }
        o.youtube.pollLink(run.link).then(function (state) {
          if (linking !== run) { return; }
          if (state === 'waiting') { run.timer = setTimeout(poll, 1500); return; }
          if (state === 'done') { linking = null; o.box.hidden = true; say(''); o.done(); return; }
          end(state === 'failed' ? BC.t('Too many wrong codes. Choose Link with your Mac again.')
            : BC.t('The code has expired. Choose Link with your Mac again.'));
        }, function (err) { end(err.message); });
      };
      say(BC.t('Starting…'));
      o.youtube.startLink().then(function (link) {
        if (linking !== run) { o.youtube.stopLink(link); return; }
        run.link = link;
        o.code.textContent = link.code.replace(/(.{4})(?=.)/g, '$1 ');
        o.box.hidden = false;
        say(BC.t('Waiting for your Mac…'));
        run.timer = setTimeout(poll, 1500);
      }, function (err) { end(err.message); });
    },
    stop: function () {
      var run = linking;
      linking = null;
      if (!run) { return; }
      clearTimeout(run.timer);
      if (run.link) { run.youtube.stopLink(run.link); }
    }
  };
  BC.Link = Link;

  YouTube.FILTERS = FILTERS;
  YouTube.sortTracks = sortTracks;
  YouTube.parseItems = parseItems;
  YouTube.parseShelves = parseShelves;
  YouTube.parsePage = parsePage;
  YouTube.parseSearch = parseSearch;
  YouTube.parseChips = parseChips;
  YouTube.parseLrc = parseLrc;
  BC.YouTube = YouTube;
})(this);
