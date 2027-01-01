// Live playback check in Chromium (the engine family of Tizen TVs), muted and
// offscreen: real YouTube audio through the relay and the segmented player.
// Needs the internet and Electron (the TV installer's copy will do):
//   "$HOME/Library/Application Support/BitChord/tv-installer/"*/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron \
//     SamsungTV/tests/ui/chromium_player.js
const { app, BrowserWindow } = require('electron');
const path = require('path');
const fs = require('fs');

app.commandLine.appendSwitch('mute-audio');
app.commandLine.appendSwitch('use-mock-keychain');
app.setPath('userData', fs.mkdtempSync(path.join(require('os').tmpdir(), 'bitchord-tv-player-')));
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
const ROOT = path.join(__dirname, '..', '..');
const OUT = path.join(ROOT, 'build', 'chromium');
const UA = 'Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/537.36 (KHTML, like Gecko) 76.0.3809.146/6.0 TV Safari/537.36';
const sleep = (s) => new Promise((r) => setTimeout(r, s * 1000));
const CODES = { left: 37, up: 38, right: 39, down: 40, ok: 13, back: 10009 };
let failed = 0;

app.whenReady().then(async () => {
  app.dock && app.dock.hide();
  fs.mkdirSync(OUT, { recursive: true });
  require(path.join(ROOT, 'app', 'service', 'service.js')).onStart();
  const win = new BrowserWindow({ width: 1920, height: 1080, useContentSize: true, show: false, webPreferences: { offscreen: true, backgroundThrottling: false } });
  win.webContents.setAudioMuted(true);
  win.webContents.setUserAgent(UA);
  const errors = [];
  win.webContents.on('console-message', (e, level, message) => { if (level >= 3) errors.push(message); });
  const js = (code) => win.webContents.executeJavaScript(`(function(){${code}})()`);
  const key = async (name) => { await js(`var e = new KeyboardEvent('keydown', {bubbles:true}); Object.defineProperty(e,'keyCode',{get:function(){return ${CODES[name]}}}); document.dispatchEvent(e);`); await sleep(0.25); };
  const shot = async (name) => { await sleep(0.6); fs.writeFileSync(path.join(OUT, name + '.png'), (await win.webContents.capturePage()).toPNG()); };
  const check = (name, ok, detail) => { console.log((ok ? 'ok   ' : 'FAIL ') + name + (detail === undefined ? '' : ' ' + JSON.stringify(detail))); if (!ok) failed++; };
  const audio = () => js(`var a = document.getElementById('audio'); return { t: a.currentTime, d: a.duration, paused: a.paused, muted: a.muted, src: a.src.slice(0, 5), title: document.getElementById('bar-title').textContent, shown: document.getElementById('bar-dur').textContent, toast: document.getElementById('toast').textContent };`);
  const until = async (test, seconds) => { let v; for (let i = 0; i < seconds * 2; i++) { v = await audio(); if (test(v)) return v; await sleep(0.5); } return v; };

  await win.loadFile(path.join(ROOT, 'app', 'index.html'));
  await js(`localStorage.clear(); localStorage.setItem('bitchord.tv.settings.v1', JSON.stringify({ mode: 'youtube' }));`);
  await win.loadFile(path.join(ROOT, 'app', 'index.html'));
  await sleep(6);
  await shot('home');

  // Silent twice over (engine mute above), and every complaint the app shows is recorded.
  await js(`var a = document.getElementById('audio'); a.muted = true; window.__seen = [];
    a.addEventListener('error', function () { window.__seen.push(['audio error', a.error && a.error.code, a.error && a.error.message, Math.round(a.currentTime), document.getElementById('bar-title').textContent]); });
    new MutationObserver(function () { window.__seen.push(['toast', document.getElementById('toast').textContent, Math.round(a.currentTime)]); }).observe(document.getElementById('toast'), { childList: true });`);
  await js(`document.querySelector('#rail [data-view=search]').click();`);
  await sleep(1);
  await js(`var i = document.getElementById('search-input'); i.value = 'daft punk get lucky'; i.dispatchEvent(new Event('input'));`);
  await sleep(5);
  await js(`document.querySelector('#search-results .row-main').click();`);
  let a = await until((v) => v.t > 2 && !v.paused, 25);
  check('plays real YouTube audio', a.t > 2 && !a.paused, a);
  check('fed through Media Source', a.src === 'blob:', a.src);
  check('reports the whole song, not the first segment', a.d > 100, { duration: a.d, shown: a.shown });
  const title = a.title, length = a.d;

  await sleep(14);
  a = await audio();
  check('keeps playing past the first 10 s segment', a.t > 14 && a.title === title && !a.paused, a.t);

  await js(`document.getElementById('audio').currentTime = ${Math.floor(length / 2)};`);
  a = await until((v) => v.t > length / 2 + 2, 20);
  check('seeks forward into unbuffered audio and plays on', a.t > length / 2 + 2 && !a.paused, a.t);
  await js(`document.getElementById('audio').currentTime = 3;`);
  a = await until((v) => v.t > 5 && v.t < 20, 20);
  check('seeks back to the start', a.t > 5 && a.t < 20, a.t);

  await js(`document.querySelector('[data-key=bar-track]').click();`);
  await sleep(2);
  await shot('player-queue');
  await js(`document.querySelector('[data-key=np-lyrics-btn]').click();`);
  await sleep(6);
  await shot('player-lyrics');
  check('now playing shows lyrics lines', (await js(`return document.querySelectorAll('#np-lyrics .lyric').length;`)) > 5);

  await js(`document.getElementById('audio').currentTime = ${length} - 5;`);
  a = await until((v) => v.title !== title && v.t > 1 && v.t < 30, 35);
  check('advances at the true end and the next song plays', a.title !== title && a.t > 1 && !a.paused, a);
  // YouTube refusing an address part way: a new one is fetched and the song goes on.
  await js(`var open = XMLHttpRequest.prototype.open, once = true; XMLHttpRequest.prototype.open = function (m, u) {
    if (once && u.indexOf('/media?') > 0) { once = false; u = u.replace(/url=.*/, 'url=https%3A%2F%2Fx.googlevideo.com%2Fnot-allowed'); window.__refused = true;
      var x = this; Object.defineProperty(x, 'status', { get: function () { return 403; } }); }
    return open.call(this, m, u, true); };
    var a = document.getElementById('audio'); a.currentTime = Math.floor(a.duration * 0.6);`);
  const before = await audio();
  a = await until((v) => v.t > before.d * 0.6 + 2 && !v.paused, 25);
  check('a refused address is replaced and the song carries on', (await js(`return window.__refused === true;`)) && a.title === before.title && a.t > before.d * 0.6 + 2 && !a.paused, a);
  const seen = await js(`return window.__seen;`);

  // The network goes away in the middle of a song, longer than the buffer lasts.
  await js(`window.__down = true; var open = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (m, u) { return open.call(this, m, window.__down ? 'http://127.0.0.1:1/' : u, true); };
    var a = document.getElementById('audio'); a.currentTime = Math.floor(a.duration * 0.25);`);
  const here = (await audio()).t;
  await sleep(7);
  const away = await js(`return { title: document.getElementById('bar-title').textContent, kicker: document.getElementById('np-kicker').textContent, pos: document.getElementById('np-pos').textContent };`);
  await shot('no-connection');
  check('offline: stays on the song and says so', away.title === a.title && /No connection|Ingen anslutning/.test(away.kicker), away);
  await js(`window.__down = false; window.dispatchEvent(new Event('online'));`);
  a = await until((v) => v.t > here + 2 && !v.paused, 30);
  check('online again: carries on from the same second', a.title === away.title && a.t > here + 2 && a.t < here + 40 && !a.paused, { from: here, t: a.t });

  // Started again: the same song, paused at the same place.
  await js(`document.querySelector('[data-key=np-toggle]').click();`);
  const left = await audio();
  await sleep(3);
  const kept = await js(`return JSON.stringify(localStorage);`);
  check('no audio address in storage', !/googlevideo|videoplayback/.test(kept));
  await win.loadFile(path.join(ROOT, 'app', 'index.html'));
  await sleep(4);
  await js(`document.getElementById('audio').muted = true;`);
  a = await audio();
  const pos = await js(`return document.getElementById('bar-pos').textContent;`);
  check('restart: same song, paused, nothing loaded', a.title === left.title && a.paused && !a.src, { title: a.title, pos, left: left.t });
  await shot('restarted');
  await js(`document.querySelector('[data-key=bar-toggle]').click();`);
  a = await until((v) => v.t > left.t + 2 && !v.paused, 30);
  check('restart: Play goes on from there', a.title === left.title && a.t > left.t + 1 && a.t < left.t + 40, a.t);
  check('no playback errors on the way', !seen.some((x) => /error|failed|could not/i.test(x[0] + ' ' + x[1])), seen);
  check('no script errors', errors.length === 0, errors.slice(0, 5));
  app.exit(failed ? 1 : 0);
}).catch((e) => { console.log('FAIL', e.stack); app.exit(1); });
