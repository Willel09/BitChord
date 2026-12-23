/* Minimal test harness for JavaScriptCore's `jsc` shell (load, print, drainMicrotasks). */
var T = { passed: 0, failed: 0, queue: [], failures: [] };

function test(name, fn) { T.queue.push({ name: name, fn: fn }); }

function fail(msg) { throw new Error(msg); }
function eq(actual, expected, msg) {
  var a = JSON.stringify(actual), e = JSON.stringify(expected);
  if (a !== e) { fail((msg || 'not equal') + '\n      expected ' + e + '\n      actual   ' + a); }
}
function ok(value, msg) { if (!value) { fail(msg || 'expected truthy'); } }

function runAll() {
  var chain = Promise.resolve();
  T.queue.forEach(function (t) {
    chain = chain.then(function () {
      return Promise.resolve().then(t.fn).then(function () {
        T.passed++; print('  ok   ' + t.name);
      }, function (err) {
        T.failed++; T.failures.push(t.name);
        print('  FAIL ' + t.name + '\n      ' + (err && err.message ? err.message : err));
      });
    });
  });
  chain.then(function () { T.done = true; });
  for (var i = 0; i < 1000 && !T.done; i++) { drainMicrotasks(); }
  print('\n' + T.passed + ' passed, ' + T.failed + ' failed');
  if (!T.done) { throw new Error('tests did not finish'); }
  if (T.failed) { throw new Error('failed: ' + T.failures.join(', ')); }
}

/* Test double for HTMLAudioElement. */
function FakeAudio(supported) {
  this.handlers = {};
  this.src = '';
  this.currentTime = 0;
  this.duration = NaN;
  this.volume = 1;
  this.paused = true;
  this.loads = 0;
  this.supported = supported || ['audio/mpeg', 'audio/mp4', 'audio/flac', 'audio/wav', 'audio/aac'];
  this.playResult = null; // set to a rejected promise to simulate a failure
}
FakeAudio.prototype.addEventListener = function (n, f) { (this.handlers[n] = this.handlers[n] || []).push(f); };
FakeAudio.prototype.fire = function (n) { (this.handlers[n] || []).forEach(function (f) { f({ type: n }); }); };
FakeAudio.prototype.load = function () { this.loads++; this.currentTime = 0; };
FakeAudio.prototype.play = function () {
  var self = this;
  if (this.playResult) { return this.playResult; }
  this.paused = false;
  return Promise.resolve().then(function () { self.fire('playing'); });
};
FakeAudio.prototype.pause = function () { if (!this.paused) { this.paused = true; this.fire('pause'); } };
FakeAudio.prototype.canPlayType = function (m) { return this.supported.indexOf(m.split(';')[0]) >= 0 ? 'maybe' : ''; };
FakeAudio.prototype.removeAttribute = function (n) { if (n === 'src') { this.src = ''; } };

/* Fake transport that answers like the companion (contract fixture). */
function FakeServer(routes) {
  this.routes = routes;
  this.log = [];
}
FakeServer.prototype.transport = function () {
  var self = this;
  return function (method, url, headers, body) {
    self.log.push({ method: method, url: url, headers: headers, body: body });
    var path = url.replace(/^http:\/\/[^/]+/, '');
    var handler = self.routes[method + ' ' + path.split('?')[0]];
    if (!handler) { return Promise.resolve({ status: 404, body: JSON.stringify({ error: 'not_found', message: 'nope' }) }); }
    var res = typeof handler === 'function' ? handler(path, headers, body ? JSON.parse(body) : null) : handler;
    if (res && res.then) { return res; }
    return Promise.resolve({ status: res.status || 200, body: JSON.stringify(res.json) });
  };
};
