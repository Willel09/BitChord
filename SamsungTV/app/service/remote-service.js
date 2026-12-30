/* BitChord Connect on the TV (Node, ES5): lets paired phones and computers
 * control the music. Same protocol as AppleApp/.../PlaybackSession/Connect.
 *
 * - The page (js/remote.js) connects to ws://127.0.0.1:8769/remote. Only while
 *   it is connected is anything open on the network or advertised.
 * - Phones and computers dial ws://<tv>:47231/connect. Until a device has proved
 *   its pairing key it can do nothing but ask to pair, and that needs OK on the TV.
 * - Only commands and song titles travel here: never sound, never the sign-in.
 *
 * Pairing keys live with the page; this file stores and logs nothing. */
'use strict';
var http = require('http');
var url = require('url');
var os = require('os');
var crypto = require('crypto');
var dgram = require('dgram');

var PORT = 47231;
var PAIR_MS = 90000;
var HELLO_MS = 10000;
var REFUSALS = 5;             // refused or abandoned pairings before a pause
var REFUSED_MS = 10 * 60000;
var MAX_WAITING = 8;          // sockets that have not proved a key yet
var MAX_SESSIONS = 6;
var SMALL = 4096;             // largest frame before the key is proved
var LARGE = 1024 * 1024;
var TO_PEER = { state: 1, queue: 1, error: 1 };
var FROM_PEER = { control: 1, load: 1, release: 1, listen: 1 };

function bytes(text, encoding) {
  return Buffer.from && Buffer.from !== Uint8Array.from ? Buffer.from(text, encoding) : new Buffer(text, encoding);
}
function zeros(n) {
  if (Buffer.alloc) { return Buffer.alloc(n); }
  var b = new Buffer(n); b.fill(0); return b;
}
function parse(text) { try { return JSON.parse(text); } catch (e) { return null; } }

// ---- crypto: byte for byte with ConnectCrypto.swift ----------------------------

function hmac(key, data) { return crypto.createHmac('sha256', key).update(data).digest(); }

function hkdf(ikm, salt, info, length) {
  var prk = hmac(salt, ikm), last = zeros(0), out = zeros(0);
  for (var i = 1; out.length < length; i++) {
    last = hmac(prk, Buffer.concat([last, bytes(info, 'utf8'), bytes([i])]));
    out = Buffer.concat([out, last]);
  }
  return out.slice(0, length);
}

function transcript(clientId, serverId, clientNonce, serverNonce, clientPub, serverPub) {
  return crypto.createHash('sha256').update(Buffer.concat([
    bytes('bitchord-connect/v1 pair\u0000' + clientId + '\u0000' + serverId + '\u0000', 'utf8'),
    clientNonce, serverNonce, clientPub, serverPub])).digest();
}

function pairingCode(shared, script) {
  var n = (hmac(shared, script).readUInt32BE(0) % 0x80000000) % 1000000;
  return ('000000' + n).slice(-6);
}

function pairingKey(shared, script) { return hkdf(shared, script, 'bitchord-connect/v1 key', 32); }

function sessionKeys(key, clientNonce, serverNonce) {
  var okm = hkdf(key, Buffer.concat([clientNonce, serverNonce]), 'bitchord-connect/v1 session', 64);
  return { c2s: okm.slice(0, 32), s2c: okm.slice(32) };
}

