// The TV half of scripts/check-connect-tv.sh: the real service and the real
// page modules, in Swedish, with a stand-in for <audio>, YouTube and the screen. Starts the
// Swift peer (argv[2]) and answers what it asks over stdin/stdout.
'use strict';
const http = require('http');
const net = require('net');
const path = require('path');
const crypto = require('crypto');
const dgram = require('dgram');
const { spawn, execFile } = require('child_process');
const APP = path.join(__dirname, '..', '..', 'SamsungTV', 'app');
const service = require(path.join(APP, 'service', 'remote-service.js'));

let failures = 0;
const check = (name, ok, detail) => { if (!ok) failures++; console.log(`  ${ok ? 'ok  ' : 'FAIL'} ${name}${ok || detail === undefined ? '' : ' ' + JSON.stringify(detail)}`); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (test, ms = 5000) => { for (let i = 0; i < ms / 25; i++) { if (test()) return true; await sleep(25); } return !!test(); };

// ---- the shared crypto vector ---------------------------------------------------
{
  const hex = (x) => Buffer.from(x, 'hex');
  const pair = (b) => { const e = crypto.createECDH('prime256v1'); e.setPrivateKey(Buffer.alloc(32, b)); return e; };
  const a = pair(0x11), b = pair(0x22), cn = hex('000102030405060708090a0b0c0d0e0f'), sn = hex('101112131415161718191a1b1c1d1e1f');
  const shared = a.computeSecret(b.getPublicKey());
  const script = service.transcript('pc-1', 'phone-1', cn, sn, a.getPublicKey(), b.getPublicKey());
  const key = service.pairingKey(shared, script), keys = service.sessionKeys(key, cn, sn);
  const frame = new service.Channel(keys.c2s, keys.s2c).seal('{"t":"ready"}');
  check('the TV matches the shared crypto vector', service.pairingCode(shared, script) === '015679' &&
    key.toString('hex') === '4395c41fe2edb50476682d294cc441beb83c3721cb756b86afe3a516db84d6bb' &&
    frame.toString('hex') === '0000000000000001127adc3851297a36a8a24bdb9988b8f379cba30a0503bff86b86cd81b0');
  const other = new service.Channel(keys.s2c, keys.c2s);
  check('a replayed or damaged frame is refused', other.open(frame) !== null && other.open(frame) === null &&
    new service.Channel(keys.s2c, keys.c2s).open(Buffer.concat([frame.slice(0, -1), Buffer.from([1])])) === null);
}

// ---- the page ------------------------------------------------------------------------
class Audio {
  constructor() { this.h = {}; this.src = ''; this.volume = 0.5; this.muted = false; this.paused = true; this.duration = 200; this.at = 0; this.from = 0; }
  get currentTime() { return this.paused ? this.at : this.at + (Date.now() - this.from) / 1000; }
  set currentTime(v) { this.at = v; this.from = Date.now(); }
  addEventListener(n, f) { (this.h[n] = this.h[n] || []).push(f); }
  fire(n) { (this.h[n] || []).forEach((f) => f({ type: n })); }
  canPlayType() { return 'maybe'; }
  load() { this.at = 0; }
  removeAttribute() { this.src = ''; }
  play() { this.from = Date.now(); this.paused = false; return Promise.resolve().then(() => this.fire('playing')); }
  pause() { if (!this.paused) { this.at = this.currentTime; this.paused = true; this.fire('pause'); } }
}
const SECRET = 'SAPISID=do-not-leak-this';
const sent = [];
class SpySocket extends WebSocket { send(m) { sent.push(m); super.send(m); } }
let tvVolume = 30, volumeChanged = null;
let hidden = false;
const onVisibility = [];
const root = { WebSocket: SpySocket, crypto: crypto.webcrypto, navigator: { language: 'sv-SE' },
  document: { get hidden() { return hidden; }, addEventListener: (n, f) => onVisibility.push(f) },
  tizen: { tvaudiocontrol: { getVolume: () => tvVolume, setVolume: (v) => { tvVolume = v; volumeChanged(v); }, setVolumeChangeListener: (f) => { volumeChanged = f; } } } };
const fs = require('fs');
['i18n', 'util', 'queue', 'player', 'sleep', 'resume', 'remote'].forEach((name) => {
  const src = fs.readFileSync(path.join(APP, 'js', name + '.js'), 'utf8').replace(/\}\)\(this\);\s*$/, '})(root);');
  new Function('root', src)(root);
});
const BC = root.BC;
const saved = {};
const settings = new BC.Settings({ getItem: (k) => saved[k] || null, setItem: (k, v) => { saved[k] = v; } });
settings.set('session', SECRET);
const audio = new Audio();
const queue = new BC.Queue();
let offline = false;
const player = new BC.Player(audio, { source: (id) => sleep(30).then(() => {
  if (offline) throw { code: 'network' };
  return { url: 'https://x.googlevideo.com/videoplayback?sig=' + SECRET + id, mime: 'audio/mp4' };
}) }, queue);
const disk = new Map();
const resume = BC.Resume.install({ player, queue, owner: () => 'youtube:me',
  storage: { getItem: (k) => disk.get(k) || null, setItem: (k, v) => disk.set(k, v), removeItem: (k) => disk.delete(k) } });
