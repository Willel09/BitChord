/* BitChord TV background service (Node on the TV, ES5).
 *
 * 1. Relay (127.0.0.1 only): sends YouTube Music API calls the way the web
 *    player does, which a packaged app cannot (YouTube refuses "Origin: file://"
 *    and scripts may not set Cookie). The session goes to music.youtube.com only.
 * 2. Link (home network, only while the TV shows a link code): receives the
 *    session and settings that BitChord on the Mac sends, encrypted with a key
 *    made from that code.
 *
 * Stores nothing on disk and logs nothing. */
'use strict';
var http = require('http');
var https = require('https');
var url = require('url');
var crypto = require('crypto');
var remote = require('./remote-service.js'); // control from a phone or computer

var PORT = 8769;
var LINK_PORT = 8770;
var LINK_MINUTES = 5;
var LINK_TRIES = 5;
var ITERATIONS = 150000;
var MAX_BODY = 6 * 1024 * 1024;
var ORIGIN = 'https://music.youtube.com';
var ALLOWED = /^https:\/\/(www|music)\.youtube\.com\/youtubei\/v1\/[a-z_\/]+(\?[A-Za-z0-9_%=&.\-]*)?$/;
var MEDIA = /^https:\/\/[a-z0-9\-]+(\.[a-z0-9\-]+)*\.googlevideo\.com\/videoplayback\?[^\s]*$/;
// Public pages animated covers are found on; see js/canvas.js.
var WEB = /^https:\/\/(music\.apple\.com\/(us\/(browse|new)|assets\/index[A-Za-z0-9_~\-]*\.js)|amp-api\.music\.apple\.com\/v1\/catalog\/us\/(search|albums\/\d+)\?[^\s]*|vivimusicanvas\.mkmdevilmi\.workers\.dev\/canvas\.json)$/;
var server = null;
var link = null;

function bytes(text, encoding) {
  return Buffer.from && Buffer.from !== Uint8Array.from ? Buffer.from(text, encoding) : new Buffer(text, encoding);
}

function reply(res, status, body, extra) {
  var headers = {
    'Content-Type': 'application/json; charset=utf-8',
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Content-Type, X-BC-Cookie, X-BC-AuthUser, X-BC-PageId, X-BC-Bearer, X-Goog-Visitor-Id',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
    'Access-Control-Expose-Headers': 'X-BC-Set-Cookie'
  };
  for (var k in extra) { if (extra.hasOwnProperty(k)) { headers[k] = extra[k]; } }
  res.writeHead(status, headers);
  res.end(body || '');
}

function readBody(req, limit, done) {
  var chunks = [], size = 0;
  req.on('data', function (c) {
    size += c.length;
    if (size > limit) { req.connection.destroy(); return; }
    chunks.push(c);
  });
  req.on('end', function () { done(Buffer.concat(chunks)); });
}

/** Google's request signature, from whichever of the three secret cookies exists. */
function signature(cookie) {
  var jar = {};
  String(cookie).split(';').forEach(function (part) {
    var i = part.indexOf('=');
    if (i > 0) { jar[part.slice(0, i).trim()] = part.slice(i + 1).trim(); }
  });
  var secret = jar.SAPISID || jar['__Secure-3PAPISID'] || jar['__Secure-1PAPISID'];
  if (!secret) { return null; }
  var now = Math.floor(Date.now() / 1000);
  return 'SAPISIDHASH ' + now + '_' + crypto.createHash('sha1').update(now + ' ' + secret + ' ' + ORIGIN).digest('hex');
}

function upstreamHeaders(incoming, host, body) {
  var headers = { 'Content-Type': 'application/json', 'Content-Length': body.length };
  if (incoming['user-agent']) { headers['User-Agent'] = incoming['user-agent']; }
  if (incoming['x-goog-visitor-id']) { headers['X-Goog-Visitor-Id'] = incoming['x-goog-visitor-id']; }
  // The Google sign-in made on the TV (js/google.js) is only accepted by YouTube's TV client.
  if (host === 'www.youtube.com' && incoming['x-bc-bearer']) { headers.Authorization = 'Bearer ' + incoming['x-bc-bearer']; }
  if (host !== 'music.youtube.com') { return headers; }
  headers.Origin = ORIGIN;
  headers['X-Origin'] = ORIGIN;
  headers.Referer = ORIGIN + '/';
  var cookie = incoming['x-bc-cookie'];
  if (cookie) {
    headers.Cookie = cookie;
    headers['X-Goog-AuthUser'] = incoming['x-bc-authuser'] || '0';
    if (incoming['x-bc-pageid']) { headers['X-Goog-PageId'] = incoming['x-bc-pageid']; }
    var auth = signature(cookie);
    if (auth) { headers.Authorization = auth; }
  }
  return headers;
}

