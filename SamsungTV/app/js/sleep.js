/* BitChord TV: the sleep timer. It pauses the music once and is then off. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var MINUTE = 60000;

  /** @param o {now, later, cancel} clocks for tests; onChange(slept) whenever what is shown changes */
  function Sleep(player, o) {
    var self = this;
    o = o || {};
    this.player = player;
    this.now = o.now || Date.now;
    this.later = o.later || function (fn, ms) { return setTimeout(fn, ms); };
    this.cancel = o.cancel || function (id) { clearTimeout(id); };
    this.onChange = o.onChange || function () {};
    this.until = 0;
    this.timer = null;
    player.on(function (kind) { if (kind === 'sleep') { self.onChange(true); } }); // the song ended
  }

  Sleep.MINUTES = [15, 30, 45, 60];

  /** Minutes, 'song' for the end of this song, or nothing to switch it off. */
  Sleep.prototype.set = function (when) {
    this.cancel(this.timer);
    this.player.stopAtEnd = when === 'song';
    this.until = when > 0 ? this.now() + when * MINUTE : 0;
    this._tick();
  };

  Sleep.prototype._tick = function () {
    var self = this, left = this.until - this.now();
    this.timer = null;
    if (this.until && left <= 0) {
      this.until = 0;
      var on = this.player.state === 'playing' || this.player.state === 'loading';
      if (on) { this.player.pause(); }
      this.onChange(on);
      return;
    }
    // Awake once a minute, when the number shown changes.
    if (this.until) { this.timer = this.later(function () { self._tick(); }, left % MINUTE || MINUTE); }
    this.onChange(false);
  };

  /** 'song', the minutes left, or 0 when it is off. */
  Sleep.prototype.left = function () {
    return this.player.stopAtEnd ? 'song' : this.until ? Math.max(1, Math.ceil((this.until - this.now()) / MINUTE)) : 0;
  };

  BC.Sleep = Sleep;
})(this);
