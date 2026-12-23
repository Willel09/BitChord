/* BitChord TV: play queue with shuffle and repeat. Pure logic, no DOM. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  var REPEAT_MODES = ['off', 'all', 'one'];

  function Queue(random) {
    this.random = random || Math.random;
    this.items = [];      // tracks in play order
    this.original = null; // tracks in source order while shuffled
    this.index = -1;
    this.shuffled = false;
    this.repeat = 'off';
  }

  Queue.prototype.current = function () {
    return this.index >= 0 && this.index < this.items.length ? this.items[this.index] : null;
  };

  Queue.prototype.isEmpty = function () { return this.items.length === 0; };

  Queue.prototype._shuffleFrom = function (list, keep) {
    // Fisher-Yates over everything except `keep`, which goes first.
    var rest = [];
    for (var i = 0; i < list.length; i++) { if (list[i] !== keep) { rest.push(list[i]); } }
    for (var j = rest.length - 1; j > 0; j--) {
      var k = Math.floor(this.random() * (j + 1));
      var t = rest[j]; rest[j] = rest[k]; rest[k] = t;
    }
    return keep ? [keep].concat(rest) : rest;
  };

  /** Replace the queue with `tracks`, starting at `start`. */
  Queue.prototype.setTracks = function (tracks, start, shuffle) {
    var list = (tracks || []).slice();
    start = Math.max(0, Math.min(list.length - 1, start || 0));
    if (typeof shuffle === 'boolean') { this.shuffled = shuffle; }
    if (this.shuffled && list.length) {
      var first = typeof arguments[1] === 'number' ? list[start] : list[Math.floor(this.random() * list.length)];
      this.original = list;
      this.items = this._shuffleFrom(list, first);
      this.index = 0;
    } else {
      this.original = null;
      this.items = list;
      this.index = list.length ? start : -1;
    }
    return this.current();
  };

  Queue.prototype.setShuffle = function (on) {
    if (on === this.shuffled) { return; }
    var cur = this.current();
    if (on) {
      this.original = this.items.slice();
      var before = this.items.slice(0, this.index);
      var after = this._shuffleFrom(this.items.slice(this.index + 1), null);
      this.items = before.concat(cur ? [cur] : [], after);
    } else {
      // Restore source order but keep any tracks added while shuffled.
      var base = this.original || [];
      var extra = [];
      for (var i = 0; i < this.items.length; i++) {
        if (base.indexOf(this.items[i]) < 0) { extra.push(this.items[i]); }
      }
      var kept = [];
      for (var j = 0; j < base.length; j++) {
        if (this.items.indexOf(base[j]) >= 0) { kept.push(base[j]); }
      }
      this.items = kept.concat(extra);
      this.original = null;
      this.index = cur ? this.items.indexOf(cur) : -1;
    }
    this.shuffled = on;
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
    if (this.index < 0) { this.items.push(track); this.index = 0; return; }
    this.items.splice(this.index + 1, 0, track);
    if (this.original) { this.original.push(track); }
  };

  Queue.prototype.append = function (tracks) {
    var list = tracks instanceof Array ? tracks : [tracks];
    for (var i = 0; i < list.length; i++) {
      this.items.push(list[i]);
      if (this.original) { this.original.push(list[i]); }
    }
    if (this.index < 0 && this.items.length) { this.index = 0; }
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
    return { ids: this.items.map(function (t) { return t.id; }), index: this.index, shuffled: this.shuffled, repeat: this.repeat };
  };

  Queue.REPEAT_MODES = REPEAT_MODES;
  BC.Queue = Queue;
})(this);