function forward(req, res, target) {
  readBody(req, 262144, function (body) {
    var to = url.parse(target);
    var out = https.request({ hostname: to.hostname, path: to.path, method: 'POST', headers: upstreamHeaders(req.headers, to.hostname, body) }, function (up) {
      var got = [];
      up.on('data', function (c) { got.push(c); });
      up.on('end', function () {
        var fresh = (up.headers['set-cookie'] || []).map(function (c) { return c.split(';')[0]; });
        reply(res, up.statusCode, Buffer.concat(got), req.headers['x-bc-cookie'] && fresh.length ? { 'X-BC-Set-Cookie': JSON.stringify(fresh) } : {});
      });
    });
    out.setTimeout(20000, function () { out.abort(); });
    out.on('error', function () { reply(res, 502); });
    out.end(body);
  });
}

/** One byte range of an audio stream, so the player can fetch it without CORS. */
function media(req, res, target, range, hops) {
  var to = url.parse(target);
  var headers = { Range: 'bytes=' + range };
  if (req.headers['user-agent']) { headers['User-Agent'] = req.headers['user-agent']; }
  var out = https.request({ hostname: to.hostname, path: to.path, method: 'GET', headers: headers }, function (up) {
    // YouTube often sends the listener on to another of its servers.
    var next = up.headers.location && url.resolve(target, up.headers.location);
    if (up.statusCode >= 300 && up.statusCode < 400 && next && MEDIA.test(next) && hops < 4) {
      up.resume();
      return media(req, res, next, range, hops + 1);
    }
    var h = { 'Content-Type': 'application/octet-stream', 'Access-Control-Allow-Origin': '*' };
    if (up.headers['content-length']) { h['Content-Length'] = up.headers['content-length']; }
    res.writeHead(up.statusCode, h);
    up.pipe(res);
  });
  out.setTimeout(30000, function () { out.abort(); });
  out.on('error', function () { if (res.headersSent) { res.end(); } else { reply(res, 502); } });
  out.end();
}

