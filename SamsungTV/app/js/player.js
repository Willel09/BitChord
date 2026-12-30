/* BitChord TV: playback through an HTML5 <audio> element fed by the companion. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  /**
   * @param audio  an HTMLAudioElement (or a test double with the same surface)
   * @param api    BC.Api used to fetch signed stream URLs
   * @param queue  BC.Queue
   */
  function Player(audio, api, queue) {
    this.audio = audio;
    this.api = api;
    this.queue = queue || new BC.Queue();
    this.listeners = [];
    this.state = 'idle'; // idle | loading | playing | paused | error
    this.error = null;
    this.loadToken = 0;
    this.wantPlay = false;
    this.retried = {};
    this.skipped = 0;
    var self = this;
    audio.addEventListener('ended', function () { self._ended(); });
    audio.addEventListener('playing', function () { self.skipped = 0; self._set('playing'); });
    audio.addEventListener('pause', function () { if (self.state === 'playing') { self._set('paused'); } });
    audio.addEventListener('error', function () { self._mediaError(); });
    audio.addEventListener('timeupdate', function () { self._emit('time'); self._checkEnd(); });
    audio.addEventListener('durationchange', function () { self._emit('time'); });
  }

  Player.prototype.on = function (fn) { this.listeners.push(fn); };

  Player.prototype._emit = function (kind) {
    for (var i = 0; i < this.listeners.length; i++) {
      try { this.listeners[i](kind, this); } catch (e) { /* keep playing */ }
    }
  };

  Player.prototype._set = function (state, error) {
    this.state = state;
    this.error = error || null;
    this._emit('state');
  };

  Player.prototype.current = function () { return this.queue.current(); };

  Player.prototype.position = function () { return this.audio.currentTime || 0; };

  Player.prototype.duration = function () {
    var d = this.audio.duration;
    var t = this.current();
    var known = t && t.duration ? t.duration : 0;
    // Some engines report double length for YouTube's fragmented AAC.
    if (d && isFinite(d) && !(known && d > known * 1.5)) { return d; }
    return known;
  };

  // With a doubled duration 'ended' never comes and time updates stop at the real
  // end, so a timer armed just before the known length moves on.
  Player.prototype._checkEnd = function () {
    var t = this.current();
    var d = this.audio.duration;
    if (!t || !t.duration || !(d > t.duration * 1.5)) { return; }
    var left = t.duration - this.position();
    if (left > 2) { this.armed = null; return; }
    var token = this.loadToken;
    if (this.armed === token || this.state !== 'playing') { return; }
    this.armed = token;
    var self = this;
    this.later(function () {
      if (self.armed !== token || token !== self.loadToken) { return; }
      if (self.state !== 'playing' || t.duration - self.position() > 0.5) { self.armed = null; return; }
      self.audio.pause();
      self._ended();
    }, (Math.max(0, left) + 0.7) * 1000);
  };

  Player.prototype.later = function (fn, ms) { setTimeout(fn, ms); };

  Player.prototype.canPlay = function (mime) {
    if (!this.audio.canPlayType || !mime) { return true; }
    return this.audio.canPlayType(mime) !== '' || this.audio.canPlayType(mime.split(';')[0]) !== '';
  };

  /** Start a new queue from `tracks` at `index`. */
  Player.prototype.playList = function (tracks, index, shuffle) {
    this.queue.setTracks(tracks, index, shuffle);
    this._emit('queue');
    return this._load(true);
  };

  Player.prototype.playAt = function (i) {
    if (!this.queue.jump(i)) { return Promise.resolve(null); }
    this._emit('queue');
    return this._load(true);
  };

  /** Fetch a fresh signed URL for the current track and start it. */
  Player.prototype._load = function (autoplay) {
    var track = this.queue.current();
    var token = ++this.loadToken;
    var self = this;
    if (!track) {
      this.audio.pause();
      this._set('idle');
      return Promise.resolve(null);
    }
    // Stop the previous track now: while the new URL is fetched, play/pause
    // must not resume the old one.
    this.audio.pause();
    this.wantPlay = !!autoplay;
    this._set('loading');
    this._emit('track');
    this.fetching = true;
    return this.api.source(track.id).then(function (src) {
      if (token !== self.loadToken) { return null; }
      if (!self.canPlay(src.mime)) {
        throw { code: 'unsupported', message: 'This TV cannot play ' + (src.format || src.mime) + ' files.' };
      }
      self.fetching = false;
      self.source = src;
      self.audio.src = src.url;
      if (self.audio.load) { self.audio.load(); }
      // Play/Pause pressed during the fetch changes wantPlay.
      if (self.wantPlay) { return self._play(); }
      self._set('paused');
      return src;
    }).then(null, function (err) {
      if (token !== self.loadToken) { return null; }
      self.fetching = false;
      return self._failed(err);
    });
  };

  Player.prototype._play = function () {
    var self = this;
    var token = this.loadToken;
    var p = this.audio.play();
    if (p && p.then) {
      return p.then(function () { return self.source; }, function (err) {
        // A newer load interrupted this one; not an error.
        if (token !== self.loadToken || (err && err.name === 'AbortError')) { return null; }
        // A stream that fails to start is asked for once more before skipping.
        var track = self.current();
        if (track && err && err.name === 'NotSupportedError' && !self.retried[track.id]) {
          self.retried[track.id] = true;
          return self._load(true);
        }
        return self._failed({ code: 'play', message: 'Playback could not start.' });
      });
    }
    return Promise.resolve(this.source);
  };

  Player.prototype._failed = function (err) {
    var message = (err && err.message) || 'This track could not be played.';
    this._set('error', message);
    // Skip ahead so a single bad file never stops the queue, but never loop forever.
    this.skipped += 1;
    if (this.skipped < Math.min(this.queue.items.length, 5) && this.queue.nextIndex(false) >= 0) {
      this.queue.next(false);
      this._emit('queue');
      return this._load(true);
    }
    return null;
  };

  Player.prototype._mediaError = function () {
    var track = this.current();
    // While a new URL is fetched, errors belong to the old one.
    if (!track || !this.audio.src || this.fetching) { return; }
    // A signed URL can expire while paused for hours; refresh it once and resume.
    if (!this.retried[track.id]) {
      this.retried[track.id] = true;
      var at = this.audio.currentTime || 0;
      var self = this;
      // Resume only if it was playing: an expired link noticed while paused
      // must not start the music by itself.
      var resume = this.state === 'playing' || this.state === 'loading';
      return this._load(resume).then(function () {
        if (at > 1) { try { self.audio.currentTime = at; } catch (e) { /* not seekable yet */ } }
      });
    }
    return this._failed({ code: 'media', message: 'The audio stream failed.' });
  };

  Player.prototype._ended = function () {
    var track = this.current();
    if (track) { this.retried[track.id] = false; }
    if (this.queue.repeat === 'one') {
      this.audio.currentTime = 0;
      return this._play();
    }
    if (!this.queue.next(true)) {
      this._set('idle');
      this._emit('queue');
      return null;
    }
    this._emit('queue');
    return this._load(true);
  };

  Player.prototype.toggle = function () {
    if (this.state === 'playing') { this.pause(); return; }
    if (this.state === 'loading') {
      // Decide for the track being fetched instead of the previous one.
      this.wantPlay = !this.wantPlay;
      this._emit('state');
      return;
    }
    this.resume();
  };

  Player.prototype.pause = function () { this.audio.pause(); this._set('paused'); };

  Player.prototype.resume = function () {
    if (!this.current()) { return Promise.resolve(null); }
    if (!this.audio.src || this.state === 'error' || this.state === 'idle') { return this._load(true); }
    return this._play();
  };

  Player.prototype.stop = function () {
    this.audio.pause();
    try { this.audio.currentTime = 0; } catch (e) { /* ignore */ }
    this._set('paused');
  };

  /** Stop and empty the queue. */
  Player.prototype.clear = function () {
    this.loadToken++;
    this.audio.pause();
    if (this.audio.removeAttribute) { this.audio.removeAttribute('src'); } else { this.audio.src = ''; }
    this.source = null;
    this.queue.setTracks([], 0);
    this._set('idle');
    this._emit('queue');
  };

  Player.prototype.next = function () {
    if (!this.queue.next(false)) { return Promise.resolve(null); }
    this._emit('queue');
    return this._load(true);
  };

  Player.prototype.previous = function () {
    var r = this.queue.previous(this.position());
    if (r === 'restart') { this.seek(0); return Promise.resolve(this.source); }
    if (!r) { return Promise.resolve(null); }
    this._emit('queue');
    return this._load(true);
  };

  Player.prototype.seek = function (seconds) {
    var d = this.duration();
    var t = Math.max(0, d ? Math.min(d - 0.5, seconds) : seconds);
    try { this.audio.currentTime = t; } catch (e) { /* not seekable yet */ }
    this._emit('time');
  };

  Player.prototype.skipBy = function (delta) { this.seek(this.position() + delta); };

  Player.prototype.setShuffle = function (on) { this.queue.setShuffle(on); this._emit('queue'); };
  Player.prototype.cycleRepeat = function () { var m = this.queue.cycleRepeat(); this._emit('queue'); return m; };

  Player.prototype.setVolume = function (v) {
    this.audio.volume = Math.max(0, Math.min(1, v));
    this._emit('volume');
  };

  BC.Player = Player;
})(this);
