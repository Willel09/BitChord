/* BitChord TV: lyrics for YouTube songs, matched as the Mac and iPhone apps match
 * them (shared/data/lyrics: LyricsQuery, LyricsMatching, LrcLib, YouTubeLyrics).
 *
 * Order: YouTube Music's timed lyrics for the exact video, then LRCLIB's synced
 * lyrics (only if their words agree with YouTube's text, when it has one), then
 * YouTube Music's plain text. Runs on the TV alone. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var RELAY = 'http://127.0.0.1:8769'; // service/service.js
  var LRCLIB = 'https://lrclib.net/api';
  var KEEP = 60;

  // ---- query cleaning (LyricsQuery.kt) ------------------------------------

  var OPEN = '[(\\[（【「『〈《〔]';
  var CLOSE = '[)\\]）】」』〉》〕]';
  var LABELS = '(歌詞|歌词|フル|字幕|中日字幕|中文字幕|完整版|高音質|高音质|动画|動画|PV|MV)';
  var CREDITS = [
    new RegExp('\\s*' + OPEN + '\\s*(feat|ft|featuring|with)\\b[^)\\]）】」』〉》〕]*' + CLOSE, 'ig'),
    /\s+(feat|ft|featuring)\.?\s+.*$/ig,
    new RegExp('\\s*' + OPEN + '\\s*(official\\s*)?(music\\s*)?(video|audio|visuali[sz]er|lyrics?\\s*video|lyrics?|m\\/?v|hd|hq|4k|full\\s*song)\\s*' + CLOSE, 'ig'),
    new RegExp('\\s*' + OPEN + '\\s*official\\s*' + CLOSE, 'ig'),
    new RegExp('\\s*' + OPEN + '\\s*' + LABELS + '\\s*' + CLOSE, 'ig'),
    new RegExp('\\s+' + LABELS + '\\s*$', 'ig')
  ];

  function trim(s) { return String(s || '').replace(/^\s+|\s+$/g, ''); }

  function cleanArtist(artist) {
    return trim(String(artist || '').replace(/ - Topic$/, '')) || trim(artist);
  }

  function cleanTitle(title, artist) {
    var name = String(title || '');
    CREDITS.forEach(function (p) { name = name.replace(p, ' '); });
    name = trim(name.replace(/\s+/g, ' ')).replace(/[,\-\u2013\u2014]+$/, '');
    name = trim(name) || trim(title);
    // "ARTIST - Title" uploads: drop the leading credit the artist field confirms.
    var credit = artist ? cleanArtist(artist) : '';
    if (!credit) { return name; }
    var parts = credit.split(/\s*(?:,|&|;|\bfeat(?:uring)?\.?\s|\bft\.?\s|\swith\s|\sx\s|·)\s*/i)
      .map(trim).filter(Boolean);
    var prefixes = [credit];
    for (var n = 1; n <= parts.length; n++) {
      prefixes.push(parts.slice(0, n).join(' & '), parts.slice(0, n).join(' '));
    }
    prefixes.sort(function (a, b) { return b.length - a.length; });
    for (var i = 0; i < prefixes.length; i++) {
      var p = prefixes[i];
      if (name.length <= p.length || name.slice(0, p.length).toLowerCase() !== p.toLowerCase()) { continue; }
      var next = name.charAt(p.length);
      var punctuation = '-\u2013\u2014:|·'.indexOf(next) >= 0;
      if (!punctuation && !(/\s/.test(next) && /\s/.test(p))) { continue; }
      var rest = trim(trim(name.slice(p.length)).replace(/^[\-\u2013\u2014:|·]+/, ''));
      if (rest) { return rest; }
    }
    return name;
  }

  // ---- matching (LyricsMatching.kt) ---------------------------------------

  var BREAK = /[\s!-\/:-@\[-\x60{-~\u00a1-\u00bf\u2000-\u206f\u3000-\u303f\uff00-\uff0f]+/;
  var ARTICLES = { a: 1, an: 1, the: 1 };

  function words(s) { return String(s || '').toLowerCase().split(BREAK).filter(Boolean); }
  function meaningful(list) { return list.filter(function (w) { return !ARTICLES.hasOwnProperty(w); }); }

  function similarity(a, b) {
    var left = {}, right = {}, keys = {}, both = 0, any = 0;
    a.forEach(function (w) { left['$' + w] = (left['$' + w] || 0) + 1; keys['$' + w] = 1; });
    b.forEach(function (w) { right['$' + w] = (right['$' + w] || 0) + 1; keys['$' + w] = 1; });
    Object.keys(keys).forEach(function (k) {
      both += Math.min(left[k] || 0, right[k] || 0);
      any += Math.max(left[k] || 0, right[k] || 0);
    });
    return any ? both / any : 0;
  }

  function titleKey(s) { return trim(cleanTitle(s).toLowerCase()); }

  function titlesMatch(a, b) {
    if (words(a).join('') === words(b).join('')) { return true; }
    return words(a).length > 0 && words(b).length > 0 && similarity(words(a), words(b)) >= 0.85;
  }

  function artistParts(s) {
    return cleanArtist(s).split(/\s*(?:,|，|、|&|;|\s+feat(?:uring)?\.?\s+|\s+ft\.?\s+|\s+with\s+|\s+x\s+)\s*/i)
      .map(function (p) { return meaningful(words(p)).join('') || words(p).join(''); }).filter(Boolean);
  }

  function artistsMatch(a, b) {
    var other = artistParts(b);
    if (artistParts(a).some(function (p) { return other.indexOf(p) >= 0; })) { return true; }
    var x = meaningful(words(cleanArtist(a))), y = meaningful(words(cleanArtist(b)));
    return x.length > 1 && y.length > 1 && similarity(x, y) >= 0.85;
  }

  /** null when the candidate is not plausibly the same recording; artist required. */
  function score(want, got) {
    var title = titleKey(got.title || ''), wanted = titleKey(want.title);
    if (wanted && title && !titlesMatch(wanted, title)) { return null; }
    if (want.artist && !got.artist) { return null; }
    var artist = !!(want.artist && got.artist && artistsMatch(want.artist, got.artist));
    if (want.artist && got.artist && !artist) { return null; }
    if ((!wanted && !artist) || (wanted && !title)) { return null; }
    var off = want.duration > 0 && got.duration > 0 ? Math.abs(got.duration - want.duration) : 0;
    if (off > 12) { return null; }
    var n = !wanted ? 0 : wanted === title ? 100 : 80;
    if (artist) { n += 60; }
    if (want.duration > 0 && got.duration > 0) { n += off <= 2 ? 20 : off <= 6 ? 12 : 4; }
    return n;
  }

  /** Same lyric document? Guards title-matched timing against the exact video's words. */
  function agree(a, b) {
    function tokens(lines) {
      var set = {};
      lines.forEach(function (l) { words(l.text).forEach(function (w) { set['$' + w] = 1; }); });
      return set;
    }
    var x = tokens(a), y = tokens(b);
    var xs = Object.keys(x), ys = Object.keys(y);
    var shared = xs.filter(function (k) { return y[k]; }).length;
    var union = xs.length + ys.length - shared;
    var smaller = Math.min(xs.length, ys.length);
    return smaller >= 12 && shared / union >= 0.55 && shared / smaller >= 0.78;
  }

  /** A timeline that plainly belongs to a longer or shorter recording. */
  function plausible(lines, duration) {
    if (!(duration >= 60) || lines.length < 3) { return true; }
    var end = lines.reduce(function (m, l) { return Math.max(m, l.t); }, 0);
    if (end <= 0) { return true; }
    if (end > duration + 45) { return false; }
    return !(end < duration * 0.5 && duration - end > 90);
  }

  // ---- LRC (LrcLib.parseLrc) ----------------------------------------------

  function parseLrc(body) {
    var offset = 0, lines = [];
    String(body || '').split('\n').forEach(function (raw) {
      var o = /\[offset:\s*([+\-]?\d+)\s*\]/i.exec(raw);
      if (o) { offset = +o[1] / 1000; return; }
      var stamps = raw.match(/\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]/g);
      if (!stamps) { return; }
      var text = trim(raw.replace(/\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\]/g, '')
        .replace(/<\d{1,3}:\d{2}[.:]\d{1,3}>/g, '')).replace(/\s+/g, ' ');
      stamps.forEach(function (s) {
        var m = /(\d+):(\d+)(?:[.:](\d+))?/.exec(s);
        var t = +m[1] * 60 + +m[2] + (m[3] ? +('0.' + m[3]) : 0);
        lines.push({ t: Math.max(0, t + offset), text: text });
      });
    });
    lines.sort(function (a, b) { return a.t - b.t; });
    // Short gaps are noise; a long instrumental opening gets its own line.
    lines = lines.filter(function (l, i) { return l.text || !lines[i + 1] || lines[i + 1].t - l.t >= 4; });
    if (lines.length && lines[0].text && lines[0].t >= 4) { lines.unshift({ t: 0, text: '' }); }
    return lines;
  }

  /** Index of the line being sung at `position` seconds, -1 before the first. */
  function indexAt(lines, position) {
    var lo = 0, hi = lines.length - 1, at = -1;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (lines[mid].t <= position) { at = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    return at;
  }

  // ---- YouTube Music (YouTubeLyrics.kt) -----------------------------------

  function walk(o, visit) {
    if (!o || typeof o !== 'object') { return; }
    for (var k in o) {
      if (o.hasOwnProperty(k)) { visit(k, o[k]); walk(o[k], visit); }
    }
  }

  function lyricsBrowseId(next) {
    var id = null;
    walk(next, function (k, v) {
      if (k !== 'tabRenderer' || id || !v || v.hasOwnProperty('unselectable')) { return; }
      walk(v, function (key, end) {
        if (key === 'browseEndpoint' && !id && end && /TRACK_LYRICS/.test(JSON.stringify(end))) { id = end.browseId || null; }
      });
    });
    return id;
  }

  /** ANDROID_MUSIC's timed lines; all or nothing, as in the app. */
  function parseTimed(page) {
    var data = null;
    walk(page, function (k, v) { if (k === 'timedLyricsData' && !data) { data = v; } });
    if (!data || !data.length) { return []; }
    var out = [];
    for (var i = 0; i < data.length; i++) {
      var text = trim(data[i] && data[i].lyricLine);
      var cue = data[i] && data[i].cueRange;
      var start = cue ? parseInt(cue.startTimeMilliseconds, 10) : NaN;
      if (!text || isNaN(start)) { return []; }
      out.push({ t: Math.max(0, start / 1000), text: text });
    }
    return out.sort(function (a, b) { return a.t - b.t; });
  }

  function parsePlain(page) {
    var shelf = null;
    walk(page, function (k, v) { if (k === 'musicDescriptionShelfRenderer' && !shelf) { shelf = v; } });
    var d = shelf && shelf.description;
    var text = d ? (d.runs ? d.runs.map(function (r) { return r.text; }).join('') : d.simpleText || '') : '';
    return text.split(/\r?\n/).map(trim).filter(Boolean).map(function (l) { return { t: 0, text: l }; });
  }

  // ---- lookup -------------------------------------------------------------

  /** @param youtube BC.YouTube: its relay and transport are used, without the account. */
  function Lyrics(youtube) {
    this.youtube = youtube;
    this.cache = {};
    this.order = [];
    this.pending = {};
  }

  Lyrics.prototype._yt = function (client, version, endpoint, body) {
    var yt = this.youtube;
    body.context = { client: { clientName: client, clientVersion: version, hl: 'en' } };
    var url = 'https://music.youtube.com/youtubei/v1/' + endpoint + '?prettyPrint=false';
    return yt.helper().then(function () {
      return yt.transport('POST', RELAY + '/yt?url=' + encodeURIComponent(url),
        { 'Content-Type': 'application/json' }, JSON.stringify(body));
    }).then(function (res) {
      if (res.status !== 200) { throw new Error('YouTube ' + res.status); }
      return JSON.parse(res.body);
    });
  };

  /** {timed: lines, plain: lines} for the exact video. */
  Lyrics.prototype._exact = function (videoId) {
    var self = this;
    var none = { timed: [], plain: [] };
    if (!/^[A-Za-z0-9_\-]{11}$/.test(videoId)) { return Promise.resolve(none); }
    var web = '1.20260707.12.00';
    return this._yt('WEB_REMIX', web, 'next', { videoId: videoId, isAudioOnly: true }).then(function (next) {
      var id = lyricsBrowseId(next);
      if (!id) { return none; }
      return self._yt('ANDROID_MUSIC', '7.21.50', 'browse', { browseId: id }).then(parseTimed, function () { return []; })
        .then(function (timed) {
          if (timed.length) { return { timed: timed, plain: [] }; }
          return self._yt('WEB_REMIX', web, 'browse', { browseId: id }).then(function (page) {
            return { timed: [], plain: parsePlain(page) };
          });
        });
    });
  };

  Lyrics.prototype._lrclib = function (track) {
    var yt = this.youtube;
    var answered = false;
    var title = cleanTitle(cleanTitle(track.title, track.artist));
    var artist = cleanArtist(track.artist);
    var want = { title: title, artist: artist, duration: track.duration || 0 };
    var ask = function (path, query) {
      var q = Object.keys(query).map(function (k) { return k + '=' + encodeURIComponent(query[k]); }).join('&');
      return yt.transport('GET', LRCLIB + path + '?' + q, {}, null).then(function (res) {
        if (res.status === 200 || res.status === 404) { answered = true; }
        try { return res.status === 200 ? JSON.parse(res.body) : null; } catch (e) { return null; }
      }, function () { return null; });
    };
    var rate = function (r) {
      return r && r.syncedLyrics ? score(want, { title: r.trackName || r.name, artist: r.artistName, duration: r.duration }) : null;
    };
    var best = function (list) {
      var pick = null, top = null, off = 0;
      (list && list.forEach ? list : []).forEach(function (r) {
        var n = rate(r), d = Math.abs((r.duration || 0) - want.duration);
        if (n !== null && (top === null || n > top || (n === top && d < off))) { pick = r; top = n; off = d; }
      });
      return pick;
    };
    var search = function (who) { return ask('/search', { track_name: title, artist_name: who }).then(best); };
    var query = { track_name: title, artist_name: artist };
    if (want.duration) { query.duration = Math.floor(want.duration); }
    return ask('/get', query).then(function (hit) {
      if (rate(hit) !== null) { return hit; }
      return search(artist).then(function (found) {
        // LRCLIB often files "A, B" under A alone; the match still checks every credit.
        var first = trim(artist.split(/,|&/)[0]);
        return found || (first && first !== artist ? search(first) : null);
      });
    }).then(function (hit) {
      if (!hit && !answered) { throw new Error('LRCLIB unreachable'); }
      var lines = hit ? parseLrc(hit.syncedLyrics) : [];
      return plausible(lines, want.duration) ? lines : [];
    });
  };

  /** Promise<{id, synced, lines: [{t, text}], source}>; rejects only when nothing could be asked. */
  Lyrics.prototype.get = function (track) {
    var self = this;
    var id = track.id;
    if (this.cache.hasOwnProperty(id)) { return Promise.resolve(this.cache[id]); }
    if (this.pending.hasOwnProperty(id)) { return this.pending[id]; }
    var failed = 0;
    var soft = function (p, empty) { return p.then(null, function () { failed++; return empty; }); };
    var both = Promise.all([
      soft(this._exact(id), { timed: [], plain: [] }),
      soft(this._lrclib(track), [])
    ]);
    var job = both.then(function (r) {
      var exact = r[0], catalog = r[1], out;
      if (exact.timed.length && plausible(exact.timed, track.duration)) {
        out = { id: id, synced: true, lines: exact.timed, source: 'YouTube Music' };
      } else if (catalog.length && (!exact.plain.length || agree(exact.plain, catalog))) {
        out = { id: id, synced: true, lines: catalog, source: 'LRCLIB' };
      } else {
        out = { id: id, synced: false, lines: exact.plain, source: exact.plain.length ? 'YouTube Music' : '' };
      }
      delete self.pending[id];
      if (failed && !out.lines.length) { throw new Error('Lyrics could not be loaded.'); }
      if (!failed) {
        self.cache[id] = out;
        self.order.push(id);
        if (self.order.length > KEEP) { delete self.cache[self.order.shift()]; }
      }
      return out;
    });
    this.pending[id] = job;
    return job;
  };

  Lyrics.cleanTitle = cleanTitle;
  Lyrics.cleanArtist = cleanArtist;
  Lyrics.score = score;
  Lyrics.agree = agree;
  Lyrics.parseLrc = parseLrc;
  Lyrics.parseTimed = parseTimed;
  Lyrics.indexAt = indexAt;
  BC.Lyrics = Lyrics;
})(this);
