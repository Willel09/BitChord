// Controlled from a phone, in Chromium (the engine family of Tizen TVs), muted
// and offscreen: pairing sheet, real YouTube playback started by the phone,
// Settings. Needs the internet and Electron; run it as chromium_player.js.
const { app, BrowserWindow } = require('electron');
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');

app.commandLine.appendSwitch('mute-audio');
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
const ROOT = path.join(__dirname, '..', '..');
const OUT = path.join(ROOT, 'build', 'chromium');
// A copy on its own ports, so another test's relay is not in the way.
const APP = fs.mkdtempSync(path.join(require('os').tmpdir(), 'bitchord-tv-'));
fs.cpSync(path.join(ROOT, 'app'), APP, { recursive: true });
[['service/service.js', '8769', '18769'], ['js/ytm.js', '8769', '18769'], ['js/remote.js', '8769', '18769'], ['service/remote-service.js', '47231', '57231']].forEach(([file, from, to]) => {
  const f = path.join(APP, file);
  fs.writeFileSync(f, fs.readFileSync(f, 'utf8').split(from).join(to));
});
app.on('quit', () => fs.rmSync(APP, { recursive: true, force: true }));
const remote = require(path.join(APP, 'service', 'remote-service.js'));
const sleep = (s) => new Promise((r) => setTimeout(r, s * 1000));
const CODES = { down: 40, ok: 13 };
let failed = 0;
const check = (name, ok, detail) => { console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || detail === undefined ? '' : ' ' + JSON.stringify(detail))); if (!ok) failed++; };

/** Just enough of a WebSocket client; Electron's Node has none. */
function client(port) {
  const s = require('net').connect(port, '127.0.0.1');
  let got = Buffer.alloc(0), up = false;
  const ws = { send: (m) => {
    const b = Buffer.from(m), op = typeof m === 'string' ? 129 : 130;
    s.write(Buffer.concat([Buffer.from(b.length < 126 ? [op, 128 | b.length] : [op, 254, b.length >> 8, b.length & 255]), Buffer.alloc(4), b]));
  } };
  s.write('GET /connect HTTP/1.1\r\nHost: tv\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: AAAAAAAAAAAAAAAAAAAAAA==\r\nSec-WebSocket-Version: 13\r\n\r\n');
  s.on('error', () => {});
  s.on('data', (d) => {
    got = Buffer.concat([got, d]);
    if (!up) { const i = got.indexOf('\r\n\r\n'); if (i < 0) return; got = got.subarray(i + 4); up = true; ws.onopen(); }
    while (got.length >= 2) {
      const n = got[1] < 126 ? got[1] : got.length < 4 ? Infinity : got.readUInt16BE(2), at = got[1] < 126 ? 2 : 4;
      if (got.length < at + n) return;
      const body = got.subarray(at, at + n), op = got[0] & 15;
      got = got.subarray(at + n);
      if (op === 1) ws.onmessage({ data: body.toString() });
      if (op === 2) ws.onmessage({ data: body });
    }
  });
  return ws;
}

/** A paired phone: hello, pair (code to `onCode`), then sealed messages. */
function phone(port, onCode) {
  const ws = client(port);
  const nonce = crypto.randomBytes(16), ecdh = crypto.createECDH('prime256v1'), pub = ecdh.generateKeys();
  const p = { inbox: [], ready: false, last: (t) => p.inbox.filter((m) => m.t === t).pop() };
  let server, key, channel;
  ws.onopen = () => ws.send(JSON.stringify({ t: 'hello', v: 1, id: 'test-phone', name: "Test iPhone", platform: 'iOS', form: 'phone', app: 'test', nonce: nonce.toString('base64') }));
  ws.onmessage = (e) => {
    if (typeof e.data === 'string') {
      const m = JSON.parse(e.data);
      if (m.t === 'hello') { server = m; ws.send(JSON.stringify({ t: 'pair', pub: pub.toString('base64') })); }
      if (m.t === 'pair') {
        const theirs = Buffer.from(m.pub, 'base64'), shared = ecdh.computeSecret(theirs), sn = Buffer.from(server.nonce, 'base64');
        const script = remote.transcript('test-phone', server.id, nonce, sn, pub, theirs);
        const keys = remote.sessionKeys(remote.pairingKey(shared, script), nonce, sn);
        channel = new remote.Channel(keys.c2s, keys.s2c);
        onCode(remote.pairingCode(shared, script));
      }
      return;
    }
    const m = JSON.parse(channel.open(Buffer.from(e.data)));
    if (m.t === 'ready') { p.ready = true; ws.send(channel.seal(JSON.stringify({ t: 'ready' }))); } else { p.inbox.push(m); }
  };
  p.send = (m) => ws.send(channel.seal(JSON.stringify(m)));
  return p;
}