/** Seals with a rising counter; opens only frames above the last one. */
function Channel(sendKey, receiveKey) {
  this.sendKey = sendKey;
  this.receiveKey = receiveKey;
  this.sent = 0;
  this.received = 0;
}
function iv(counter) {
  var b = zeros(12);
  b.writeUInt32BE(Math.floor(counter / 4294967296), 4);
  b.writeUInt32BE(counter % 4294967296, 8);
  return b;
}
Channel.prototype.seal = function (text) {
  var nonce = iv(++this.sent);
  var c = crypto.createCipheriv('aes-256-gcm', this.sendKey, nonce);
  var body = Buffer.concat([c.update(bytes(text, 'utf8')), c.final()]);
  return Buffer.concat([nonce.slice(4), body, c.getAuthTag()]);
};
/** Null for anything forged, damaged or replayed. */
Channel.prototype.open = function (frame) {
  if (frame.length < 24) { return null; }
  var counter = frame.readUInt32BE(0) * 4294967296 + frame.readUInt32BE(4);
  if (counter <= this.received || counter > 9007199254740991) { return null; }
  try {
    var d = crypto.createDecipheriv('aes-256-gcm', this.receiveKey, iv(counter));
    d.setAuthTag(frame.slice(frame.length - 16));
    var plain = Buffer.concat([d.update(frame.slice(8, frame.length - 16)), d.final()]);
    this.received = counter;
    return plain.toString('utf8');
  } catch (e) { return null; }
};

// ---- WebSocket, server side -------------------------------------------------------

