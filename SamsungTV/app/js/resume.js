/* BitChord TV: the queue is still there after a restart, paused where it was.
 *
 * Two entries in localStorage: the songs, written only when they change, and the
 * place in them, which is small. Never an audio address: those are signed and expire. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var SONGS = 'bitchord.tv.queue.v1', PLACE = 'bitchord.tv.place.v1';
  var FIELDS = ['kind', 'id', 'title', 'artist', 'artistId', 'album', 'albumId', 'artUrl', 'duration', 'trackNumber', 'year', 'format',
    'video', 'like', 'setVideoId', 'queued', 'suggestion', 'autoplay'];
  var MOST = 1000, BEFORE = 100; // longer queues: this many songs around the current one
  var SETTLE = 2000;             // ms without another change before anything is written
  var EVERY = 15000;             // ms between notes of the position while playing

  function slim(t) {
    var out = {};
    FIELDS.forEach(function (k) { if (t[k]) { out[k] = t[k]; } });
    if (/^data:/.test(out.artUrl)) { delete out.artUrl; }
    return out;
  }

  /**
   * o: {player, queue, storage, owner() whose queue this is, later, cancel, now}
   * Returns {restore(), save(), soon()}.
   */
  function install(o) {
    var player = o.player, queue = o.queue, store = o.storage;
    var later = o.later || function (fn, ms) { return setTimeout(fn, ms); };
    var cancel = o.cancel || function (id) { clearTimeout(id); };
    var now = o.now || Date.now;
    var timer = null, written = '', from = 0, noted = 0;

    function forget() {
      written = '';
      from = 0;
      try { store.removeItem(SONGS); store.removeItem(PLACE); } catch (e) { /* no storage */ }
    }

    /** The songs worth saving: all, or those around the current one. */
    function near() {
      if (queue.items.length <= MOST) { from = 0; }
      else if (queue.index < from || queue.index >= from + MOST - BEFORE) { from = Math.max(0, queue.index - BEFORE); }
      return queue.items.slice(from, from + MOST);
    }

    function signature(rows) {
      return (queue.original ? 's' : 'o') + rows.map(function (t) {
        return t.id + (t.queued ? 'q' : t.suggestion ? 's' : t.autoplay ? 'a' : '');
      }).join();
    }

    /** Places of the saved rows in the unshuffled order. */
    function order(rows) {
      if (!queue.original) { return null; }
      var at = new Map(), out = [];
      rows.forEach(function (t, i) { at.set(t, i); });
      queue.original.forEach(function (t) { if (at.has(t)) { out.push(at.get(t)); } });
      return out;
    }

    function place() {
      var t = queue.current();
      noted = now();
      // At the end of the queue the last song starts over.
      var at = player.state === 'idle' ? 0 : Math.floor(player.position());
      store.setItem(PLACE, JSON.stringify({ owner: o.owner(), index: queue.index - from, id: t && t.id, at: at,
        shuffled: queue.shuffled, smart: queue.smart, repeat: queue.repeat }));
    }

    function save() {
      cancel(timer);
      timer = null;
      if (queue.isEmpty()) { forget(); return; }
      var rows = near(), sign = signature(rows);
      try {
        if (sign !== written) {
          store.setItem(SONGS, JSON.stringify({ items: rows.map(slim), order: order(rows) }));
          written = sign;
        }
        place();
      } catch (e) { forget(); } // storage full: no queue rather than half of one
    }

    function soon() { cancel(timer); timer = later(save, SETTLE); }

    /** Puts the saved queue back, paused and without asking the network for anything. */
    function restore() {
      var songs, at;
      try {
        songs = JSON.parse(store.getItem(SONGS) || 'null');
        at = JSON.parse(store.getItem(PLACE) || 'null');
      } catch (e) { songs = null; }
      var items = songs && songs.items;
      if (!at || !(items instanceof Array) || !items.length || at.owner !== o.owner() ||
        !items.every(function (t) { return t && typeof t.id === 'string'; })) { forget(); return false; }
      var index = items[at.index] && items[at.index].id === at.id ? at.index
        : items.map(function (t) { return t.id; }).indexOf(at.id);
      queue.items = items;
      queue.original = songs.order ? songs.order.map(function (i) { return items[i]; }).filter(Boolean) : null;
      queue.index = Math.max(0, index);
      queue.shuffled = !!at.shuffled;
      queue.smart = queue.shuffled && !!at.smart;
      queue.repeat = BC.Queue.REPEAT_MODES.indexOf(at.repeat) < 0 ? 'off' : at.repeat;
      written = signature(items);
      player.park(index < 0 ? 0 : +at.at || 0);
      return true;
    }

    player.on(function (kind) {
      if (kind === 'time') {
        if (player.state === 'playing' && !timer && now() - noted >= EVERY && written) { try { place(); } catch (e) { /* storage full */ } }
        return;
      }
      if (queue.isEmpty()) { if (written || timer) { save(); } return; } // cleared or signed out: at once
      if (kind === 'queue' || kind === 'track' || kind === 'state') { soon(); }
    });

    return { restore: restore, save: save, soon: soon };
  }

  BC.Resume = { install: install, SONGS: SONGS, PLACE: PLACE };
})(this);
