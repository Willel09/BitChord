/* BitChord TV: animated covers ("canvas"), a muted loop over the Now Playing art.
 *
 * Catalogues and matching follow the Mac and iPhone apps (shared/data/canvas and
 * CanvasCandidateMatcher.swift): Apple Music motion artwork, then the community
 * index. Other catalogues need an account the TV does not have, or their public token
 * no longer works. Requests go through the TV's relay (GET /web).
 *
 * The music comes first: the video starts only once audio is playing, and if the
 * TV pauses or stalls the audio because of it, covers switch themselves off. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var RELAY = 'http://127.0.0.1:8769';
  var AMP = 'https://amp-api.music.apple.com/v1/catalog/us';
  var APPLE = 'https://music.apple.com';
  var COMMUNITY = 'https://vivimusicanvas.mkmdevilmi.workers.dev/canvas.json';
  var CLIP = /^https:\/\/(mvod\.itunes\.apple\.com|vivimusicanvas\.mkmdevilmi\.workers\.dev)\//;
  var HIT_MS = 7 * 86400000, MISS_MS = 6 * 3600000, CAPACITY = 100;

  // ---- normalisation and matching -----------------------------------------

  var FOLDS = [[/[àáâãäåāăą]/g, 'a'], [/[èéêëēĕėęě]/g, 'e'], [/[ìíîïĩīĭįı]/g, 'i'], [/[òóôõöōŏőø]/g, 'o'],
    [/[ùúûüũūŭůűų]/g, 'u'], [/[ýÿŷ]/g, 'y'], [/[çćĉċč]/g, 'c'], [/[ñńņň]/g, 'n'], [/æ/g, 'ae'], [/œ/g, 'oe'],
    [/ß/g, 'ss'], [/ł/g, 'l'], [/[đð]/g, 'd'], [/þ/g, 'th']];
  var PUNCT = /[\s!-\/:-@\[-\x60{-~\u00a1-\u00bf\u2000-\u206f\u3000-\u303f\uff00-\uff0f]+/g;
  var HARD = ['live', 'remix', 'acoustic', 'instrumental', 'spedup', 'slowed', 'karaoke'];
  var SOFT = ['remaster', 'edit', 'radioedit', 'mono', 'stereo', 'deluxe', 'extended', 'version'];
  var TAGS = { remixes: 'remix', rmx: 'remix', rmxed: 'remix', unplugged: 'acoustic', stripped: 'acoustic',
    instr: 'instrumental', sped: 'spedup', remastered: 'remaster', remastering: 'remaster', edits: 'edit' };

  function trim(s) { return String(s || '').replace(/^\s+|\s+$/g, ''); }

  function normalize(raw) {
    var s = String(raw || '').toLowerCase();
    FOLDS.forEach(function (f) { s = s.replace(f[0], f[1]); });
    return trim(s.replace(PUNCT, ' '));
  }

  function splitArtists(raw) {
    return String(raw || '').split(/\s*,\s*|\s*&\s*|\s*×\s*|\s+x\s+|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+|\s+with\s+/i)
      .map(normalize).filter(Boolean);
  }

  /** YouTube Music packaging that catalogue searches never see. */
  function clean(s) {
    var out = String(s || '')
      .replace(/\((?:from|official|lyrical|video|audio)[^)]*\)|\[[^\]]*\]|\b(?:official (?:video|audio|music video)|lyrical|full song|4k video)\b/ig, ' ')
      .split(' | ')[0];
    return trim(out.replace(/\s+/g, ' ').replace(/ - Topic$/, '')) || String(s || '');
  }

  function merged(s) {
    return normalize(s).replace(/sped up/g, 'spedup').replace(/slowed down|slowed and reverb/g, 'slowed')
      .replace(/radio edit/g, 'radioedit');
  }

  function comparisonTitle(raw) {
    var s = String(raw || '').toLowerCase().replace(/\([^)]*\)|\[[^\]]*\]|\{[^}]*\}/g, ' ')
      .replace(/\s+(?:feat|ft|featuring)\.?[\s:].*$/, '');
    return merged(s);
  }

  function tags(raw, wanted) {
    var out = [];
    merged(raw).split(' ').forEach(function (w) {
      var t = TAGS.hasOwnProperty(w) ? TAGS[w] : w;
      if (wanted.indexOf(t) >= 0 && out.indexOf(t) < 0) { out.push(t); }
    });
    return out.sort();
  }

  function keysMatch(a, b) {
    if (!a || !b || a === b) { return a === b; }
    var shorter = a.length <= b.length ? a : b, longer = shorter === a ? b : a;
    if (longer.indexOf(shorter + ' ') !== 0) { return false; }
    var word = longer.slice(shorter.length + 1).split(' ')[0];
    var t = TAGS.hasOwnProperty(word) ? TAGS[word] : word;
    return HARD.indexOf(t) >= 0 || SOFT.indexOf(t) >= 0;
  }

  function difference(a, b) {
    return a.filter(function (x) { return b.indexOf(x) < 0; }).concat(b.filter(function (x) { return a.indexOf(x) < 0; }));
  }

  /** CanvasCandidateMatcher.evaluate: may this clip be shown for this song? */
  function accepts(query, c) {
    if (c.title === undefined && c.artist === undefined && c.album === undefined && !c.duration) { return true; }
    var score = 0;
    if (trim(c.title)) {
      var want = comparisonTitle(query.title), got = comparisonTitle(c.title);
      if (!want && !got) { score += 0.2; } else if (keysMatch(want, got)) { score += 0.55; } else { return false; }
    } else {
      score += 0.35;
    }
    if (difference(tags(query.title, HARD), c.title ? tags(c.title, HARD) : []).length) { return false; }
    score -= Math.min(0.05 * difference(tags(query.title, SOFT), c.title ? tags(c.title, SOFT) : []).length, 0.15);
    if (trim(c.artist)) {
      var mine = splitArtists(query.artist), theirs = splitArtists(c.artist);
      var shared = mine.filter(function (a) { return theirs.indexOf(a) >= 0; }).length;
      if (!mine.length || !theirs.length) { score += 0.1; } else if (shared) { score += shared === mine.length ? 0.3 : 0.25; } else { return false; }
    } else {
      score += 0.15;
    }
    if (query.duration > 0 && c.duration > 0) {
      var off = Math.abs(query.duration - c.duration);
      if (off <= Math.max(3, query.duration * 0.02)) { score += 0.15; } else if (off <= Math.max(10, query.duration * 0.05)) { score += 0.05; } else { return false; }
    } else {
      score += 0.05;
    }
    if (trim(query.album) && trim(c.album)) { score += normalize(query.album) === normalize(c.album) ? 0.05 : -0.05; }
    return score >= 0.62 - 1e-9;
  }

  function cacheKey(q) {
    return [comparisonTitle(q.title), splitArtists(q.artist).sort().join(','), normalize(q.album),
      q.duration ? Math.round(q.duration / 5) * 5 : '', tags(q.title, HARD).join('+')].join('|');
  }

  function compilation(name) {
    return /playlist|set list|essentials|dj mix|mixed|apple music|today's hits|session/i.test(name || '');
  }

  /** AppleMusicCanvas.score for a song hit; null when it is not worth a look. */
  function appleScore(a, q) {
    if (compilation(a.name) || compilation(a.albumName)) { return null; }
    var wanted = splitArtists(q.artist), credited = splitArtists(a.artistName);
    if (!wanted.length || !credited.length || !wanted.every(function (w) { return credited.indexOf(w) >= 0; })) { return null; }
    var want = normalize(q.title), hit = normalize(a.name);
    var value = 10 + (hit === want ? 15 : hit.indexOf(want) >= 0 || want.indexOf(hit) >= 0 ? 7 : -10);
    var album = normalize(q.album), got = normalize(a.albumName);
    if (album && got) { value += got === album ? 20 : got.indexOf(album) >= 0 || album.indexOf(got) >= 0 ? 10 : 0; }
    ['deluxe', 'expanded', 'remastered', 'remix', 'version', 'edit', 'mix', 'bonus'].forEach(function (w) {
      var mine = q.title.toLowerCase().indexOf(w) >= 0, theirs = String(a.name).toLowerCase().indexOf(w) >= 0;
      if (theirs) { value += mine ? 5 : -3; }
    });
    return value;
  }

  /** The square cut of an `editorialVideo`, with another cut to fall back to. */
  function motion(video) {
    if (!video) { return null; }
    var link = function (k) {
      var a = video[k];
      var u = a && (a.video || a.videoUrl || a.hlsUrl || a.url);
      return u && CLIP.test(u) ? u : null;
    };
    var square = link('motionDetailSquare') || link('motionSquareVideo1x1');
    var other = link('motionDetailRaw') || link('motionDetailTall') || link('motionTallVideo3x4');
    var url = square || other;
    return url ? { url: url, fallback: other && other !== url ? other : null } : null;
  }

  function jwtExpiry(token) {
    try {
      var part = token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
      while (part.length % 4) { part += '='; }
      var m = /"exp"\s*:\s*(\d+)/.exec(root.atob(part));
      return m ? +m[1] * 1000 : 0;
    } catch (e) { return 0; }
  }

  // ---- lookup -------------------------------------------------------------

  /**
   * @param options.youtube  BC.YouTube, for its relay and transport
   * @param options.store    BC.Settings
   */
  function Canvas(options) {
    this.youtube = options.youtube;
    this.store = options.store;
    this.now = options.now || Date.now;
    this.pending = {};
    this.manifest = null;
  }

  /** Text of an allowed public page, via the relay. */
  Canvas.prototype._get = function (url, token) {
    var yt = this.youtube;
    return yt.helper().then(function () {
      return yt.transport('GET', RELAY + '/web?url=' + encodeURIComponent(url), token ? { 'X-BC-Bearer': token } : {}, null);
    }).then(function (res) {
      if (res.status === 200) { return res.body; }
      var e = new Error('HTTP ' + res.status);
      e.status = res.status;
      throw e;
    });
  };

  /** Apple's web player token, scraped from its script and kept until it expires. */
  Canvas.prototype._token = function () {
    var self = this;
    var kept = this.store.get('appleToken');
    if (kept && jwtExpiry(kept) - 60000 > this.now()) { return Promise.resolve(kept); }
    return this._get(APPLE + '/us/browse').then(function (html) {
      var path = (html.match(/\/assets\/index(?:-legacy)?[~\-][A-Za-z0-9_\-]+\.js/) || [])[0];
      if (!path) { throw new Error('No script'); }
      return self._get(APPLE + path);
    }).then(function (script) {
      var found = (script.match(/ey[A-Za-z0-9_\-]+\.ey[A-Za-z0-9_\-]+\.[A-Za-z0-9_\-]+/g) || [])
        .filter(function (t) { return jwtExpiry(t) > self.now(); })[0];
      if (!found) { throw new Error('No token'); }
      self.store.set('appleToken', found);
      return found;
    });
  };

  Canvas.prototype._amp = function (path, again) {
    var self = this;
    return this._token().then(function (token) {
      return self._get(AMP + path, token);
    }).then(JSON.parse, function (err) {
      if (err.status !== 401 || again) { throw err; }
      self.store.set('appleToken', null);
      return self._amp(path, true);
    });
  };

  Canvas.prototype._apple = function (q) {
    var self = this;
    var term = [q.title.toLowerCase().indexOf(q.artist.toLowerCase()) >= 0 ? '' : q.artist, q.title, q.album || ''];
    return this._amp('/search?term=' + encodeURIComponent(trim(term.join(' '))) +
      '&types=songs&limit=10&extend=editorialVideo&include=albums').then(function (data) {
      var songs = (data.results && data.results.songs && data.results.songs.data) || [];
      var ranked = songs.map(function (s) { return { song: s, score: appleScore(s.attributes || {}, q) }; })
        .filter(function (r) { return r.score !== null && r.score >= 12; })
        .sort(function (a, b) { return b.score - a.score; }).slice(0, 4);
      var seen = {};
      var next = function (i) {
        if (i >= ranked.length) { return null; }
        var song = ranked[i].song, a = song.attributes;
        var accept = function (video, album, duration) {
          var clip = motion(video);
          if (!clip || !accepts(q, { title: a.name, artist: a.artistName, album: album, duration: duration })) { return null; }
          return { url: clip.url, fallback: clip.fallback, source: 'apple' };
        };
        var own = accept(a.editorialVideo, a.albumName, (a.durationInMillis || 0) / 1000);
        if (own) { return own; }
        var rel = song.relationships && song.relationships.albums && song.relationships.albums.data;
        var id = (rel && rel[0] && rel[0].id) || (/\/album\/(?:[^?]*\/)?(\d+)(?:\?|$)/.exec(a.url || '') || [])[1];
        if (!/^\d+$/.test(id || '') || seen[id]) { return next(i + 1); }
        seen[id] = true;
        return self._amp('/albums/' + id + '?extend=editorialVideo').then(function (res) {
          var album = res.data && res.data[0] && res.data[0].attributes;
          return (album && !compilation(album.name) && accept(album.editorialVideo, album.name, 0)) || next(i + 1);
        });
      };
      return next(0);
    });
  };

  Canvas.prototype._community = function (q) {
    var self = this;
    var load = this.manifest ? Promise.resolve(this.manifest) : this._get(COMMUNITY).then(function (body) {
      self.manifest = JSON.parse(body).items || [];
      return self.manifest;
    });
    var key = function (s) { return normalize(s).replace(/\s+(?:feat|featuring|ft)\s+.+$/, ''); };
    return load.then(function (items) {
      var wanted = splitArtists(q.artist), album = normalize(q.album);
      for (var i = 0; i < items.length; i++) {
        var e = items[i];
        if (!e.url || !CLIP.test(e.url) || !e.song || key(e.song) !== key(q.title)) { continue; }
        if (!splitArtists(e.artist).some(function (a) { return wanted.indexOf(a) >= 0; })) { continue; }
        if (e.album && album && normalize(e.album) !== album) { continue; }
        // The index credits the main artist only; matched above, so pass it on as credited.
        if (accepts(q, { title: e.song, album: e.album || undefined })) { return { url: e.url, fallback: null, source: 'community' }; }
      }
      return null;
    });
  };

  /** Promise<{url, fallback, source} | null>. Never rejects. */
  Canvas.prototype.lookup = function (track) {
    var self = this;
    var q = { title: clean(track.title), artist: clean(track.artist), album: track.album ? clean(track.album) : '', duration: track.duration || 0 };
    if (!trim(q.title) || !trim(q.artist)) { return Promise.resolve(null); }
    var key = cacheKey(q);
    var cache = this.store.get('canvasCache') || {};
    if (cache[key] && cache[key].until > this.now()) { return Promise.resolve(cache[key].clip); }
    if (this.pending[key]) { return this.pending[key]; }
    var failed = false;
    var soft = function (p) { return p.then(null, function () { failed = true; return null; }); };
    var job = soft(this._apple(q)).then(function (clip) {
      return clip || soft(self._community(q));
    }).then(function (clip) {
      delete self.pending[key];
      // A miss caused by the network is not remembered.
      if (clip || !failed) {
        var all = self.store.get('canvasCache') || {};
        all[key] = { clip: clip, until: self.now() + (clip ? HIT_MS : MISS_MS) };
        var names = Object.keys(all);
        if (names.length > CAPACITY) {
          names.sort(function (a, b) { return all[a].until - all[b].until; });
          names.slice(0, names.length - CAPACITY).forEach(function (n) { delete all[n]; });
        }
        self.store.set('canvasCache', all);
      }
      return clip;
    });
    this.pending[key] = job;
    return job;
  };

  // ---- on screen ----------------------------------------------------------

  /**
   * @param options.canvas  Canvas (lookup)
   * @param options.player  BC.Player
   * @param options.box     the element holding the still cover
   * @param options.doc     document
   * @param options.store   BC.Settings ('canvas' false = off, 'canvasBlocked')
   * @param options.onBlocked  called when the TV could not play both
   */
  function CanvasView(options) {
    var self = this;
    this.canvas = options.canvas;
    this.player = options.player;
    this.box = options.box;
    this.doc = options.doc;
    this.store = options.store;
    this.onBlocked = options.onBlocked || null;
    this.later = options.later || function (fn, ms) { return setTimeout(fn, ms); };
    this.every = options.every || function (fn, ms) { return setInterval(fn, ms); };
    this.cancel = options.cancel || function (id) { clearInterval(id); };
    this.visible = false;
    this.video = null;
    this.trackId = null;
    this.clip = null;
    this.failedId = null;
    this.strikes = 0;
    var audio = this.player.audio;
    // A pause the app did not ask for, with the video up, is the TV taking the decoder.
    var asked = false;
    var pause = audio.pause;
    audio.pause = function () { if (!audio.paused) { asked = true; } return pause.apply(audio, arguments); };
    audio.addEventListener('pause', function () {
      if (asked) { asked = false; return; }
      if (self.video && !audio.ended && !self.doc.hidden) { self._conflict(true); }
    });
    audio.addEventListener('error', function () { if (self.video) { self._conflict(false); } });
    this.player.on(function (kind) { if (kind !== 'time' && kind !== 'volume') { self.sync(); } });
    if (this.doc.addEventListener) { this.doc.addEventListener('visibilitychange', function () { self.sync(); }); }
  }

  CanvasView.prototype.enabled = function () {
    return this.store.get('canvas', true) !== false && !this.store.get('canvasBlocked');
  };

  CanvasView.prototype.setEnabled = function (on) {
    this.store.set('canvas', on ? true : false);
    if (on) { this.store.set('canvasBlocked', null); this.strikes = 0; this.failedId = null; }
    this.sync();
  };

  /** True while the fullscreen Now Playing screen is showing. */
  CanvasView.prototype.setVisible = function (on) {
    this.visible = !!on;
    this.sync();
  };

  CanvasView.prototype.sync = function () {
    var self = this;
    var track = this.player.current();
    var state = this.player.state;
    var wanted = this.visible && this.enabled() && !this.doc.hidden && track && (state === 'playing' || state === 'paused');
    if (!wanted || (this.video && this.trackId !== track.id)) { this._drop(); }
    if (!wanted) { return; }
    if (this.video) {
      if (state === 'paused') { this.video.pause(); } else { this._run(this.video); }
      return;
    }
    // Audio takes the decoder first: nothing starts until the song is playing.
    if (state !== 'playing' || this.failedId === track.id) { return; }
    var id = track.id;
    if (this.asking === id) { return; }
    this.asking = id;
    this.canvas.lookup(track).then(function (clip) {
      self.asking = null;
      var now = self.player.current();
      if (!clip || !now || now.id !== id || self.video || !self.visible || !self.enabled() ||
        self.doc.hidden || self.player.state !== 'playing') { return; }
      self._show(id, clip);
    });
  };

  CanvasView.prototype._run = function (video) {
    var p = video.play();
    if (p && p.then) { p.then(null, function () { /* 'error' handles real failures */ }); }
  };

  CanvasView.prototype._show = function (id, clip) {
    var self = this;
    var video = this.doc.createElement('video');
    video.muted = true;
    video.defaultMuted = true;
    video.volume = 0;
    video.loop = true;
    video.setAttribute('muted', '');
    video.setAttribute('playsinline', '');
    video.className = 'canvas-video';
    video.style.cssText = 'position:absolute;left:0;top:0;width:100%;height:100%;object-fit:cover;opacity:0;transition:opacity .25s;';
    video.addEventListener('playing', function () { if (self.video === video) { video.style.opacity = '1'; } });
    video.addEventListener('error', function () {
      if (self.video !== video) { return; }
      if (clip.fallback && video.src !== clip.fallback) { video.src = clip.fallback; self._run(video); return; }
      self.failedId = id; // the still cover stays
      self._drop();
    });
    this.video = video;
    this.trackId = id;
    video.src = clip.url;
    this.box.appendChild(video);
    this._watch();
    this._run(video);
  };

  CanvasView.prototype._watch = function () {
    var self = this;
    var audio = this.player.audio;
    var last = audio.currentTime, moved = false, still = 0;
    this.timer = this.every(function () {
      if (self.player.state !== 'playing' || audio.paused) { still = 0; last = audio.currentTime; return; }
      if (audio.currentTime !== last) { moved = true; still = 0; last = audio.currentTime; return; }
      // Buffering at the start of a song is not the video's fault.
      if (++still >= (moved ? 4 : 8)) { self._conflict(false); }
    }, 1000);
  };

  /** The audio suffered: the video goes at once, and for good if it keeps happening. */
  CanvasView.prototype._conflict = function (certain) {
    var self = this;
    this.failedId = this.trackId;
    this._drop();
    this.strikes++;
    if (certain || this.strikes >= 2) {
      this.store.set('canvasBlocked', true);
      if (this.onBlocked) { this.onBlocked(); }
    }
    if (certain) {
      this.later(function () { if (self.player.current()) { self.player.resume(); } }, 300);
    }
  };

  CanvasView.prototype._drop = function () {
    var video = this.video;
    if (this.timer) { this.cancel(this.timer); this.timer = null; }
    if (!video) { return; }
    this.video = null;
    this.trackId = null;
    try {
      video.pause();
      video.removeAttribute('src');
      video.load(); // frees the decoder
    } catch (e) { /* already gone */ }
    if (video.parentNode) { video.parentNode.removeChild(video); }
  };

  Canvas.View = CanvasView;
  Canvas.accepts = accepts;
  Canvas.cacheKey = cacheKey;
  Canvas.clean = clean;
  BC.Canvas = Canvas;
})(this);