let clock = 0;
const timer = new BC.Sleep(player, { now: () => clock, later: () => 0, cancel() {} });
setInterval(() => { if (!audio.paused) audio.fire('timeupdate'); }, 250).unref();
let sheet = null, modes = 0, youtube = false;
const views = { settings: () => Promise.resolve({ html: '<div class="page"></div>' }) };

// macOS may keep this terminal off the local network; then Bonjour cannot be
// tried live, and the TV's answers are checked with dig instead.
const multicast = () => new Promise((r) => { const s = dgram.createSocket('udp4'); s.send(Buffer.alloc(12), 5353, '224.0.0.251', (e) => { s.close(); r(!e); }); });
const MDNS = 20000 + process.pid % 20000;
let live = false;

const relay = http.createServer((q, r) => r.end());
let remote;
const ops = [];

relay.listen(0, '127.0.0.1', async () => {
  live = await multicast();
  service.attach(relay, { port: 0, mdnsPort: live ? undefined : MDNS });
  const relayPort = relay.address().port;
  root.WebSocket = class extends SpySocket { constructor() { super('ws://127.0.0.1:' + relayPort + '/remote'); this.addEventListener('message', (e) => ops.push(JSON.parse(e.data))); } };
  remote = BC.Remote.install({ player, queue, settings, views, isYouTube: () => youtube, enterYouTube: () => { modes++; youtube = true; }, startRelay() {},
    deviceName: () => 'Test TV', addToQueue: (t) => { queue.append(t); player._emit('queue'); },
    removeFromQueue: (i) => { queue.remove(i); player._emit('queue'); }, openSheet: (title, sub, actions) => { sheet = { title, sub, actions }; },
    closeSheet: () => { sheet = null; }, sheetIs: (a) => !!sheet && sheet.actions === a, toast() {}, esc: BC.escape, reload() {} });
  await until(() => ops.some((o) => o.op === 'ready'));
  const ready = ops.find((o) => o.op === 'ready');
  check('the TV listens once its page is up', !!ready && ready.port > 0, ops);
  const port = ready.port;

  if (!live) {
    const dig = (name, type) => new Promise((r) => execFile('dig', ['@127.0.0.1', '-p', MDNS, '+time=2', '+tries=1', '+noall', '+comments', '+answer', name, type], (e, out) => r(String(out))));
    const id = settings.get('connectId'), out = await dig('_bitchord._tcp.local', 'PTR');
    const well = !/WARNING(?!: \.local is reserved)|mismatch|malformed|extra bytes/i.test(out);
    check('Bonjour records read by dig: service, port, id, name, address', well && /PTR\s+Test\\?\s/.test(out.replace(/\\032/g, ' ')) &&
      new RegExp('SRV\\s+0 0 ' + port + ' bitchord-' + id.slice(0, 12) + '\\.local').test(out) &&
      out.includes('"id=' + id + '"') && out.includes('"name=Test TV"') && out.includes('"s=0"') && ready.addresses.every((a) => new RegExp('\\sA\\s+' + a).test(out)), out);
    console.log('  SKIP live Bonjour discovery: macOS blocks this terminal from the local network');
  }

  // ---- strangers -----------------------------------------------------------------------
  const raw = (headers, frames = [], where = '/connect', to = port) => new Promise((done) => {
    const s = net.connect(to, '127.0.0.1'); let got = Buffer.alloc(0);
    s.on('data', (d) => { got = Buffer.concat([got, d]); });
    s.on('error', () => {}); s.on('close', () => done(got.toString('latin1')));
    s.write(`GET ${where} HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: AAAAAAAAAAAAAAAAAAAAAA==\r\nSec-WebSocket-Version: 13\r\n${headers}\r\n`);
    frames.forEach((f, i) => setTimeout(() => s.write(f), 50 * (i + 1)));
    setTimeout(() => s.destroy(), 1500);
  });
  const mask = (op, body) => { const b = Buffer.from(body); const head = b.length < 126 ? [128 | op, 128 | b.length] : [128 | op, 254, b.length >> 8, b.length & 255]; return Buffer.concat([Buffer.from(head), Buffer.alloc(4), b]); };
  const hello = (id) => mask(1, JSON.stringify({ t: 'hello', v: 1, id, name: 'Stranger', platform: 'x', form: 'phone', app: 'x', nonce: crypto.randomBytes(16).toString('base64') }));
  check('a web page cannot connect from the network', await raw('Origin: https://evil.example\r\n') === '');
  check('a web page on the TV cannot reach the inner channel', await raw('Origin: https://evil.example\r\n', [], '/remote', relayPort) === '');
  let answer = await raw('', [hello('stranger'), mask(2, crypto.randomBytes(60))]);
  check('an unpaired device is refused', /"known":false/.test(answer) && /"code":"unpaired"/.test(answer), answer);
  answer = await raw('', [hello('stranger'), mask(1, '{"t":"control","action":"play"}')]);
  check('an unencrypted command closes the connection', !/"t":"state"/.test(answer) && player.state === 'idle');
  answer = await raw('', [mask(1, 'x'.repeat(5000))]);
  check('an oversized first message closes the connection', !/hello/.test(answer));

  // ---- the Swift peer --------------------------------------------------------------------
  const peer = spawn(process.argv[2], [String(port), settings.get('connectId'), live ? 'live' : 'blocked'], { stdio: ['pipe', 'pipe', 'inherit'] });
  let buffer = '';
  const commands = {
    // The TV user reads the code on the sheet and answers.
    pair: async (arg) => {
      await until(() => sheet);
      const [code, yes] = arg.split(' ');
      const shown = sheet.title.replace(/\s/g, '') === BC.t('Code {0}', code).replace(/\s/g, '');
      const act = sheet.actions[yes === 'yes' ? 1 : 0]; const first = sheet.actions[0].label; sheet = null; act.run();
      return shown && first === BC.t('No') && first !== 'No';
    },
    hide: () => { remote.tell({ op: 'visible', on: false }); return true; },
    unhide: () => { remote.tell({ op: 'visible', on: true }); return true; },
    forget: () => { const id = Object.keys(settings.get('connectPeers'))[0]; settings.set('connectPeers', {}); remote.tell({ op: 'forget', id }); return true; },
    tvpause: () => { player.pause(); return true; },
    tvplay: () => { player.resume(); return true; },
    // The TV app closed and opened again: only what was saved is left.
    restart: () => { resume.save(); const kept = [...disk]; player.clear(); kept.forEach(([k, v]) => disk.set(k, v)); return resume.restore(); },
    offline: () => { offline = true; return true; },
    online: () => { offline = false; player.retryNow(); return true; },
    sleeptimer: () => { timer.set(15); clock += 15 * 60000; timer._tick(); return timer.left() === 0; },
    endofsong: () => { timer.set('song'); audio.at = audio.duration; audio.from = Date.now(); audio.fire('ended'); return true; },
    // The Home button: the page is frozen right after, so only what has left by now counts.
    background: () => { hidden = true; const before = sent.length; onVisibility.forEach((f) => f());
      const states = sent.slice(before).map((m) => JSON.parse(m).message).filter((m) => m && m.t === 'state');
      return states.length > 0 && states[states.length - 1].playing === false; },
    foreground: () => { hidden = false; onVisibility.forEach((f) => f()); return true; },
    state: () => ({ state: player.state, muted: audio.muted, at: audio.currentTime, title: (player.current() || {}).title, ids: queue.items.map((t) => t.id), index: queue.index,
      volume: tvVolume, repeat: queue.repeat, shuffled: queue.shuffled, modes }),
  };
  peer.stdout.on('data', async (d) => {
    buffer += d;
    let i;
    while ((i = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, i); buffer = buffer.slice(i + 1);
      const m = /^@(\w+) ?(.*)$/.exec(line);
      if (!m) { console.log(line); continue; }
      peer.stdin.write(JSON.stringify(await commands[m[1]](m[2])) + '\n');
    }
  });
  const code = await new Promise((r) => peer.on('close', r));
  check('the Swift peer passed', code === 0, code);

  // ---- after ---------------------------------------------------------------------------------
  const everything = sent.join('\n');
  check('only song titles and state left the page, never the sign-in or stream links',
    sent.length > 10 && !everything.includes('do-not-leak') && !everything.includes('googlevideo'));
  const page = await views.settings();
  const swedish = Object.keys(BC.SV).filter((k) => BC.SV[k] !== k && BC.SV[k].length > 4).map((k) => BC.SV[k].split('{')[0]).filter((v) => v.length > 4);
  check('no translated text went over Connect', swedish.length > 100 && !swedish.some((v) => everything.includes(v)), swedish.filter((v) => everything.includes(v)));
  check('Settings shows the address', page.html.includes(':' + port), page.html);
  service.stop();
  await sleep(300);
  const closed = await new Promise((r) => { const s = net.connect(port, '127.0.0.1'); s.on('connect', () => { s.destroy(); r(false); }); s.on('error', () => r(true)); });
  check('nothing listens on the network once the page is gone', closed);
  console.log(failures ? `\n${failures} failed` : '\nall passed');
  process.exit(failures ? 1 : 0);
});
