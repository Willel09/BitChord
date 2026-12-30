/* BitChord TV: formatting and settings helpers. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  function pad2(n) { return n < 10 ? '0' + n : String(n); }

  BC.formatTime = function (seconds) {
    var s = Math.max(0, Math.floor(+seconds || 0));
    var h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
    return h ? h + ':' + pad2(m) + ':' + pad2(r) : m + ':' + pad2(r);
  };

  BC.formatTotal = function (seconds) {
    var m = Math.round((+seconds || 0) / 60);
    if (m < 60) { return m + ' min'; }
    return Math.floor(m / 60) + ' hr ' + (m % 60) + ' min';
  };

  BC.plural = function (n, one, many) { return n + ' ' + (n === 1 ? one : (many || one + 's')); };

  BC.escape = function (text) {
    return String(text === undefined || text === null ? '' : text)
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  };

  // YouTube's video pictures. The 4:3 files are the 16:9 picture with black bars
  // baked in above and below; a song's picture has the square cover in its middle.
  var VIDEO_PICTURE = /^(https:\/\/[^\/]+\.ytimg\.com\/vi(?:_webp)?\/[^\/]+\/)(\w+)\.(jpg|webp)(?:[?].*)?$/;
  var BARRED = /^(0|default|hqdefault|sddefault)$/;

  /** The side of the square cover in a w x h picture, without baked-in bars. */
  BC.coverSide = function (w, h) {
    var ratio = w / h;
    return Math.min(w, ratio > 1.3 && ratio < 1.37 ? h * 0.75 : h);
  };

  /** Best cover in a `thumbnails` list: a square one if there is any, else the one with the largest middle. */
  BC.bestCover = function (list) {
    var best = null, top = -1;
    (list || []).forEach(function (t) {
      if (!t || !t.url) { return; }
      var w = +t.width || 0, h = +t.height || 0;
      var score = w && h ? BC.coverSide(w, h) + (Math.abs(w / h - 1) < 0.03 ? 1e6 : 0) : 0;
      if (score >= top) { best = t.url; top = score; }
    });
    if (!best) { return null; }
    return best.replace(/^\/\//, 'https://').replace(/=w\d+-h\d+/, '=w544-h544');
  };

  /** A video picture as its small 16:9 file, which always exists and has no bars.
   * `barredOnly`: leave the larger 16:9 files as they are. */
  BC.wideCover = function (url, barredOnly) {
    var m = VIDEO_PICTURE.exec(url || '');
    if (!m || !(BARRED.test(m[2]) || (!barredOnly && /^(hq720|maxresdefault)$/.test(m[2])))) { return url; }
    return m[1] + 'mqdefault.' + m[3];
  };

  /** Settings persisted in localStorage (host, token, volume). */
  function Settings(storage, key) {
    this.storage = storage;
    this.key = key || 'bitchord.tv.settings.v1';
    this.data = {};
    try { this.data = JSON.parse(storage.getItem(this.key) || '{}') || {}; } catch (e) { this.data = {}; }
  }
  Settings.prototype.get = function (k, fallback) { return this.data.hasOwnProperty(k) ? this.data[k] : fallback; };
  Settings.prototype.set = function (k, v) {
    if (v === undefined || v === null) { delete this.data[k]; } else { this.data[k] = v; }
    try { this.storage.setItem(this.key, JSON.stringify(this.data)); } catch (e) { /* storage full */ }
  };
  BC.Settings = Settings;
})(this);
