/* BitChord TV: controlled from a phone or computer (BitChord Connect).
 * Talks to service/remote-service.js on the TV itself. Nothing is sent on a
 * timer: only when something changes, and only to devices that are looking. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var RELAY = 'ws://127.0.0.1:8769/remote';
  var BEHIND = 20, AHEAD = 150, MAX_TRACKS = 500;
  var DRIFT = 1.5; // seconds the devices' own clocks may be off before they are told

  function portable(id) { return typeof id === 'string' && /^[A-Za-z0-9_\-]{11}$/.test(id); }
  function text(v, max) { return typeof v === 'string' ? v.slice(0, max || 300) : ''; }
  function clamp(n, low, high) { n = +n; return isFinite(n) ? Math.min(high, Math.max(low, n)) : low; }

  function randomId() {
    var out = '', a = new Uint8Array(12);
    root.crypto.getRandomValues(a);
    for (var i = 0; i < a.length; i++) { out += (a[i] < 16 ? '0' : '') + a[i].toString(16); }
    return out;
  }

  /** What leaves the TV about a song: these fields and nothing else. */
  function toWire(t) {
    var art = typeof t.artUrl === 'string' && /^https:\/\//.test(t.artUrl) ? BC.wideCover(t.artUrl, true) : undefined;
    return { id: String(t.id), title: String(t.title || ''), artist: t.artist || undefined, artistId: t.artistId || undefined,
      album: t.album || undefined, albumId: t.albumId || undefined, thumbnail: art,
      durationMs: t.duration ? Math.round(t.duration * 1000) : undefined };
  }

  function fromWire(t) {
    if (!t || !portable(t.id)) { return null; }
    return { kind: 'song', id: t.id, title: text(t.title) || t.id, artist: text(t.artist), artistId: text(t.artistId) || null,
      album: text(t.album), albumId: text(t.albumId) || null, artUrl: text(t.thumbnail, 1000) || null,
      duration: clamp(t.durationMs, 0, 864e5) / 1000 };
  }

  /** The TV's own volume where Tizen offers it, else the player's. */
  function Volume(player, changed) {
    var tv = null;
    try {
      tv = root.tizen && root.tizen.tvaudiocontrol;
      if (tv) { tv.getVolume(); tv.setVolumeChangeListener(changed); }
    } catch (e) { tv = null; }
    this.get = function () {
      try { if (tv) { return tv.getVolume() / 100; } } catch (e) { /* use the player's */ }
      return player.audio.volume;
    };
    this.set = function (v) {
      try { if (tv) { tv.setVolume(Math.round(v * 100)); return; } } catch (e) { /* use the player's */ }
      player.setVolume(v);
    };
  }

  /**
   * ctx: {player, queue, settings, views, isYouTube(), enterYouTube(), startRelay(), deviceName(), addToQueue(tracks),
   *       removeFromQueue(i), openSheet, closeSheet, sheetIs(actions), toast, esc, reload}
   */
  function install(ctx) {
    var player = ctx.player, queue = ctx.queue, store = ctx.settings;
    var socket = null, retry = 1000, address = '', linked = {}, pairSheet = null;
    var listening = {};           // peer id -> true while its screen is on
    var base = 0;                 // queue place of the first song last sent
    var sentQueue = '', clock = null, timer = null, queueDirty = false, wasPlaying = false;
    var volume = new Volume(player, function () { soon(); });

    if (!store.get('connectId')) { store.set('connectId', randomId()); }
    function peers() { return store.get('connectPeers') || {}; }

    function tell(m) { if (socket && socket.readyState === 1) { socket.send(JSON.stringify(m)); } }
    function audience() { return Object.keys(listening); }

    function state() {
      var t = player.current(), loading = player.state === 'loading';
      return { t: 'state', active: !!t, playing: player.state === 'playing' || (loading && player.wantPlay),
        buffering: loading || undefined, track: t ? toWire(t) : undefined,
        positionMs: t ? Math.round(player.position() * 1000) : 0, durationMs: t ? Math.round(player.duration() * 1000) : 0,
        volume: clamp(volume.get(), 0, 1), repeat: queue.repeat, shuffle: !!queue.shuffled };
    }

    function pushQueue(to, always) {
      var from = Math.max(0, queue.index - BEHIND);
      var m = { t: 'queue', tracks: queue.items.slice(from, queue.index + AHEAD).map(toWire), index: Math.max(0, queue.index - from) };
      var key = JSON.stringify(m);
      base = from;
      if (!always && key === sentQueue) { return; }
      sentQueue = key;
      tell({ op: 'send', to: to, message: m });
    }

    function flush(to) {
      clearTimeout(timer);
      timer = null;
      var now = state();
      clock = { at: Date.now(), position: player.position(), running: now.playing && !now.buffering };
      if (now.playing && !wasPlaying) { tell({ op: 'touch' }); } // paired devices nearby may want to know
      wasPlaying = now.playing;
      if (!to && !audience().length) { queueDirty = false; return; }
      if (queueDirty || to) { pushQueue(to || audience(), !!to); }
      queueDirty = false;
      tell({ op: 'send', to: to || audience(), message: now });
    }
    function soon() { if (!timer) { timer = setTimeout(function () { flush(); }, 120); } }

    player.on(function (kind) {
      if (kind === 'time') {
        // Devices run their own clock; tell them only when it is wrong (a seek, a stall).
        if (!clock) { return; }
        var expected = clock.position + (clock.running ? (Date.now() - clock.at) / 1000 : 0);
        if (Math.abs(player.position() - expected) > DRIFT) { soon(); }
        return;
      }
      if (kind === 'queue' || kind === 'track') { queueDirty = true; }
      soon();
    });

    // ---- commands from a paired device ----------------------------------------

    /** Where the song a device pointed at is now; the queue may have moved since. */
    function place(m) {
      var at = typeof m.index === 'number' ? base + m.index : -1;
      if (queue.items[at] && (m.id === undefined || queue.items[at].id === m.id)) { return at; }
      var best = -1;
      queue.items.forEach(function (t, i) {
        if (t.id === m.id && (best < 0 || Math.abs(i - at) < Math.abs(best - at))) { best = i; }
      });
      return best;
    }

    function songs(list) {
      return (list instanceof Array ? list.slice(0, MAX_TRACKS) : []).map(fromWire).filter(Boolean);
    }

    function load(m, from) {
      var tracks = songs(m.tracks), wanted = m.tracks && m.tracks[m.index];
      if (!tracks.length) { return tell({ op: 'send', to: [from], message: { t: 'error', code: 'unplayable', message: 'None of those songs can play on the TV.' } }); }
      if (!ctx.isYouTube()) { ctx.enterYouTube(); }
      var index = 0;
      tracks.some(function (t, i) { if (wanted && t.id === wanted.id && i >= index) { index = i; return true; } return false; });
      if (/^(off|all|one)$/.test(m.repeat)) { queue.repeat = m.repeat; }
      var id = tracks[index].id, at = clamp(m.positionMs, 0, 864e5) / 1000;
      // Silent until it has jumped, so the start of the song is not heard first.
      player.audio.muted = at > 1;
      var started = player.playList(tracks, index, false);
      if (m.playing === false) { player.wantPlay = false; }
      // The sender already shuffled; only the button needs to know.
      if (m.shuffle === true) { queue.shuffled = true; queue.original = queue.items.slice(); player._emit('queue'); }
      var done = function () {
        if (at > 1 && player.current() && player.current().id === id) { player.seek(at); }
        player.audio.muted = false;
      };
      started.then(done, done);
    }

    function control(m) {
      var i, tracks;
      switch (m.action) {
        case 'play': if (player.state !== 'playing') { if (player.state === 'loading') { if (!player.wantPlay) { player.toggle(); } } else { player.resume(); } } break;
        case 'pause': case 'stop':
          if (player.state === 'playing') { player.pause(); } else if (player.state === 'loading' && player.wantPlay) { player.toggle(); }
          break;
        case 'next': player.next(); break;
        case 'previous': player.previous(); break;
        case 'seek': if (player.current()) { player.seek(clamp(m.positionMs, 0, 864e5) / 1000); } break;
        case 'jump': i = place(m); if (i >= 0) { player.playAt(i); } break;
        case 'volume': if (typeof m.volume === 'number') { volume.set(clamp(m.volume, 0, 1)); } break;
        case 'repeat': if (/^(off|all|one)$/.test(m.repeat)) { queue.repeat = m.repeat; player._emit('queue'); } break;
        case 'shuffle': if (!!m.shuffle !== !!queue.shuffled) { player.setShuffle(!!m.shuffle); } break;
        case 'queueAdd':
          tracks = songs(m.tracks);
          if (!tracks.length) { break; }
          if (!ctx.isYouTube()) { ctx.enterYouTube(); }
          if (!player.current()) { player.playList(tracks, 0, false); break; }
          if (m.next) { tracks.reverse().forEach(function (t) { queue.playNext(t); }); player._emit('queue'); } else { ctx.addToQueue(tracks); }
          break;
        case 'queueRemove': i = place(m); if (i >= 0) { ctx.removeFromQueue(i); } break;
        case 'queueMove':
          i = place(m);
          if (i >= 0 && typeof m.to === 'number') { queue.move(i, clamp(base + m.to, 0, queue.items.length - 1)); player._emit('queue'); }
          break;
        default: return;
      }
      queueDirty = true; // the answer also corrects a device whose list was old
      soon();
    }

    function receive(from, m) {
      if (m.t === 'control') { control(m); }
      else if (m.t === 'load') { load(m, from); }
      else if (m.t === 'release') { if (player.state === 'playing' || player.state === 'loading') { player.pause(); } }
      else if (m.t === 'listen') {
        if (m.on === false) { delete listening[from]; } else { listening[from] = true; flush([from]); }
      }
    }

    // ---- pairing ------------------------------------------------------------------

    function askToPair(m) {
      var answered = false;
      var answer = function (ok) { return function () { answered = true; tell({ op: 'pair', token: m.token, ok: ok }); }; };
      // "No" has the focus, so a stray OK does not let anyone in.
      pairSheet = [{ label: BC.t('No'), icon: 'close', run: answer(false) }, { label: BC.t('Yes, the codes match'), icon: 'play', run: answer(true) }];
      ctx.openSheet(BC.t('Code {0}', m.code.replace(/(...)/, '$1 ')), BC.t('{0} wants to control this TV', m.name), pairSheet);
    }

    function handle(m) {
      var all;
      if (m.op === 'ready') { address = m.port && m.addresses.length ? m.addresses[0] + ':' + m.port : ''; }
      else if (m.op === 'message') { receive(m.from, m.message); }
      else if (m.op === 'opened') { listening[m.id] = true; flush([m.id]); }
      else if (m.op === 'closed') { delete listening[m.id]; }
      else if (m.op === 'pairing') { askToPair(m); }
      else if (m.op === 'pairingEnd') { if (pairSheet && ctx.sheetIs(pairSheet)) { ctx.closeSheet(); } pairSheet = null; }
      else if (m.op === 'paired') {
        all = peers(); all[m.id] = m.peer; store.set('connectPeers', all);
        ctx.toast(BC.t('{0} can now control this TV', m.peer.name));
      } else if (m.op === 'peers') {
        linked = {};
        m.linked.forEach(function (p) { linked[p.id] = p.name; });
      }
    }

    // ---- settings card ----------------------------------------------------------------

    function card() {
      var all = peers(), ids = Object.keys(all), esc = ctx.esc;
      return '<div class="settings-card"><h2>' + BC.t('Phones and computers') + '</h2><p class="help">' +
        BC.t('Play and control this TV from BitChord on your phone or computer: open Connect there and choose this TV.') +
        (address ? ' ' + BC.t('If it is not listed, enter {0}.', esc(address)) : '') + '</p><br>' +
        (ids.length ? '<div class="settings-actions" data-zone="settings-connect">' + ids.map(function (id, i) {
          return '<div class="btn focusable" data-action="connect-forget" data-id="' + esc(id) + '" data-key="set-connect-' + i + '">' + esc(BC.t('Remove {0}', linked[id] || all[id].name)) + '</div>';
        }).join('') + '</div>' : '') + '</div>';
    }

    var settingsView = ctx.views.settings;
    ctx.views.settings = function (p) {
      return settingsView(p).then(function (res) {
        res.html = res.html.replace(/<\/div>$/, function (end) { return card() + end; });
        return res;
      });
    };

    function activate(el) {
      if (el.getAttribute('data-action') !== 'connect-forget') { return false; }
      var id = el.getAttribute('data-id'), all = peers();
      if (!all[id]) { return true; }
      ctx.openSheet(BC.t('Remove {0}?', all[id].name), BC.t('It must be paired again to control this TV.'), [
        { label: BC.t('Cancel'), run: function () {} },
        { label: BC.t('Remove'), icon: 'close', run: function () {
          var now = peers();
          delete now[id];
          store.set('connectPeers', now);
          tell({ op: 'forget', id: id });
          ctx.reload();
        } }
      ]);
      return true;
    }

    // ---- connection to the service ----------------------------------------------------

    function dial() {
      var s;
      try { s = new root.WebSocket(RELAY); } catch (e) { return; }
      s.onopen = function () {
        socket = s;
        retry = 1000;
        tell({ op: 'start', id: store.get('connectId'), name: ctx.deviceName(), peers: peers() });
      };
      s.onmessage = function (e) { try { handle(JSON.parse(e.data)); } catch (err) { /* keep the music going */ } };
      s.onclose = function () {
        if (socket === s) { socket = null; }
        listening = {};
        linked = {};
        // Tizen may not have started the service yet, or has stopped it.
        ctx.startRelay();
        setTimeout(dial, retry);
        retry = Math.min(retry * 2, 60000);
      };
    }

    if (root.document && root.document.addEventListener) {
      root.document.addEventListener('visibilitychange', function () {
        var hidden = root.document.hidden;
        // The TV freezes this page at once: pause and say so before it does.
        // Also while it is fetching or waiting for the network: the devices must not be left with "playing".
        if (hidden && (player.state === 'playing' || player.state === 'loading')) { player.pause(); }
        if (hidden) { flush(); }
        tell({ op: 'visible', on: !hidden });
        if (!hidden) { flush(audience()); }
      });
    }
    if (root.WebSocket) { dial(); }

    return { activate: activate, card: card, receive: receive, handle: handle, state: state, tell: tell };
  }

  BC.Remote = { install: install, toWire: toWire, fromWire: fromWire };
})(this);
