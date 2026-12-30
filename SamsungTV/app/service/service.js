/* BitChord TV background service (Node on the TV, ES5).
 * YouTube refuses API calls that say they come from a packaged app
 * ("Origin: file://"). This relay, on the TV itself, sends them without that
 * header. It only listens on the TV (127.0.0.1), only forwards to YouTube's
 * API, stores nothing and logs nothing. */
'use strict';
var http = require('http');
var https = require('https');
var url = require('url');
var remote = require('./remote-service.js'); // control from a phone or computer

var PORT = 8769;
var ALLOWED = /^https:\/\/(www|music)\.youtube\.com\/youtubei\/v1\/[a-z_\/]+(\?prettyPrint=false)?$/;
var server = null;

function reply(res, status, body) {
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'Authorization, Content-Type',
    'Access-Control-Allow-Methods': 'GET, POST, OPTIONS'
  });
  res.end(body || '');
}

function handle(req, res) {
  var host = String(req.headers.host || '').split(':')[0];
  if (host !== '127.0.0.1' && host !== 'localhost') { return reply(res, 403); }
  if (req.method === 'OPTIONS') { return reply(res, 204); }
  var q = url.parse(req.url, true);
  if (req.method === 'GET' && q.pathname === '/ping') { return reply(res, 200, '{"ok":true}'); }
  var target = String(q.query.url || '');
  if (req.method !== 'POST' || q.pathname !== '/yt' || !ALLOWED.test(target)) { return reply(res, 404); }
  var chunks = [], size = 0;
  req.on('data', function (c) {
    size += c.length;
    if (size > 262144) { req.connection.destroy(); return; }
    chunks.push(c);
  });
  req.on('end', function () {
    var to = url.parse(target);
    var body = Buffer.concat(chunks);
    var headers = { 'Content-Type': 'application/json', 'Content-Length': body.length };
    if (req.headers.authorization) { headers.Authorization = req.headers.authorization; }
    if (req.headers['user-agent']) { headers['User-Agent'] = req.headers['user-agent']; }
    var out = https.request({ hostname: to.hostname, path: to.path, method: 'POST', headers: headers }, function (up) {
      var got = [];
      up.on('data', function (c) { got.push(c); });
      up.on('end', function () { reply(res, up.statusCode, Buffer.concat(got)); });
    });
    out.setTimeout(20000, function () { out.abort(); });
    out.on('error', function () { reply(res, 502); });
    out.end(body);
  });
}

module.exports.onStart = function () {
  if (server) { return; }
  server = http.createServer(handle);
  server.on('error', function () { server = null; }); // already running
  server.listen(PORT, '127.0.0.1');
  remote.attach(server);
};
module.exports.onRequest = function () {};
module.exports.onExit = function () { remote.stop(); if (server) { server.close(); server = null; } };
