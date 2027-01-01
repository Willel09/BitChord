/* BitChord TV: playback through an HTML5 <audio> element fed by the companion. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var WAITS = [2, 4, 8, 15, 30]; // seconds between tries while the network is away
  var BUSY_TRIES = 5;            // a server that answers "not now" this often: the next song

  /** 'lost': nobody answered. 'busy': a server did, but not with the song. '': the song itself is the problem. */
  function trouble(err) {
    var code = err && err.code, status = (err && err.status) || 0;
    // The TV's own relay says 502 when it cannot reach YouTube.
    if (code === 'network' || code === 'timeout' || code === 'helper' || (status >= 502 && status <= 504)) { return 'lost'; }
    return status === 429 || status >= 500 ? 'busy' : '';
  }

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
    this.shortEnd = null; // the track already restarted after ending too soon
    this.plain = false;   // segmented playback failed here: hand over the plain address
    this.problem = '';    // last playback fault, shown in Settings (never an address)
    this.skipped = 0;
    this.refused = 0; // new addresses asked for after YouTube refused one
    this.startAt = 0;     // where the song is to start once it has loaded
    this.waiting = false; // the network is away; the song is tried again
    this.parked = false;  // paused with nothing loaded; Play loads the song at startAt
    this.tries = 0;
    this.stopAtEnd = false; // sleep timer: pause when this song ends
    var self = this;
    audio.addEventListener('ended', function () { if (!self._endedEarly()) { self._ended(); } });
    audio.addEventListener('playing', function () { self.skipped = 0; self._arrive(); self._set('playing'); });
    audio.addEventListener('loadedmetadata', function () { self._arrive(); });
    audio.addEventListener('pause', function () { if (self.state === 'playing') { self.wantPlay = false; self._set('paused'); } });
    audio.addEventListener('error', function () { self._mediaError(); });
    audio.addEventListener('timeupdate', function () {
      if (self.tries && !self.startAt && audio.currentTime > self.triedAt + 5) { self.tries = 0; }
      self._emit('time');
      self._watchEnd();
    });
    audio.addEventListener('durationchange', function () { self._measure(); });
    this.later = function (fn, ms) { return setTimeout(fn, ms); };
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

  /** While nothing is loaded the element still says where the previous song was. */
  Player.prototype.position = function () {
    return this.startAt || (this._empty() ? 0 : this.audio.currentTime || 0);
  };

  Player.prototype._empty = function () { return !!this.fetching || this.waiting || this.parked; };

  /** The song is loaded: go to where it was to start, if the element is not there yet. */
  Player.prototype._arrive = function () {
    if (!this.startAt || this._empty()) { return; }
    try { if (Math.abs(this.audio.currentTime - this.startAt) > 1) { this.audio.currentTime = this.startAt; } } catch (e) { return; }
    this.startAt = 0;
  };

  /**
   * The song's length. The TV's media element is not to be trusted with it: on a
   * real set it has said 0:10 for whole songs (only the first part of the file
   * was known to it) while the sound played on. So: the song's own metadata,
   * then the stream's segment list, and only then a finite, settled reading.
   */
  Player.prototype.duration = function () {
    var t = this.current();
    if (t && t.duration > 0) { return t.duration; }
    if (this.stream && this.stream.duration) { return this.stream.duration; }
    var d = this.audio.duration;
    return d > 0 && isFinite(d) && !this.growing && d + 1 >= this.position() ? d : 0;
  };

  /** A length that keeps rising is only what has arrived so far. */
  Player.prototype._measure = function () {
    var d = this.audio.duration;
    if (d > 0 && isFinite(d)) {
      if (this.measured && d > this.measured + 1) { this.growing = true; }
      this.measured = d;
    }
    this._emit('time');
  };

  /** Some engines never say 'ended' for segmented files: the playhead just stops
   *  at the song's true end. Move on once it has sat there. */
  Player.prototype._watchEnd = function () {
    var t = this.current();
    if (this.stream || this.watching || !t || !(t.duration > 0) || this.position() < t.duration - 1.5) { return; }
    var self = this, token = this.loadToken, at = this.position();
    this.watching = true;
    this.later(function () {
      self.watching = false;
      if (token !== self.loadToken || self.state !== 'playing') { return; }
      if (self.position() - at < 0.5) { self.audio.pause(); self._ended(); } else { self._watchEnd(); }
    }, 6000);
  };

  /** What the TV says about the current song, for the Settings page. */
  Player.prototype.report = function () {
    var t = this.current();
    if (!t || !this.source) { return null; }
    var time = function (s) { return s && isFinite(s) ? BC.formatTime(s) : '?'; };
    return (this.stream ? BC.t('Segmented playback.') : BC.t('Plain playback.')) + ' ' +
      BC.t('Song {0}, TV reports {1}.', time(t.duration), time(this.audio.duration)) +
      (this.stream ? ' ' + BC.t('Segment list {0}.', time(this.stream.duration)) : '') + (this.problem ? ' ' + BC.t('Last problem: {0}.', this.problem) : '');
  };

  /** 'ended' long before the song is over: fetch it again once and carry on. */
  Player.prototype._endedEarly = function () {
    var t = this.current();
    var at = this.position();
    if (!t || !t.duration || at >= t.duration * 0.8 - 5) { return false; }
    this.problem = BC.t('playback stopped at {0} of {1}', BC.formatTime(at), BC.formatTime(t.duration));
    this._emit('problem');
    if (this.shortEnd === t.id) { return false; }
    this.shortEnd = t.id;
    if (this.api.renew) { this.api.renew(); }
    this.state = 'playing';
    this._resumeHere();
    return true;
  };

  Player.prototype._drop = function () {
    if (this.stream) { this.stream.destroy(); this.stream = null; }
  };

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

  /** Fetch a fresh signed URL for the current track and start it, `at` seconds in. */
  Player.prototype._load = function (autoplay, at) {
    var track = this.queue.current();
    var token = ++this.loadToken;
    if (track && track.id !== this.loaded) { this.loaded = track.id; this.refused = 0; this.tries = 0; }
    var self = this;
    var again = this.waiting && this.tries ? this.error : null; // a retry keeps saying why it is silent
    this.waiting = this.parked = false;
    this.startAt = at || 0;
    this.fetching = !!track;
    if (!track) {
      this.audio.pause();
      this._set('idle');
      return Promise.resolve(null);
    }
    // Stop the previous track now: while the new URL is fetched, play/pause
    // must not resume the old one.
    this.audio.pause();
    this.wantPlay = !!autoplay;
    this._set('loading', again);
    this._emit('track');
    return this.api.source(track.id).then(function (src) {
      if (token !== self.loadToken) { return null; }
      if (!self.canPlay(src.mime)) {
        throw { code: 'unsupported', message: BC.t('This TV cannot play {0} files.', src.format || src.mime) };
      }
      self.fetching = false;
      self.source = src;
      self._drop();
      self.measured = 0;
      self.growing = false;
      if (!self.plain && BC.Stream && BC.Stream.supported(src)) {
        self.stream = new BC.Stream(self.audio, src, function (why) {
          if (token !== self.loadToken) { return; }
          self.problem = 'segmented playback: ' + why;
          self._emit('problem');
          var status = /^HTTP (\d+)$/.exec(why);
          var gone = trouble({ code: why, status: status ? +status[1] : 0 });
          if (gone) { self._wait(gone); return; }
          // YouTube now and then hands out an address that stops after the first
          // part. A new visitor and a new address carry on from the same spot.
          if (why === 'HTTP 403' && self.refused < 3 && self.api.renew) {
            self.refused += 1;
            self.api.renew();
            self._resumeHere();
          } else if (self.retried[track.id]) {
            // Failed twice: rather a plain address than no music at all.
            self.plain = true;
            self._resumeHere();
          } else { self._mediaError(); }
        });
        self.audio.src = self.stream.url;
      } else {
        self.audio.src = src.url;
        if (self.audio.load) { self.audio.load(); }
      }
      if (self.startAt) { try { self.audio.currentTime = self.startAt; } catch (e) { /* _arrive() does it */ } }
      // Play/Pause pressed during the fetch changes wantPlay.
      if (self.wantPlay) { return self._play(); }
      self._set('paused');
      return src;
    }).then(null, function (err) {
      // Still "fetching" here: the element's clock belongs to the previous song.
      return token === self.loadToken ? self._failed(err) : null;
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
          return self._load(self.wantPlay, self.startAt);
        }
        return self._failed({ code: 'play', message: 'Playback could not start.' });
      });
    }
    return Promise.resolve(this.source);
  };

  Player.prototype._failed = function (err) {
    var gone = trouble(err);
    if (gone && (gone === 'lost' || this.tries < BUSY_TRIES)) { return this._wait(gone); }
    this.fetching = false;
    var message = BC.t((err && err.message) || 'This track could not be played.');
    this._set('error', message);
    // Skip ahead so a single bad file never stops the queue, but never loop forever.
    this.skipped += 1;
    if (this.skipped < Math.min(this.queue.items.length, 5) && this.queue.nextIndex(false) >= 0) {
      this.queue.next(false);
      this._emit('queue');
      return this._load(this.wantPlay);
    }
    return null;
  };

  /** The network is away, not the song: stay on it and try again, more and more rarely. */
  Player.prototype._wait = function (gone) {
    var self = this, at = this.position();
    if (!this._wanted()) { this.park(at); return null; }
    if (gone === 'busy' && this.tries >= BUSY_TRIES) { return this._failed({ code: 'busy', message: 'This track could not be played.' }); }
    var token = ++this.loadToken;
    this.triedAt = at;
    this.startAt = at;
    this.fetching = false;
    this._drop();
    this.audio.pause();
    this.waiting = this.wantPlay = true;
    var wait = WAITS[Math.min(this.tries, WAITS.length - 1)];
    this.tries += 1;
    this._set('loading', BC.t('No connection. Trying again…'));
    this.later(function () { if (token === self.loadToken) { self.retryNow(); } }, wait * 1000);
    return null;
  };

  Player.prototype.retryNow = function () {
    return this.waiting ? this._load(true, this.startAt) : Promise.resolve(null);
  };

  Player.prototype._wanted = function () { return this.state === 'playing' || (this.state === 'loading' && this.wantPlay); };

  /** Paused at `at` with nothing loaded. Only Play loads it: a saved queue, a finished sleep timer. */
  Player.prototype.park = function (at) {
    this.loadToken++;
    this.fetching = this.waiting = this.wantPlay = false;
    this.parked = true;
    this.startAt = at || 0;
    this._drop();
    this.audio.pause();
    this._set('paused');
  };

  Player.prototype._mediaError = function () {
    var track = this.current();
    // While a new URL is fetched, errors belong to the old one.
    if (!track || !this.audio.src || this._empty()) { return; }
    // A signed URL can expire while paused for hours; refresh it once and resume.
    if (!this.retried[track.id]) {
      this.retried[track.id] = true;
      return this._resumeHere();
    }
    // 2: the element itself says the network broke off.
    if (this.audio.error && this.audio.error.code === 2) { return this._wait('busy'); }
    return this._failed({ code: 'media', message: 'The audio stream failed.' });
  };

  /** Fetch a new address for this track and continue where the playhead is. */
  Player.prototype._resumeHere = function () {
    // Resume only if it was playing: an expired link noticed while paused
    // must not start the music by itself.
    var at = this.position();
    return this._load(this._wanted(), at > 1 ? at : 0);
  };

  Player.prototype._ended = function () {
    var track = this.current();
    if (track) { this.retried[track.id] = false; }
    this.refused = 0;
    if (this.stopAtEnd) {
      this.stopAtEnd = false;
      if (this.queue.next(true)) { this.park(0); } else { this._set('idle'); }
      this._emit('queue');
      this._emit('sleep');
      return null;
    }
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
    if (this.state === 'playing' || this.waiting) { this.pause(); return; }
    if (this.state === 'loading') {
      // Decide for the track being fetched instead of the previous one.
      this.wantPlay = !this.wantPlay;
      this._emit('state');
      return;
    }
    this.resume();
  };

  Player.prototype.pause = function () {
    if (this.waiting) { this.park(this.startAt); return; }
    this.wantPlay = false; // a song still being fetched stays silent too
    this.audio.pause();
    this._set('paused');
  };

  Player.prototype.resume = function () {
    if (!this.current()) { return Promise.resolve(null); }
    this.wantPlay = true;
    if (this.fetching) { this._set('loading'); return Promise.resolve(null); }
    if (this.waiting || this.parked) { return this._load(true, this.startAt); }
    if (!this.audio.src || this.state === 'error' || this.state === 'idle') { return this._load(true); }
    return this._play();
  };

  Player.prototype.stop = function () {
    this.pause();
    this.seek(0);
  };

  /** Stop and empty the queue. */
  Player.prototype.clear = function () {
    this.loadToken++;
    this.fetching = this.waiting = this.parked = this.wantPlay = this.stopAtEnd = false;
    this.startAt = 0;
    this.audio.pause();
    if (this.audio.removeAttribute) { this.audio.removeAttribute('src'); } else { this.audio.src = ''; }
    this.source = null;
    this._drop();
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
    if (this.startAt || this._empty()) { this.startAt = t; }
    if (!this._empty()) { try { this.audio.currentTime = t; } catch (e) { /* not seekable yet */ } }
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