app.whenReady().then(async () => {
  if (app.dock) app.dock.hide();
  fs.mkdirSync(OUT, { recursive: true });
  require(path.join(APP, 'service', 'service.js')).onStart();
  const win = new BrowserWindow({ width: 1920, height: 1080, useContentSize: true, show: false, webPreferences: { offscreen: true, backgroundThrottling: false } });
  win.webContents.setAudioMuted(true);
  const js = (code) => win.webContents.executeJavaScript(`(function(){${code}})()`);
  const key = async (name) => { await js(`var e = new KeyboardEvent('keydown', {bubbles:true}); Object.defineProperty(e,'keyCode',{get:function(){return ${CODES[name]}}}); document.dispatchEvent(e);`); await sleep(0.3); };
  const shot = async (name) => { await sleep(0.6); fs.writeFileSync(path.join(OUT, name + '.png'), (await win.webContents.capturePage()).toPNG()); };
  const until = async (test, seconds) => { for (let i = 0; i < seconds * 4; i++) { if (await test()) return true; await sleep(0.25); } return false; };
  const index = path.join(APP, 'index.html');
  await win.loadFile(index);
  await js(`localStorage.clear(); localStorage.setItem('bitchord.tv.settings.v1', JSON.stringify({ mode: 'youtube' }));`);
  await win.loadFile(index);
  await sleep(4);

  let code = null;
  const p = phone(57231, (c) => { code = c; });
  const sheet = () => js(`return document.getElementById('sheet').hidden ? '' : document.getElementById('sheet').textContent;`);
  await until(async () => code && await sheet(), 8);
  const text = await sheet();
  check('the TV asks, with the phone\'s code', !!code && text.replace(/\s/g, '').includes(code), { code, text });
  check('No has the focus', await js(`var f = document.querySelector('#sheet .focused, #sheet .focus'); return !f || f.textContent === BC.t('No');`));
  await shot('remote-pairing');
  await key('down');
  await key('ok');
  check('Yes on the remote control pairs', await until(() => p.ready && p.last('state'), 5));

  p.send({ t: 'load', index: 0, positionMs: 60000, playing: true, tracks: [
    { id: 'dQw4w9WgXcQ', title: 'Never Gonna Give You Up', artist: 'Rick Astley', durationMs: 213000, thumbnail: 'https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg' },
    { id: 'fJ9rUzIMcZQ', title: 'Bohemian Rhapsody', artist: 'Queen', durationMs: 355000 }] });
  const audio = () => js(`var a = document.getElementById('audio'); return { t: a.currentTime, paused: a.paused, muted: a.muted, bar: document.getElementById('bar-title').textContent };`);
  let a;
  const played = await until(async () => { a = await audio(); return !a.paused && a.t > 61 && a.t < 90; }, 25);
  check('the TV streams the phone\'s song itself, from where it was', played && a.bar === 'Never Gonna Give You Up' && !a.muted, a);
  check('and tells the phone', p.last('state').playing && p.last('state').positionMs > 55000 && p.last('queue').tracks.length >= 2, p.last('state'));
  p.send({ t: 'control', action: 'pause' });
  check('pause from the phone', await until(async () => (await audio()).paused && !p.last('state').playing, 5));

  await js(`document.querySelector('#rail [data-view=settings]').click();`);
  check('Settings lists the phone', await until(() => js(`return /Test iPhone/.test(document.getElementById('main').textContent);`), 5));
  await shot('remote-settings');
  console.log(failed ? failed + ' failed' : 'all passed');
  app.exit(failed ? 1 : 0);
}).catch((e) => { console.error(e); app.exit(1); });
