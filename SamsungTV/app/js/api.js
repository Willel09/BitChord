/* BitChord TV: client for the BitChord TV Companion HTTP API. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var DEFAULT_PORT = 8765;

  function ApiError(status, code, message) {
    this.name = 'ApiError';
    this.status = status;
    this.code = code || 'http_' + status;
    this.message = message ? BC.t(message) : BC.t('Request failed ({0})', status);
  }
  ApiError.prototype = Object.create(Error.prototype);
  ApiError.prototype.constructor = ApiError;

  /**
   * Turn what a person typed with the remote into a base URL.
   * Only plain http to private LAN addresses or local host names is accepted.
   */
  function normalizeHost(input) {
    var text = String(input || '').replace(/\s+/g, '').replace(/\/+$/, '');
    if (!text) { return null; }
    text = text.replace(/^http:\/\//i, '');
    if (/^[a-z]+:\/\//i.test(text) || text.indexOf('/') >= 0 || text.indexOf('@') >= 0) { return null; }
    var m = /^(\[[0-9a-f:]+\]|[a-z0-9.\-]+)(?::(\d{1,5}))?$/i.exec(text);
    if (!m) { return null; }
    var host = m[1].toLowerCase();
    var port = m[2] ? parseInt(m[2], 10) : DEFAULT_PORT;
    if (port < 1 || port > 65535) { return null; }
    if (!isLocalHost(host)) { return null; }
    return 'http://' + host + ':' + port;
  }

  function isLocalHost(host) {
    var v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(host);
    if (v4) {
      var a = +v4[1], b = +v4[2];
      for (var i = 1; i <= 4; i++) { if (+v4[i] > 255) { return false; } }
      return a === 10 || a === 127 || (a === 172 && b >= 16 && b <= 31) ||
        (a === 192 && b === 168) || (a === 169 && b === 254);
    }
    if (host.charAt(0) === '[') {
      var h = host.slice(1, -1);
      return h === '::1' || /^f[cd][0-9a-f]{2}:/.test(h) || /^fe[89ab][0-9a-f]:/.test(h);
    }
    // Bare or mDNS names resolve on the LAN; the companion rejects public clients anyway.
    return /^[a-z0-9\-]+(\.local|\.lan|\.home\.arpa)?$/.test(host);
  }

  /** XMLHttpRequest transport; returns Promise<{status, body}>. */
  function xhrTransport(method, url, headers, body, timeout) {
    return new Promise(function (resolve, reject) {
      var xhr = new XMLHttpRequest();
      xhr.open(method, url, true);
      xhr.timeout = timeout || 15000;
      for (var k in headers) { if (headers.hasOwnProperty(k)) { xhr.setRequestHeader(k, headers[k]); } }
      xhr.onload = function () { resolve({ status: xhr.status, body: xhr.responseText }); };
      xhr.onerror = function () { reject(new ApiError(0, 'network', 'Cannot reach the companion. Check that it is running and on this network.')); };
      xhr.ontimeout = function () { reject(new ApiError(0, 'timeout', 'The companion did not answer in time.')); };
      xhr.send(body || null);
    });
  }

  function Api(options) {
    options = options || {};
    this.base = options.base || null;
    this.token = options.token || null;
    this.transport = options.transport || xhrTransport;
    this.onUnauthorized = options.onUnauthorized || null;
  }

  Api.ApiError = ApiError;
  Api.xhrTransport = xhrTransport;
  Api.normalizeHost = normalizeHost;
  Api.isLocalHost = isLocalHost;
  Api.DEFAULT_PORT = DEFAULT_PORT;

  Api.prototype.request = function (method, path, payload) {
    if (!this.base) { return Promise.reject(new ApiError(0, 'no_server', 'No companion is set up.')); }
    var headers = { 'Accept': 'application/json' };
    if (this.token) { headers.Authorization = 'Bearer ' + this.token; }
    var body = null;
    if (payload !== undefined) { headers['Content-Type'] = 'application/json'; body = JSON.stringify(payload); }
    var self = this;
    return this.transport(method, this.base + path, headers, body).then(function (res) {
      var data = null;
      try { data = res.body ? JSON.parse(res.body) : null; } catch (e) { data = null; }
      if (res.status >= 200 && res.status < 300) {
        if (data === null) { throw new ApiError(res.status, 'bad_json', 'The companion sent an unreadable answer.'); }
        return data;
      }
      var err = new ApiError(res.status, data && data.error, data && data.message);
      if (res.status === 401 && self.onUnauthorized) { self.onUnauthorized(err); }
      throw err;
    });
  };

  Api.prototype.get = function (path) { return this.request('GET', path); };

  Api.prototype.info = function () { return this.get('/api/info'); };

  Api.prototype.pair = function (pin, device) {
    var self = this;
    var clean = String(pin || '').replace(/\D/g, '');
    if (clean.length !== 6) { return Promise.reject(new ApiError(0, 'pin_format', 'The PIN has six digits.')); }
    return this.request('POST', '/api/pair', { pin: clean, device: device || 'Samsung TV' }).then(function (data) {
      if (!data.token) { throw new ApiError(0, 'bad_pair', 'Pairing answer had no token.'); }
      self.token = data.token;
      return data;
    });
  };

  function qs(params) {
    var parts = [];
    for (var k in params) {
      if (params.hasOwnProperty(k) && params[k] !== undefined && params[k] !== null && params[k] !== '') {
        parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(params[k]));
      }
    }
    return parts.length ? '?' + parts.join('&') : '';
  }

  function seg(id) { return encodeURIComponent(String(id)); }

  Api.prototype.library = function () { return this.get('/api/library'); };
  Api.prototype.albums = function (o) { o = o || {}; return this.get('/api/albums' + qs({ sort: o.sort, offset: o.offset, limit: o.limit })); };
  Api.prototype.album = function (id) { return this.get('/api/albums/' + seg(id)); };
  Api.prototype.artists = function (o) { o = o || {}; return this.get('/api/artists' + qs({ offset: o.offset, limit: o.limit })); };
  Api.prototype.artist = function (id) { return this.get('/api/artists/' + seg(id)); };
  Api.prototype.tracks = function (o) { o = o || {}; return this.get('/api/tracks' + qs({ offset: o.offset, limit: o.limit })); };
  Api.prototype.bitchord = function () { return this.get('/api/bitchord'); };
  Api.prototype.playlists = function () { return this.get('/api/playlists'); };
  Api.prototype.playlist = function (id) { return this.get('/api/playlists/' + seg(id)); };
  Api.prototype.lyrics = function (id) { return this.get('/api/tracks/' + seg(id) + '/lyrics'); };
  Api.prototype.search = function (q) { return this.get('/api/search' + qs({ q: q })); };
  Api.prototype.shuffle = function (limit) { return this.get('/api/shuffle' + qs({ limit: limit })); };
  Api.prototype.rescan = function () { return this.request('POST', '/api/rescan', {}); };
  Api.prototype.unpair = function () { return this.request('POST', '/api/unpair', {}); };

  /** Signed, expiring stream URL for a track: {url (absolute), mime, expires}. */
  Api.prototype.source = function (trackId) {
    var self = this;
    return this.get('/api/tracks/' + seg(trackId) + '/source').then(function (src) {
      if (!src || typeof src.url !== 'string' || src.url.indexOf('/media/stream/') !== 0) {
        throw new ApiError(0, 'bad_source', 'The companion sent no playable source.');
      }
      src.url = self.media(src.url);
      return src;
    });
  };

  /** Absolute URL for a server-relative media path; ignores anything else. */
  Api.prototype.media = function (path) {
    if (!path || !this.base || typeof path !== 'string' || path.indexOf('/media/') !== 0) { return null; }
    return this.base + path;
  };

  BC.Api = Api;
})(this);
