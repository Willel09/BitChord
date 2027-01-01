#!/usr/bin/env python3
"""Speed of the TV app in headless Chromium with a slowed-down CPU. Stdlib only.

    CHROME=/path/to/chrome-headless-shell python3 tests/perf/bench.py [--app DIR] [--rate 6] [--mode youtube|computer] [--shots DIR]

Headless and muted; talks to Chromium over a pipe and to fake servers on 127.0.0.1.
A throttled Mac is not a TV: use the numbers to compare two versions of the app
(--app points at another copy of app/), not as what a TV will do. Throttling slows
the main thread only, so GPU cost (blur, big shadows) hardly shows here.
"""
import argparse
import base64
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fixtures  # noqa: E402

KEYS = {"left": 37, "up": 38, "right": 39, "down": 40, "ok": 13, "back": 27}

# Runs before the app: silence, request redirection to the fake servers, timing.
PROBE = r"""
(function () {
  if (location.protocol !== 'file:') { return; }
  var BASE = '%(base)s';
  Object.defineProperty(navigator, 'language', { value: '%(lang)s' });
  // No media is ever loaded: play() only reports that it started.
  Object.defineProperty(HTMLMediaElement.prototype, 'src', { get: function () { return this.__src || ''; }, set: function (v) { this.__src = v; } });
  HTMLMediaElement.prototype.load = function () {};
  HTMLMediaElement.prototype.play = function () {
    var el = this; el.muted = true; window.__plays = (window.__plays || 0) + 1; window.__playAt = performance.now();
    return Promise.resolve().then(function () { el.dispatchEvent(new Event('playing')); });
  };
  var open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (m, url) {
    url = String(url).replace('http://127.0.0.1:8769', BASE + '/relay');
    window.__reqs = (window.__reqs || 0) + 1;
    return open.call(this, m, url, true);
  };
  window.__keys = []; window.__long = [];
  try { new PerformanceObserver(function (l) { l.getEntries().forEach(function (e) { window.__long.push(Math.round(e.duration)); }); }).observe({ entryTypes: ['longtask'] }); } catch (e) {}
  // Registered before the app's own capture listener, so t0 is the key's arrival.
  window.addEventListener('keydown', function (e) {
    var t0 = performance.now(), rec = { code: e.keyCode, t0: t0 };
    window.__keys.push(rec);
    var ch = new MessageChannel();
    ch.port1.onmessage = function () { rec.painted = performance.now() - t0; };
    requestAnimationFrame(function () { ch.port2.postMessage(0); });
  }, true);
  // Bubble phase on window: after the app's own listener on document.
  window.addEventListener('keydown', function () { var r = window.__keys[window.__keys.length - 1]; if (r) { r.script = performance.now() - r.t0; } });
  document.addEventListener('DOMContentLoaded', function () {
    var main = document.getElementById('main');
    new MutationObserver(function () {
      if (!window.__first && main.querySelector('.card,.quick')) {
        requestAnimationFrame(function () { var c = new MessageChannel(); c.port1.onmessage = function () { window.__first = window.__first || performance.now(); }; c.port2.postMessage(0); });
      }
      if (main.querySelector('.row')) { window.__row = window.__row || performance.now(); }
    }).observe(main, { childList: true, subtree: true });
  });
})();
"""


