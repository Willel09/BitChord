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