/** Finishes the upgrade. Sets on.text / on.binary / on.close on the result. */
function Socket(req, socket, head, limit) {
  var self = this;
  this.socket = socket;
  this.limit = limit;
  this.on = {};
  this.open = true;
  var accept = crypto.createHash('sha1').update(req.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
  socket.setTimeout(0);
  socket.setNoDelay(true);
  socket.setKeepAlive(true, 60000);
  socket.write('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ' + accept + '\r\n\r\n');
  var pending = head && head.length ? head : zeros(0);
  var parts = [], size = 0, kind = 0;

  function gone() {
    if (!self.open) { return; }
    self.open = false;
    socket.destroy();
    if (self.on.close) { self.on.close(); }
  }

  function take() {
    while (self.open && pending.length >= 2) {
      var op = pending[0] & 15, fin = pending[0] & 128, length = pending[1] & 127, at = 2;
      if (!(pending[1] & 128) || (pending[0] & 112)) { return gone(); } // clients must mask; no extensions
      if (length === 126) {
        if (pending.length < 4) { return; }
        length = pending.readUInt16BE(2); at = 4;
      } else if (length === 127) {
        if (pending.length < 10) { return; }
        length = pending.readUInt32BE(2) * 4294967296 + pending.readUInt32BE(6); at = 10;
      }
      if (length + size > self.limit) { return gone(); }
      if (pending.length < at + 4 + length) { return; }
      var data = bytes(pending.slice(at + 4, at + 4 + length));
      for (var i = 0; i < length; i++) { data[i] ^= pending[at + (i & 3)]; }
      pending = pending.slice(at + 4 + length);
      if (op === 8) { return gone(); }
      if (op === 9) { self.write(10, data); continue; }
      if (op === 10) { continue; }
      if (op) { kind = op; parts = []; size = 0; }
      parts.push(data);
      size += length;
      if (!fin) { continue; }
      var whole = Buffer.concat(parts);
      parts = []; size = 0;
      if (kind === 1 && self.on.text) { self.on.text(whole.toString('utf8')); }
      if (kind === 2 && self.on.binary) { self.on.binary(whole); }
    }
  }

  socket.on('data', function (chunk) { pending = Buffer.concat([pending, chunk]); take(); });
  socket.on('error', gone);
  socket.on('close', gone);
  socket.on('end', gone);
  this.close = function () {
    if (!self.open) { return; }
    self.write(8, bytes([3, 232]));
    self.open = false;
    socket.end();
    setTimeout(function () { socket.destroy(); }, 1000);
    if (self.on.close) { self.on.close(); }
  };
  if (pending.length) { process.nextTick(take); }
}
Socket.prototype.write = function (op, data) {
  if (!this.open) { return; }
  var n = data.length;
  var head = n < 126 ? bytes([128 | op, n]) : zeros(n < 65536 ? 4 : 10);
  if (n >= 126) {
    head[0] = 128 | op;
    head[1] = n < 65536 ? 126 : 127;
    if (n < 65536) { head.writeUInt16BE(n, 2); } else { head.writeUInt32BE(n, 6); }
  }
  // A phone that fell asleep reads nothing: drop it instead of queueing for it.
  if (this.socket.bufferSize > LARGE) { this.socket.destroy(); return; }
  this.socket.write(Buffer.concat([head, data]));
};
Socket.prototype.text = function (message) { this.write(1, bytes(JSON.stringify(message), 'utf8')); };

function isWebSocket(req) {
  return String(req.headers.upgrade).toLowerCase() === 'websocket' && !!req.headers['sec-websocket-key'];
}

// ---- Bonjour (mDNS) ------------------------------------------------------------------

function isPrivate(address) {
  var a = String(address || '').replace(/^::ffff:/i, '');
  return /^(127\.|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a) || a === '::1' || /^f(e[89ab]|[cd])/i.test(a);
}

function addresses() {
  var out = [], all = os.networkInterfaces();
  Object.keys(all).forEach(function (name) {
    all[name].forEach(function (i) {
      if ((i.family === 'IPv4' || i.family === 4) && !i.internal && isPrivate(i.address)) { out.push(i.address); }
    });
  });
  return out;
}

function dnsName(labels) {
  return Buffer.concat(labels.map(function (l) { var b = bytes(l, 'utf8').slice(0, 63); return Buffer.concat([bytes([b.length]), b]); }).concat([bytes([0])]));
}
function u16(n) { return bytes([(n >> 8) & 255, n & 255]); }

/** The questions in a query: [{name, type}], or null. */
function questions(packet) {
  if (packet.length < 12 || (packet[2] & 128)) { return null; }
  var count = packet.readUInt16BE(4), at = 12, out = [];
  while (count-- > 0) {
    var labels = [], p = at, jumped = false, hops = 0;
    for (;;) {
      if (p >= packet.length || hops > 20) { return null; }
      var n = packet[p];
      if ((n & 192) === 192) {
        if (!jumped) { at = p + 2; }
        jumped = true; hops++;
        p = (n & 63) * 256 + packet[p + 1];
        continue;
      }
      p++;
      if (!n) { break; }
      labels.push(packet.slice(p, p + n).toString('utf8'));
      p += n;
    }
    if (!jumped) { at = p; }
    if (at + 4 > packet.length) { return null; }
    out.push({ name: labels.join('.').toLowerCase(), type: packet.readUInt16BE(at) });
    at += 4;
  }
  return out;
}

function Bonjour(id, name, port, mdnsPort) {
  var type = ['_bitchord', '_tcp', 'local'];
  var instance = [name.replace(/\./g, ' ').slice(0, 40) + ' ' + id.slice(0, 4)].concat(type);
  var host = ['bitchord-' + id.slice(0, 12), 'local'];
  var socket = null, sequence = 0, timers = [], unique = 0x8001;

  function record(labels, kind, ttl, data, shared) {
    return Buffer.concat([dnsName(labels), u16(kind), u16(shared ? 1 : unique), u16(0), u16(ttl), u16(data.length), data]);
  }
  /** @param question  a plain DNS client's own question (RFC 6762, 6.7) to answer */
  function packet(ttl, reply, question) {
    unique = question ? 1 : 0x8001; // plain DNS has no cache-flush bit
    var txt = Buffer.concat(['id=' + id, 'name=' + name, 's=' + sequence].map(function (t) {
      var b = bytes(t, 'utf8').slice(0, 255); return Buffer.concat([bytes([b.length]), b]);
    }));
    var records = [
      record(type, 12, ttl, dnsName(instance), true),
      record(instance, 33, ttl, Buffer.concat([u16(0), u16(0), u16(port), dnsName(host)])),
      record(instance, 16, ttl, txt)
    ].concat(addresses().map(function (a) { return record(host, 1, ttl, bytes(a.split('.').map(Number))); }));
    return Buffer.concat([u16(reply || 0), u16(0x8400), u16(question ? 1 : 0), u16(records.length), u16(0), u16(0), question || zeros(0)].concat(records));
  }
  function send(data, toPort, to) {
    if (!socket) { return; }
    try { socket.send(data, 0, data.length, toPort || 5353, to || '224.0.0.251', function () {}); } catch (e) { /* network down */ }
  }
  function announce() {
    send(packet(120));
    timers.push(setTimeout(function () { send(packet(120)); }, 1000));
  }

  try {
    socket = dgram.createSocket({ type: 'udp4', reuseAddr: true });
    socket.on('error', function () { try { socket.close(); } catch (e) { /* closed */ } socket = null; });
    socket.on('message', function (data, from) {
      if (!isPrivate(from.address)) { return; }
      var asked = null;
      try { asked = questions(data); } catch (e) { return; }
      var mine = [type.join('.'), instance.join('.').toLowerCase(), host.join('.')];
      if (!asked || !asked.some(function (q) { return mine.indexOf(q.name) >= 0; })) { return; }
      if (from.port !== 5353) {
        send(packet(10, data.readUInt16BE(0), Buffer.concat([dnsName(asked[0].name.split('.')), u16(asked[0].type), u16(1)])), from.port, from.address);
        return;
      }
      send(packet(120));
    });
    socket.bind(mdnsPort || 5353, function () {
      addresses().forEach(function (a) { try { socket.addMembership('224.0.0.251', a); } catch (e) { /* that network only */ } });
      try { socket.setMulticastTTL(255); } catch (e) { /* default */ }
      announce();
    });
  } catch (e) { socket = null; }

  /** Paired devices take a changed counter as "try me now". */
  this.touch = function () { sequence++; announce(); };
  this.stop = function () {
    timers.forEach(clearTimeout);
    if (!socket) { return; }
    var last = socket;
    send(packet(0));
    socket = null;
    setTimeout(function () { try { last.close(); } catch (e) { /* closed */ } }, 200);
  };
}

// ---- Connect listener --------------------------------------------------------------------

/** @param me   {id, name, peers: {id: {key, name}}} from the page
 *  @param tell function(message) to the page */
function Hub(me, tell, port, mdnsPort) {
  var peers = me.peers || {};
  var sessions = {};   // peer id -> {socket, channel, info}
  var waiting = 0, pairing = null, refused = 0, refusedAt = 0;
  var visible = true, bonjour = null, closed = false, bound = 0;

  function sealed(session, message) { session.socket.write(2, session.channel.seal(JSON.stringify(message))); }

  function listPeers() {
    tell({ op: 'peers', linked: Object.keys(sessions).map(function (id) { return { id: id, name: sessions[id].info.name }; }) });
  }

  function endPairing(accepted) {
    var p = pairing;
    if (!p) { return; }
    pairing = null;
    clearTimeout(p.timer);
    if (!accepted) { refused++; refusedAt = Date.now(); } else { refused = 0; }
    tell({ op: 'pairingEnd' });
    p.decide(accepted);
  }

  function begin(socket, channel, hello) {
    var info = { name: String(hello.name || 'Device').slice(0, 60), platform: String(hello.platform || ''), form: String(hello.form || '') };
    var old = sessions[hello.id];
    var session = sessions[hello.id] = { socket: socket, channel: channel, info: info };
    if (old) { old.socket.close(); }
    socket.limit = LARGE;
    socket.on.text = null;
    socket.on.binary = function (data) {
      var message = parse(channel.open(data));
      if (!message) { return; }
      if (message.t === 'ping') { sealed(session, { t: 'pong', at: message.at }); return; }
      if (message.t === 'device') { info.name = String(message.name || info.name).slice(0, 60); listPeers(); return; }
      if (!FROM_PEER[message.t]) { return; }
      // The TV freezes a page that is not on screen; say so instead of staying silent.
      if (!visible) { sealed(session, { t: 'error', code: 'background', message: 'Open BitChord on the TV first.' }); return; }
      tell({ op: 'message', from: hello.id, message: message });
    };
    socket.on.close = function () {
      if (sessions[hello.id] !== session) { return; }
      delete sessions[hello.id];
      tell({ op: 'closed', id: hello.id });
      listPeers();
    };
    sealed(session, { t: 'device', name: me.name, host: addresses()[0], port: bound });
    tell({ op: 'opened', id: hello.id });
    listPeers();
  }

  function greet(socket) {
    var hello = null, clientNonce, serverNonce = crypto.randomBytes(16), proving = null;
    var counted = true;
    waiting++;
    function settled() { if (counted) { counted = false; waiting--; clearTimeout(timer); } }
    function fail(code) { if (code) { socket.text({ t: 'error', code: code }); } socket.close(); }
    var timer = setTimeout(function () { fail(); }, HELLO_MS);
    socket.on.close = function () {
      settled();
      if (pairing && pairing.socket === socket) { endPairing(false); }
    };

    function startPairing(offer) {
      var pub = bytes(String(offer.pub || ''), 'base64');
      if (pub.length !== 65 || pub[0] !== 4) { return fail(); }
      if (Date.now() - refusedAt > REFUSED_MS) { refused = 0; }
      if (pairing || refused >= REFUSALS || !visible) { return fail(pairing ? 'busy' : 'declined'); }
      var ecdh = crypto.createECDH('prime256v1'), mine, shared;
      try { mine = ecdh.generateKeys(); shared = ecdh.computeSecret(pub); } catch (e) { return fail(); }
      var script = transcript(hello.id, me.id, clientNonce, serverNonce, pub, mine);
      socket.text({ t: 'pair', pub: mine.toString('base64') });
      clearTimeout(timer);
      pairing = {
        socket: socket, token: crypto.randomBytes(8).toString('hex'),
        timer: setTimeout(function () { endPairing(false); }, PAIR_MS),
        decide: function (accepted) {
          if (!socket.open) { return; }
          if (!accepted) { return fail('declined'); }
          var key = pairingKey(shared, script), keys = sessionKeys(key, clientNonce, serverNonce);
          proving = { key: key, channel: new Channel(keys.s2c, keys.c2s) };
          timer = setTimeout(function () { fail(); }, HELLO_MS);
          socket.write(2, proving.channel.seal(JSON.stringify({ t: 'ready', name: me.name })));
        }
      };
      tell({ op: 'pairing', token: pairing.token, name: String(hello.name || 'A device').slice(0, 60), code: pairingCode(shared, script) });
    }

    socket.on.text = function (text) {
      var m = parse(text);
      if (!m) { return fail(); }
      if (hello) { return m.t === 'pair' && !proving && !(pairing && pairing.socket === socket) ? startPairing(m) : fail(); }
      clientNonce = bytes(String(m.nonce || ''), 'base64');
      if (m.t !== 'hello' || typeof m.id !== 'string' || !/^[\w\-]{1,64}$/.test(m.id) || clientNonce.length !== 16) { return fail(); }
      if (m.v !== 1) { return fail('version'); }
      if (!sessions[m.id] && Object.keys(sessions).length >= MAX_SESSIONS) { return fail('busy'); }
      hello = m;
      socket.text({ t: 'hello', v: 1, id: me.id, name: me.name, platform: 'Tizen', form: 'tv', app: 'bitchord-tv',
        nonce: serverNonce.toString('base64'), known: peers.hasOwnProperty(m.id) });
    };

    socket.on.binary = function (data) {
      if (!hello || (pairing && pairing.socket === socket)) { return fail(); }
      var channel, m;
      if (proving) {
        m = parse(proving.channel.open(data));
        if (!m || m.t !== 'ready') { return fail(); }
        var peer = { key: proving.key.toString('base64'), name: String(hello.name || 'Device').slice(0, 60) };
        peers[hello.id] = peer;
        tell({ op: 'paired', id: hello.id, peer: peer });
        settled();
        return begin(socket, proving.channel, hello);
      }
      if (!peers.hasOwnProperty(hello.id)) { return fail('unpaired'); }
      var keys = sessionKeys(bytes(peers[hello.id].key, 'base64'), clientNonce, serverNonce);
      channel = new Channel(keys.s2c, keys.c2s);
      m = parse(channel.open(data));
      if (!m || m.t !== 'ready') { return fail('unpaired'); }
      socket.write(2, channel.seal(JSON.stringify({ t: 'ready', name: me.name })));
      settled();
      begin(socket, channel, hello);
    };
  }

  var server = http.createServer(function (req, res) { res.writeHead(404, { Connection: 'close' }); res.end(); });
  server.on('upgrade', function (req, socket, head) {
    // Web pages always send an http(s) origin; the apps never do.
    if (closed || !isWebSocket(req) || url.parse(req.url).pathname !== '/connect' || waiting >= MAX_WAITING ||
        /^https?:/i.test(req.headers.origin || '') || !isPrivate(socket.remoteAddress)) { socket.destroy(); return; }
    greet(new Socket(req, socket, head, SMALL));
  });
  var retried = false;
  server.on('error', function () {
    if (closed) { return; }
    if (!retried) { retried = true; server.listen(0, '0.0.0.0'); return; }
    tell({ op: 'ready', port: 0, addresses: [] });
  });
  server.on('listening', function () {
    bound = server.address().port;
    bonjour = new Bonjour(me.id, me.name, bound, mdnsPort);
    tell({ op: 'ready', port: bound, addresses: addresses() });
  });
  server.listen(port, '0.0.0.0');

  this.handle = function (m) {
    if (m.op === 'send' && m.message && TO_PEER[m.message.t]) {
      Object.keys(sessions).forEach(function (id) {
        if (!m.to || m.to.indexOf(id) >= 0) { sealed(sessions[id], m.message); }
      });
    } else if (m.op === 'pair' && pairing && m.token === pairing.token) {
      endPairing(m.ok === true);
    } else if (m.op === 'forget') {
      delete peers[m.id];
      if (sessions[m.id]) { sessions[m.id].socket.close(); }
    } else if (m.op === 'visible') {
      visible = m.on === true;
    } else if (m.op === 'touch' && bonjour) {
      bonjour.touch();
    }
  };
  this.stop = function () {
    closed = true;
    tell = function () {};
    endPairing(false);
    if (bonjour) { bonjour.stop(); }
    Object.keys(sessions).forEach(function (id) { sessions[id].socket.close(); });
    server.close();
  };
}

// ---- the page's side ------------------------------------------------------------------------

var hub = null, page = null;

function stop() {
  if (hub) { hub.stop(); hub = null; }
  if (page) { var p = page; page = null; p.close(); }
}

/** @param server  the relay's own 127.0.0.1 server
 *  @param options tests only: {port, mdnsPort} */
function attach(server, options) {
  options = options || {};
  server.on('upgrade', function (req, socket, head) {
    var host = String(req.headers.host || '').split(':')[0];
    if ((host !== '127.0.0.1' && host !== 'localhost') || /^https?:/i.test(req.headers.origin || '') ||
        !isWebSocket(req) || url.parse(req.url).pathname !== '/remote') { socket.destroy(); return; }
    var mine = new Socket(req, socket, head, LARGE);
    mine.on.text = function (text) {
      var m = parse(text);
      if (!m) { return; }
      if (m.op === 'start' && /^[0-9a-f]{24}$/.test(m.id || '')) {
        stop();
        page = mine;
        hub = new Hub({ id: m.id, name: String(m.name || 'Samsung TV').slice(0, 60), peers: m.peers || {} },
          function (out) { mine.text(out); }, options.port === undefined ? PORT : options.port, options.mdnsPort);
      } else if (page === mine && hub) { hub.handle(m); }
    };
    mine.on.close = function () { if (page === mine) { page = null; stop(); } };
  });
}

module.exports = { attach: attach, stop: stop, Channel: Channel, transcript: transcript, pairingCode: pairingCode,
  pairingKey: pairingKey, sessionKeys: sessionKeys, questions: questions };