class Chrome:
    """DevTools protocol over --remote-debugging-pipe (fds 3 and 4)."""

    def __init__(self, exe):
        r_in, self.w = os.pipe()
        self.r, w_out = os.pipe()
        self.profile = tempfile.mkdtemp(prefix="bitchord-tv-perf-")

        def fds():
            a, b = os.dup(r_in), os.dup(w_out)
            os.dup2(a, 3)
            os.dup2(b, 4)
        self.p = subprocess.Popen(
            [exe, "--headless", "--remote-debugging-pipe", "--mute-audio", "--no-first-run", "--disable-extensions", "--hide-scrollbars",
             "--user-data-dir=" + self.profile, "--window-size=1920,1080", "--allow-file-access-from-files", "--disable-background-networking",
             "--host-resolver-rules=MAP * ~NOTFOUND , EXCLUDE 127.0.0.1", "about:blank"],
            preexec_fn=fds, close_fds=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        os.close(r_in)
        os.close(w_out)
        self.n, self.buf, self.session, self.on = 0, b"", None, {}
        target = self.call("Target.createTarget", url="about:blank")["targetId"]
        self.session = self.call("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]

    def _read(self):
        while b"\0" not in self.buf:
            data = os.read(self.r, 1 << 20)
            if not data:
                raise RuntimeError("Chromium quit")
            self.buf += data
        raw, self.buf = self.buf.split(b"\0", 1)
        msg = json.loads(raw)
        if msg.get("method") in self.on:
            self.on[msg["method"]](msg["params"])
        return msg

    def send(self, method, **params):
        self.n += 1
        msg = {"id": self.n, "method": method, "params": params}
        if self.session:
            msg["sessionId"] = self.session
        os.write(self.w, json.dumps(msg).encode() + b"\0")
        return self.n

    def call(self, method, **params):
        want = self.send(method, **params)
        while True:
            msg = self._read()
            if msg.get("id") == want:
                if "error" in msg:
                    raise RuntimeError("%s: %s" % (method, msg["error"]))
                return msg["result"]

    def js(self, code):
        r = self.call("Runtime.evaluate", expression="(function(){%s})()" % code, returnByValue=True)
        if "exceptionDetails" in r:
            raise RuntimeError(r["exceptionDetails"].get("exception", {}).get("description") or r["exceptionDetails"]["text"])
        return r["result"].get("value")

    def until(self, code, limit=20):
        end = time.time() + limit
        while time.time() < end:
            v = self.js("return " + code)
            if v:
                return v
            time.sleep(0.03)
        raise RuntimeError("timed out: " + code)

    def close(self):
        self.p.kill()
        self.p.wait()
        subprocess.run(["rm", "-rf", self.profile])


class App:
    def __init__(self, chrome, folder, base, rate, mode, shots):
        self.c, self.shots = chrome, shots
        c = chrome
        self.errors = []
        c.on["Runtime.exceptionThrown"] = lambda p: self.errors.append(p["exceptionDetails"].get("exception", {}).get("description", "?")[:300])
        # Covers from Google's hosts come from the fake server instead.
        c.on["Fetch.requestPaused"] = lambda p: c.send(
            "Fetch.fulfillRequest", requestId=p["requestId"], responseCode=302,
            responseHeaders=[{"name": "Location", "value": base + "/yt/" + p["request"]["url"].rsplit("/", 1)[1]}])
        for m in ("Page.enable", "Runtime.enable"):
            c.call(m)
        c.call("Fetch.enable", patterns=[{"urlPattern": "https://lh3.googleusercontent.com/*"}])
        c.call("Emulation.setDeviceMetricsOverride", width=1920, height=1080, deviceScaleFactor=1, mobile=False)
        c.call("Emulation.setCPUThrottlingRate", rate=rate)
        seed = {"mode": "youtube", "session": {"cookie": "SAPISID=perf", "authUser": "0"}} if mode == "youtube" else {"host": base, "token": "perf"}
        boot = PROBE % {"base": base, "lang": os.environ.get("TV_LANG", "en-US")} + "if(location.protocol==='file:'&&!localStorage.getItem('bitchord.tv.settings.v1')){localStorage.setItem('bitchord.tv.settings.v1',%s)}" % json.dumps(json.dumps(seed))
        c.call("Page.addScriptToEvaluateOnNewDocument", source=boot)
        self.rate = rate
        self.url = "file://" + os.path.join(os.path.abspath(folder), "index.html")

    def load(self):
        self.c.call("Page.navigate", url="about:blank")
        time.sleep(0.3)
        self.c.call("Page.navigate", url=self.url)
        # A new page can mean a new process, which starts unthrottled.
        self.c.call("Emulation.setCPUThrottlingRate", rate=1)
        self.c.call("Emulation.setCPUThrottlingRate", rate=self.rate)
        first = self.c.until("window.__first")
        self.idle()
        self.spin = self.c.js("var t=performance.now(),x=0;for(var i=0;i<2e7;i++){x+=i%7}return performance.now()-t")
        return first

    def idle(self, still=0.6):
        """Until the page has not changed for `still` seconds."""
        probe = "document.getElementsByTagName('*').length+'/'+(window.__reqs||0)+'/'+[].filter.call(document.images,function(i){return !i.complete&&i.loading!=='lazy'}).length"
        last, since = None, time.time()
        while time.time() - since < still:
            now = self.c.js("return " + probe)
            if now != last:
                last, since = now, time.time()
            time.sleep(0.05)

    def key(self, name, settle=0.0):
        """One press, from arrival to the frame that shows it."""
        before = self.c.js("return window.__keys.length")
        self.c.call("Input.dispatchKeyEvent", type="rawKeyDown", windowsVirtualKeyCode=KEYS[name], nativeVirtualKeyCode=KEYS[name])
        self.c.call("Input.dispatchKeyEvent", type="keyUp", windowsVirtualKeyCode=KEYS[name], nativeVirtualKeyCode=KEYS[name])
        rec = self.c.until("window.__keys.length>%d&&window.__keys[%d].painted!==undefined&&window.__keys[%d]" % (before, before, before))
        time.sleep(settle)
        return rec

    def press(self, *names):
        return [self.key(n) for n in names]

    def shot(self, name):
        if self.shots:
            os.makedirs(self.shots, exist_ok=True)
            time.sleep(0.4)
            data = self.c.call("Page.captureScreenshot", format="png")["data"]
            with open(os.path.join(self.shots, name + ".png"), "wb") as f:
                f.write(base64.b64decode(data))

    def click(self, selector):
        self.c.js("var e=document.querySelector(%s); if(!e){throw new Error('missing '+%s)} e.click()" % (json.dumps(selector), json.dumps(selector)))


def spread(recs):
    s, p = [r["script"] for r in recs], [r["painted"] for r in recs]
    return {"script_median": round(statistics.median(s), 1), "painted_median": round(statistics.median(p), 1),
            "painted_p95": round(sorted(p)[int(len(p) * 0.95) - 1], 1), "painted_max": round(max(p), 1)}


def run(app, mode):
    c, out = app.c, {}
    nodes = "return document.getElementsByTagName('*').length"
    out["start_cold_ms"] = round(app.load())
    out["cpu_loop_ms"] = round(app.spin)
    app.shot(mode + "-home")
    out["start_warm_ms"] = round(statistics.median(app.load() for _ in range(3)))
    out["home_nodes"] = c.js(nodes)
    out["home_focus"] = spread(app.press(*(["right"] * 8 + ["down", "right", "right", "down", "right", "down", "left", "down", "down", "up", "up"])))
    app.shot(mode + "-home-focus")

    target = '#main .card[data-action="playlist"], #main .card[data-kind="playlist"]'
    app.click('[data-view="playlists"]')
    c.until("!document.querySelector('#main .home')&&!!document.querySelector(%s)" % json.dumps(target))
    app.idle()
    app.shot(mode + "-library")
    c.js("window.__row=0;window.__long=[];window.__t=performance.now()")
    app.click(target)
    out["playlist_first_rows_ms"] = round(c.until("window.__row&&(window.__row-window.__t)"))
    app.idle()
    out["playlist_blocked_ms"] = c.js("return window.__long.reduce(function(a,b){return a+b},0)")
    out["playlist_nodes"] = c.js(nodes)
    app.shot(mode + "-playlist")
    out["playlist_focus"] = spread(app.press(*["down"] * 40))
    at = c.js("return +document.querySelector('.focused').getAttribute('data-index')")
    out["playlist_index_after_40"] = at
    app.shot(mode + "-playlist-scrolled")
    # Holding the key: repeats every 60 ms whether or not the app keeps up.
    before = c.js("return window.__keys.length")
    t = time.time()
    for _ in range(50):
        c.send("Input.dispatchKeyEvent", type="rawKeyDown", windowsVirtualKeyCode=40, nativeVirtualKeyCode=40, autoRepeat=True)
        time.sleep(0.06)
    c.until("window.__keys.length>=%d&&window.__keys[window.__keys.length-1].painted!==undefined" % (before + 50))
    out["hold_50_rows_ms"] = round((time.time() - t) * 1000)
    out["hold_rows_moved"] = c.js("return +document.querySelector('.focused').getAttribute('data-index')") - at

    c.js("window.__plays=0;window.__t=performance.now()")
    r = app.key("ok")
    out["play_key_painted_ms"] = round(r["painted"], 1)
    out["play_started_ms"] = round(c.until("window.__plays&&(window.__playAt-window.__t)"))
    app.idle()
    app.shot(mode + "-playing-row")
    app.click('[data-action="now-playing"]')
    app.idle()
    app.shot(mode + "-player")
    out["player_focus"] = spread(app.press("right", "left", "left", "right", "up", "down"))
    c.js("window.__keys=[]")
    r = app.key("back")
    out["player_close_ms"] = round(r["painted"], 1)
    out["errors"] = app.errors
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", default=os.path.join(os.path.dirname(os.path.dirname(HERE)), "app"))
    ap.add_argument("--rate", type=float, default=6)
    ap.add_argument("--mode", choices=("youtube", "computer"), action="append")
    ap.add_argument("--shots")
    a = ap.parse_args()
    exe = os.environ.get("CHROME")
    if not exe:
        sys.exit("Set CHROME to a chrome-headless-shell or Chromium executable.")
    base = fixtures.serve()
    for mode in a.mode or ("youtube", "computer"):
        chrome = Chrome(exe)
        try:
            print(json.dumps({"mode": mode, "rate": a.rate, **run(App(chrome, a.app, base, a.rate, mode, a.shots), mode)}, indent=1))
        finally:
            chrome.close()


if __name__ == "__main__":
    main()
