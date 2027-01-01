/* BitChord TV: plays YouTube's segmented (fragmented MP4) audio.
 *
 * Handed to <audio> as a plain URL, a Samsung TV plays only the first segment
 * (about 10 seconds). So the segments are fetched here, one by one, and fed to
 * the element through Media Source Extensions, as YouTube's own TV app does. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var AHEAD = 40;   // seconds buffered beyond the playhead
  var BEHIND = 30;  // seconds kept behind it
  var HOLD = 3000;  // ms before the next try while the buffer still plays

  function u32(b, i) { return b[i] * 16777216 + (b[i + 1] << 16) + (b[i + 2] << 8) + b[i + 3]; }
  function u16(b, i) { return (b[i] << 8) + b[i + 1]; }

  /**
   * The segment index ('sidx' box). `base` is the file offset of bytes[0].
   * Returns [{start, end, from, to}] in seconds and file bytes, or null.
   */
  function parseSidx(bytes, base) {
    var i = 0;
    while (i + 8 <= bytes.length) {
      var size = u32(bytes, i);
      var type = String.fromCharCode(bytes[i + 4], bytes[i + 5], bytes[i + 6], bytes[i + 7]);
      if (size < 8) { return null; }
      if (type === 'sidx') { break; }
      i += size;
    }
    if (i + size > bytes.length || type !== 'sidx') { return null; }
    var version = bytes[i + 8];
    var scale = u32(bytes, i + 16);
    var p = i + 20;
    var first;
    if (version === 0) { first = u32(bytes, p + 4); p += 8; }
    else { first = u32(bytes, p + 8) * 4294967296 + u32(bytes, p + 12); p += 16; }
    var count = u16(bytes, p + 2);
    p += 4;
    var offset = base + i + size + first;
    var time = 0, out = [];
    for (var n = 0; n < count; n++, p += 12) {
      var length = u32(bytes, p) % 2147483648;
      var seconds = u32(bytes, p + 4) / scale;
      out.push({ start: time, end: time + seconds, from: offset, to: offset + length - 1 });
      offset += length;
      time += seconds;
    }
    return out;
  }

  function fetchBytes(url) {
    return new Promise(function (resolve, reject) {
      var x = new XMLHttpRequest();
      x.open('GET', url, true);
      x.responseType = 'arraybuffer';
      x.timeout = 30000;
      x.onload = function () {
        if (x.status === 200 || x.status === 206) { resolve(x.response); } else { reject(new Error('HTTP ' + x.status)); }
      };
      x.onerror = x.ontimeout = function () { reject(new Error('network')); };
      x.send();
    });
  }

  function supported(src) {
    return !!(src && src.segments && root.MediaSource && root.MediaSource.isTypeSupported(src.type));
  }

  /**
   * @param audio   the element; give it `stream.url` as its src
   * @param src     {type, initEnd, indexEnd, segments: function(from, to) -> url}
   * @param onError called once when bytes cannot be had
   */
  function Stream(audio, src, onError, fetcher) {
    var self = this;
    var media = new root.MediaSource();
    var buffer = null, list = null, busy = false, dead = false, hold = 0;
    var get = fetcher || fetchBytes;
    this.url = root.URL.createObjectURL(media);
    this.duration = 0;

    function fail(why) {
      if (dead) { return; }
      self.destroy();
      if (onError) { onError((why && (why.message || why.name || why.type)) || 'unknown'); }
    }

    function load(from, to, attempt) {
      return get(src.segments(from, to)).then(null, function (err) {
        if (dead || attempt >= 2) { throw err; }
        return load(from, to, attempt + 1);
      });
    }

    function has(time) {
      var b = buffer.buffered;
      for (var i = 0; i < b.length; i++) { if (time >= b.start(i) - 0.1 && time <= b.end(i) + 0.1) { return true; } }
      return false;
    }

    /** Seconds of sound left from `time` on. */
    function left(time) {
      var b = buffer.buffered;
      for (var i = 0; i < b.length; i++) { if (time >= b.start(i) - 0.1 && time <= b.end(i)) { return b.end(i) - time; } }
      return 0;
    }

    function sought() { hold = 0; pump(); }

    function pump() {
      if (dead || busy || Date.now() < hold || !list || buffer.updating) { return; }
      var t = audio.currentTime || 0;
      var i = 0;
      while (i < list.length - 1 && list[i].end <= t) { i++; }
      while (i < list.length && has(Math.max(t, list[i].start + 0.2)) && has(list[i].end - 0.2)) { i++; }
      if (buffer.buffered.length && buffer.buffered.start(0) < t - BEHIND * 2) {
        buffer.remove(0, t - BEHIND);
        return;
      }
      if (i >= list.length) {
        if (media.readyState === 'open') { try { media.endOfStream(); } catch (e) { /* already ended */ } }
        return;
      }
      if (list[i].start > t + AHEAD) { return; }
      busy = true;
      load(list[i].from, list[i].to, 0).then(function (data) {
        busy = false;
        if (dead) { return; }
        try { buffer.appendBuffer(data); } catch (e) { fail(e); }
      }, function (e) {
        busy = false;
        // A short break in the network: play what there is and ask again.
        if (!dead && e && /^(network|HTTP 50[234])$/.test(e.message) && left(audio.currentTime || 0) > 5) { hold = Date.now() + HOLD; return; }
        fail(e);
      });
    }

    function open() {
      media.removeEventListener('sourceopen', open);
      clearTimeout(watchdog);
      if (dead) { return; }
      load(0, src.indexEnd, 0).then(function (data) {
        if (dead) { return; }
        var bytes = new Uint8Array(data);
        list = parseSidx(bytes.subarray(src.initEnd + 1), src.initEnd + 1);
        if (!list || !list.length) { fail(new Error('no index')); return; }
        self.duration = list[list.length - 1].end;
        buffer = media.addSourceBuffer(src.type);
        media.duration = self.duration;
        buffer.addEventListener('updateend', pump);
        buffer.addEventListener('error', fail);
        buffer.appendBuffer(data.slice(0, src.initEnd + 1));
      }).then(null, fail);
    }

    // A TV that never opens the source must not sit on "Loading" for ever.
    var watchdog = setTimeout(function () { fail(new Error('no start')); }, 15000);

    media.addEventListener('sourceopen', open);
    audio.addEventListener('timeupdate', pump);
    audio.addEventListener('seeking', sought);

    this.destroy = function () {
      if (dead) { return; }
      dead = true;
      clearTimeout(watchdog);
      audio.removeEventListener('timeupdate', pump);
      audio.removeEventListener('seeking', sought);
      try { root.URL.revokeObjectURL(self.url); } catch (e) { /* ignore */ }
    };
  }

  Stream.supported = supported;
  Stream.parseSidx = parseSidx;
  BC.Stream = Stream;
})(this);