/** One of the pages above. Apple's catalogue answers only its own web player's origin. */
function web(req, res, target, hops) {
  var to = url.parse(target);
  var headers = { 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36' };
  if (to.hostname === 'amp-api.music.apple.com') {
    headers.Origin = 'https://music.apple.com';
    headers.Referer = 'https://music.apple.com/';
    if (req.headers['x-bc-bearer']) { headers.Authorization = 'Bearer ' + req.headers['x-bc-bearer']; }
  }
  var out = https.request({ hostname: to.hostname, path: to.path, method: 'GET', headers: headers }, function (up) {
    var next = up.headers.location && url.resolve(target, up.headers.location);
    if (up.statusCode >= 300 && up.statusCode < 400 && next && WEB.test(next) && hops < 3) {
      up.resume();
      return web(req, res, next, hops + 1);
    }
    res.writeHead(up.statusCode, { 'Content-Type': 'text/plain; charset=utf-8', 'Access-Control-Allow-Origin': '*' });
    up.pipe(res);
  });
  out.setTimeout(20000, function () { out.abort(); });
  out.on('error', function () { if (res.headersSent) { res.end(); } else { reply(res, 502); } });
  out.end();
}

// ---- link -------------------------------------------------------------------

/** {salt, iv, tag, data} (base64) -> object. Throws when the code is wrong. */
function open(box, code) {
  var key = crypto.pbkdf2Sync(code, bytes(box.salt, 'base64'), ITERATIONS, 32, 'sha256');
  var tag = bytes(box.tag, 'base64');
  if (tag.length !== 16) { throw new Error('tag'); }
  var cipher = crypto.createDecipheriv('aes-256-gcm', key, bytes(box.iv, 'base64'));
  cipher.setAuthTag(tag);
  var plain = Buffer.concat([cipher.update(bytes(box.data, 'base64')), cipher.final()]);
  return JSON.parse(plain.toString('utf8'));
}

function closeListener() {
  if (link && link.listener) {
    link.listener.close();
    link.listener = null;
    clearTimeout(link.timer);
  }
}

function stopLink() {
  closeListener();
  link = null;
}

function startLink(code, secret, port, done) {
  stopLink();
  var mine = link = { code: code, secret: secret, tries: 0, state: 'waiting', payload: null, listener: null, timer: null };
  mine.listener = http.createServer(function (req, res) {
    res.setHeader('Connection', 'close');
    if (req.method !== 'POST' || req.url !== '/bitchord-link' || req.headers.origin || link !== mine || mine.state !== 'waiting') {
      res.writeHead(404); return res.end();
    }
    readBody(req, MAX_BODY, function (body) {
      if (link !== mine || mine.state !== 'waiting') { res.writeHead(404); return res.end(); }
      try { mine.payload = open(JSON.parse(body.toString('utf8')), mine.code); } catch (e) {
        mine.tries++;
        res.writeHead(403); res.end();
        if (mine.tries >= LINK_TRIES) { mine.state = 'failed'; closeListener(); }
        return;
      }
      mine.state = 'done';
      res.writeHead(200); res.end('{"ok":true}');
      closeListener();
    });
  });
  mine.listener.on('error', function () { mine.state = 'failed'; done(false); });
  mine.listener.listen(port, '0.0.0.0', function () {
    mine.timer = setTimeout(function () { mine.state = 'expired'; closeListener(); }, LINK_MINUTES * 60000);
    done(true);
  });
}

// ---- local server -----------------------------------------------------------

function handle(req, res) {
  var host = String(req.headers.host || '').split(':')[0];
  // Web pages (in the TV browser) have an http(s) origin; the app does not.
  if ((host !== '127.0.0.1' && host !== 'localhost') || /^https?:/i.test(req.headers.origin || '')) { return reply(res, 403); }
  if (req.method === 'OPTIONS') { return reply(res, 204); }
  var q = url.parse(req.url, true);
  if (req.method === 'GET' && q.pathname === '/ping') { return reply(res, 200, '{"ok":true,"v":2}'); }
  if (req.method === 'POST' && q.pathname === '/link/start') {
    return readBody(req, 1024, function (body) {
      var ask;
      try { ask = JSON.parse(body.toString('utf8')); } catch (e) { return reply(res, 400); }
      if (!/^[A-Z0-9]{12}$/.test(ask.code || '') || !ask.secret) { return reply(res, 400); }
      startLink(ask.code, String(ask.secret), LINK_PORT, function (ok) { reply(res, ok ? 200 : 500, JSON.stringify({ ok: ok })); });
    });
  }
  if (q.pathname === '/link/result' || q.pathname === '/link/stop') {
    if (!link || q.query.secret !== link.secret) { return reply(res, 200, '{"state":"none"}'); }
    if (q.pathname === '/link/stop') { stopLink(); return reply(res, 200, '{"state":"none"}'); }
    var out = JSON.stringify({ state: link.state, payload: link.payload });
    if (link.state !== 'waiting') { stopLink(); } // handed over once
    return reply(res, 200, out);
  }
  var target = String(q.query.url || '');
  if (req.method === 'GET' && q.pathname === '/media' && MEDIA.test(target) && /^\d+-\d+$/.test(q.query.range || '')) {
    return media(req, res, target, q.query.range, 0);
  }
  if (req.method === 'GET' && q.pathname === '/web' && WEB.test(target)) { return web(req, res, target, 0); }
  if (req.method !== 'POST' || q.pathname !== '/yt' || !ALLOWED.test(target)) { return reply(res, 404); }
  forward(req, res, target);
}

module.exports.onStart = function () {
  if (server) { return; }
  server = http.createServer(handle);
  server.on('error', function () { server = null; }); // already running
  server.listen(PORT, '127.0.0.1');
  remote.attach(server);
};
module.exports.onRequest = function () {};
module.exports.onExit = function () {
  stopLink();
  remote.stop();
  if (server) { server.close(); server = null; }
};
// For the tests.
module.exports.signature = signature;
module.exports.upstreamHeaders = upstreamHeaders;
module.exports.open = open;
