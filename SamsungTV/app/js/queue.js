/* BitChord TV: play queue with shuffle and repeat. Pure logic, no DOM. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  var REPEAT_MODES = ['off', 'all', 'one'];

  var SHUFFLE_STATES = ['off', 'shuffle', 'smart']; // Off → Shuffle → Smart Shuffle, as in the apps
  var SCAN_CAP = 48, CANDIDATES = 24, LONG_LIST = 500, LONG_CANDIDATES = 8;
  var SUGGEST_EVERY = 3, SUGGEST_AHEAD = 3;
  var AUTOPLAY_LOW = 3, AUTOPLAY_TARGET = 8;

  // ---- artist spread: port of QueueShuffle.kt (shared module) ----------------

  function leadArtist(t) {
    var lower = String((t && t.artist) || '').toLowerCase().trim();
    var parts = lower.split(/\s*(?:,|&|;|\/|\bfeat\.?|\bft\.?)\s*/);
    for (var i = 0; i < parts.length; i++) { if (parts[i]) { return parts[i]; } }
    return lower || String((t && t.artistId) || '');
  }

  function permutation(n, random) {
    var a = [], i;
    for (i = 0; i < n; i++) { a.push(i); }
    for (i = n - 1; i > 0; i--) {
      var j = Math.floor(random() * (i + 1));
      var t = a[i]; a[i] = a[j]; a[j] = t;
    }
    return a;
  }

  /** `base` (a random order of `songs`) with each artist spread evenly and never twice in a row if avoidable. */
  function spread(songs, base, before, random) {
    var n = base.length, i;
    if (n < 2) { return base; }
    var intern = Object.create(null), keys = 0, artist = [];
    for (i = 0; i < songs.length; i++) {
      var name = leadArtist(songs[i]) || '\u0000' + i; // unknown: nobody's neighbour
      if (intern[name] === undefined) { intern[name] = keys++; }
      artist[i] = intern[name];
    }
    var count = [], offset = [], seen = [], key = [];
    for (i = 0; i < keys; i++) { count[i] = 0; seen[i] = 0; offset[i] = random(); }
    for (i = 0; i < n; i++) { count[artist[base[i]]]++; }
    for (i = 0; i < n; i++) {
      var a = artist[base[i]];
      key[base[i]] = (seen[a]++ + offset[a] + (random() - 0.5) * 0.4) / count[a];
    }
    var byKey = function (x, y) { return key[x] - key[y]; };
    var sorted = base.slice().sort(byKey);
    var histogram = [], max = 0;
    for (i = 0; i <= n + 1; i++) { histogram[i] = 0; }
    for (i = 0; i < keys; i++) { if (count[i]) { histogram[count[i]]++; max = Math.max(max, count[i]); } }
    var topKey = function () { for (var k = 0; k < keys; k++) { if (count[k] === max) { return k; } } return -1; };
    if (max > Math.floor((n + 1) / 2)) {
      // One artist is most of the list: deal everyone else out among its tracks.
      var top = topKey(), own = 0, others = 0;
      for (i = 0; i < n; i++) {
        var s = sorted[i];
        key[s] = artist[s] === top ? (own++ + 0.5) / max : (others++ + 0.2 + 0.6 * random()) / (n - max);
      }
      return sorted.sort(byKey);
    }
    var previous = -1, earlier = -1, out = [], last = before && before[before.length - 1];
    if (last && intern[leadArtist(last)] !== undefined) { previous = intern[leadArtist(last)]; }
    while (sorted.length) {
      var t = max * 2 > sorted.length ? topKey() : -1;
      var forced = t !== previous ? t : -1;
      var pick = -1, fallback = -1;
      for (i = 0; i < sorted.length && (i < SCAN_CAP || fallback < 0); i++) {
        var c = artist[sorted[i]];
        if (forced >= 0) {
          if (c === forced) { pick = i; break; }
        } else if (c !== previous) {
          if (fallback < 0) { fallback = i; }
          if (c !== earlier) { pick = i; break; }
        }
      }
      if (pick < 0) { pick = fallback >= 0 ? fallback : 0; }
      var chosen = sorted.splice(pick, 1)[0];
      var k = artist[chosen];
      histogram[count[k]]--; count[k]--;
      if (count[k] > 0) { histogram[count[k]]++; }
      while (max > 0 && !histogram[max]) { max--; }
      earlier = previous; previous = k;
      out.push(chosen);
    }
    return out;
  }

  /** The apps' default order ("Fewer Repeats"): the freshest of several random, artist-spread orders. */
  function order(songs, before, history, now, random) {
    var n = songs.length, i, c;
    if (n < 2) { return songs.slice(); }
    var recency = [], recent = false;
    for (i = 0; i < n; i++) {
      var at = history && history[songs[i].id];
      recency[i] = at ? Math.exp(-Math.max(0, now - at) / 3600 / 72) : 0;
      if (recency[i] > 1e-9) { recent = true; }
    }
    var draw = function () { return spread(songs, permutation(n, random), before, random); };
    var penalty = function (o) {
      var sum = 0;
      for (var p = 0; p < n; p++) { sum += recency[o[p]] / (1 + p / 8); }
      return sum;
    };
    var best = draw();
    if (recent) {
      var score = penalty(best), candidates = n > LONG_LIST ? LONG_CANDIDATES : CANDIDATES;
      for (c = 1; c < candidates; c++) {
        var next = draw(), s = penalty(next);
        if (s < score) { score = s; best = next; }
      }
    }
    return best.map(function (x) { return songs[x]; });
  }

  // ---- queue -----------------------------------------------------------------

  /** A copy of `track` with a flag, so lists on screen are never marked. */
  function marked(track, flag) {
    var out = {};
    for (var k in track) { out[k] = track[k]; }
    delete out.queued; delete out.suggestion; delete out.autoplay;
    if (flag) { out[flag] = true; }
    return out;
  }

  /** Rows of the list being played: not hand-queued, suggested or autoplayed. */
  function fromList(t) { return !t.queued && !t.suggestion && !t.autoplay; }

  function Queue(random) {
    this.random = random || Math.random;
    this.items = [];      // tracks in play order
    this.original = null; // tracks in source order while shuffled
    this.index = -1;
    this.shuffled = false;
    this.smart = false;
    this.repeat = 'off';
    this.history = {};    // track id -> unix seconds of the latest play
  }

  Queue.prototype.current = function () {
    return this.index >= 0 && this.index < this.items.length ? this.items[this.index] : null;
  };

  Queue.prototype.isEmpty = function () { return this.items.length === 0; };

  Queue.prototype._order = function (list, before) {
    return order(list, before, this.history, Date.now() / 1000, this.random);
  };

  /** Replace the queue with `tracks`, starting at `start`. */
  Queue.prototype.setTracks = function (tracks, start, shuffle) {
    var list = (tracks || []).slice();
    var chosen = typeof start === 'number';
    start = Math.max(0, Math.min(list.length - 1, start || 0));
    if (typeof shuffle === 'boolean') { this.shuffled = shuffle; }
    if (!this.shuffled) { this.smart = false; }
    this.source = null; // which paged list this queue came from, if any
    if (this.shuffled && list.length) {
      var at = chosen ? start : Math.floor(this.random() * list.length);
      var first = list[at];
      this.original = list;
      this.items = [first].concat(this._order(list.slice(0, at).concat(list.slice(at + 1)), [first]));
      this.index = 0;
    } else {
      this.original = null;
      this.items = list;
      this.index = list.length ? start : -1;
    }
    return this.current();
  };

  /** Reorders the list rows still to come; played and hand-queued rows stay put. */
  Queue.prototype._reorder = function (arrange) {
    var at = [], rows = [];
    for (var i = this.index + 1; i < this.items.length; i++) {
      if (fromList(this.items[i])) { at.push(i); rows.push(this.items[i]); }
    }
    var out = arrange(rows);
    for (var j = 0; j < at.length; j++) { this.items[at[j]] = out[j]; }
  };

  Queue.prototype.shuffleState = function () { return this.smart ? 'smart' : this.shuffled ? 'shuffle' : 'off'; };

  Queue.prototype.setShuffleState = function (state) {
    var on = state !== 'off', smart = state === 'smart', self = this;
    if (this.smart && !smart) {
      this.items = this.items.filter(function (t, i) { return i <= self.index || !t.suggestion; });
      if (this.original) { this.original = this.original.filter(function (t) { return !t.suggestion; }); }
    }
    this.smart = smart;
    if (on === this.shuffled) { return; }
    this.shuffled = on;
    if (on) {
      this.original = this.items.slice();
      this._reorder(function (rows) { return self._order(rows, self.items.slice(0, self.index + 1)); });
    } else {
      var base = this.original || [];
      var place = function (t) { var p = base.indexOf(t); return p < 0 ? base.length : p; };
      this._reorder(function (rows) { return rows.slice().sort(function (a, b) { return place(a) - place(b); }); });
      this.original = null;
    }
  };

  Queue.prototype.setShuffle = function (on) { this.setShuffleState(on ? 'shuffle' : 'off'); };

  /** `allowSmart` is false where there are no suggestions to draw from. */
  Queue.prototype.cycleShuffle = function (allowSmart) {
    var states = allowSmart === false ? ['off', 'shuffle'] : SHUFFLE_STATES;
    this.setShuffleState(states[(states.indexOf(this.shuffleState()) + 1) % states.length]);
    return this.shuffleState();
  };

  // ---- Smart Shuffle suggestions and autoplay --------------------------------

  /** The song to ask suggestions for, or null when none are due. */
  Queue.prototype.suggestionSeed = function () {
    if (!this.smart || this.index < 0) { return null; }
    var last = -1, ahead = 0, i;
    for (i = this.index; i < this.items.length; i++) { if (this.items[i].suggestion) { ahead++; last = i; } }
    if (ahead >= SUGGEST_AHEAD) { return null; }
    var rows = this.items.slice(last < 0 ? this.index : last + 1).filter(fromList);
    return rows.length >= SUGGEST_EVERY ? rows[0] : null;
  };

  /** One suggestion after every third list song. Returns how many went in. */
  Queue.prototype.addSuggestions = function (candidates) {
    if (!this.smart || this.index < 0) { return 0; }
    var known = Object.create(null), i;
    this.items.forEach(function (t) { known[t.id] = true; });
    var incoming = (candidates || []).filter(function (t) { if (known[t.id]) { return false; } known[t.id] = true; return true; });
    var start = this.index;
    for (i = this.index; i < this.items.length; i++) { if (this.items[i].suggestion) { start = i + 1; } }
    var out = this.items.slice(0, start), count = 0, added = 0;
    for (i = start; i < this.items.length; i++) {
      out.push(this.items[i]);
      if (!fromList(this.items[i])) { continue; }
      if (++count === SUGGEST_EVERY && incoming.length) {
        out.push(marked(incoming.shift(), 'suggestion'));
        count = 0;
        added++;
      }
    }
    this.items = out;
    return added;
  };

  /** Keep a suggestion as if the listener had queued it. */
  Queue.prototype.keep = function (i) {
    var t = this.items[i];
    if (!t || !t.suggestion) { return false; }
    this.items[i] = marked(t, 'queued');
    if (this.original) { this.original.push(this.items[i]); }
    return true;
  };

  /** The song to build more music from when the queue is running out, or null. */
  Queue.prototype.autoplaySeed = function () {
    if (this.index < 0 || this.repeat !== 'off') { return null; }
    return this.items.length - this.index - 1 < AUTOPLAY_LOW ? this.items[this.items.length - 1] : null;
  };

  /** Appends recommendations up to the target tail. Returns how many went in. */
  Queue.prototype.appendAutoplay = function (candidates) {
    if (this.index < 0) { return 0; }
    var known = Object.create(null), added = 0;
    this.items.forEach(function (t) { known[t.id] = true; });
    var room = AUTOPLAY_TARGET - (this.items.length - this.index - 1);
    for (var i = 0; i < (candidates || []).length && added < room; i++) {
      var t = candidates[i];
      if (known[t.id]) { continue; }
      known[t.id] = true;
      var row = marked(t, 'autoplay');
      this.items.push(row);
      if (this.original) { this.original.push(row); }
      added++;
    }
    return added;
  };

  Queue.prototype.removeAutoplay = function () {
    var self = this;
    this.items = this.items.filter(function (t, i) { return i <= self.index || !t.autoplay; });
  };

  Queue.prototype.cycleRepeat = function () {
    this.repeat = REPEAT_MODES[(REPEAT_MODES.indexOf(this.repeat) + 1) % REPEAT_MODES.length];
    return this.repeat;
  };

  /** Index that follows the current track; `auto` is true when a track ended by itself. */
  Queue.prototype.nextIndex = function (auto) {
    if (!this.items.length) { return -1; }
    if (auto && this.repeat === 'one') { return this.index; }
    if (this.index + 1 < this.items.length) { return this.index + 1; }
    return this.repeat === 'off' ? -1 : 0;
  };

  Queue.prototype.next = function (auto) {
    var i = this.nextIndex(auto);
    if (i < 0) { return null; }
    this.index = i;
    return this.current();
  };

  /** Previous track; returns 'restart' when the current one should start over. */
  Queue.prototype.previous = function (position) {
    if (!this.items.length) { return null; }
    if ((position || 0) > 3 || (this.index === 0 && this.repeat === 'off')) { return 'restart'; }
    this.index = this.index > 0 ? this.index - 1 : this.items.length - 1;
    return this.current();
  };

  Queue.prototype.jump = function (i) {
    if (i < 0 || i >= this.items.length) { return null; }
    this.index = i;
    return this.current();
  };

  Queue.prototype.playNext = function (track) {
    var row = marked(track, 'queued');
    if (this.index < 0) { this.items.push(row); this.index = 0; }
    else { this.items.splice(this.index + 1, 0, row); }
    if (this.original) { this.original.push(row); }
  };

  /** Hand-queued songs go to the end, but ahead of what autoplay added. */
  Queue.prototype.append = function (tracks) {
    var list = tracks instanceof Array ? tracks : [tracks];
    var at = this.index + 1;
    while (at < this.items.length && !this.items[at].autoplay) { at++; }
    for (var i = 0; i < list.length; i++) {
      var row = marked(list[i], 'queued');
      this.items.splice(at + i, 0, row);
      if (this.original) { this.original.push(row); }
    }
    if (this.index < 0 && this.items.length) { this.index = 0; }
  };

  /** More pages of the list being played (long playlists arrive in pages). */
  Queue.prototype.extend = function (tracks) {
    var at = this.index + 1;
    while (at < this.items.length && !this.items[at].autoplay) { at++; }
    Array.prototype.splice.apply(this.items, [at, 0].concat(tracks));
    if (this.original) { this.original = this.original.concat(tracks); }
    if (this.shuffled) {
      var self = this;
      this._reorder(function (rows) { return self._order(rows, self.items.slice(0, self.index + 1)); });
    }
  };

  Queue.prototype.remove = function (i) {
    if (i < 0 || i >= this.items.length) { return false; }
    var removed = this.items.splice(i, 1)[0];
    if (this.original) {
      var o = this.original.indexOf(removed);
      if (o >= 0) { this.original.splice(o, 1); }
    }
    if (i < this.index) { this.index -= 1; }
    else if (i === this.index && this.index >= this.items.length) { this.index = this.items.length - 1; }
    return true;
  };

  Queue.prototype.move = function (from, to) {
    if (from < 0 || from >= this.items.length || to < 0 || to >= this.items.length || from === to) { return false; }
    var item = this.items.splice(from, 1)[0];
    this.items.splice(to, 0, item);
    // By position, not indexOf: the same track can be queued twice.
    if (from === this.index) { this.index = to; }
    else if (from < this.index && to >= this.index) { this.index -= 1; }
    else if (from > this.index && to <= this.index) { this.index += 1; }
    return true;
  };

  Queue.prototype.upcoming = function () { return this.items.slice(this.index + 1); };

  Queue.prototype.snapshot = function () {
    return { ids: this.items.map(function (t) { return t.id; }), index: this.index, shuffled: this.shuffled, smart: this.smart, repeat: this.repeat };
  };

  Queue.REPEAT_MODES = REPEAT_MODES;
  Queue.SHUFFLE_STATES = SHUFFLE_STATES;
  Queue.order = order;
  Queue.spread = spread;
  BC.Queue = Queue;
})(this);
