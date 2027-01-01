#!/usr/bin/env python3
"""Remote-only walkthrough of the TV app: arrows, OK and Back. Offscreen and muted.

As a library: s = Session("computer"|"youtube"|"setup"); s.key("down"); s.audit("home").
Screenshots and reports go to build/remote-walk/.
"""
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
OUT = os.path.join(ROOT, "build", "remote-walk")
os.makedirs(OUT, exist_ok=True)
sys.path.insert(0, os.path.dirname(HERE))
sys.dont_write_bytecode = True

CODES = {"left": 37, "up": 38, "right": 39, "down": 40, "ok": 13, "back": 10009}
TIZEN_UA = ("Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/537.36 (KHTML, like Gecko) "
            "76.0.3809.146/6.0 TV Safari/537.36")


def build_driver():
    src = os.path.join(HERE, "driver.swift")
    exe = os.path.join(OUT, "driver")
    if not os.path.exists(exe) or os.path.getmtime(exe) < os.path.getmtime(src):
        subprocess.run(["swiftc", "-O", src, "-o", exe], check=True)
    return exe


def start_companion():
    import fixtures_audio as fx
    spec = importlib.util.spec_from_file_location("srv", os.path.join(ROOT, "companion", "bitchord_tv_server.py"))
    srv = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(srv)
    tmp = tempfile.mkdtemp()
    music = os.path.join(tmp, "music")
    cover = open(os.path.join(ROOT, "app", "icon.png"), "rb").read()
    names = []
    # 14 artists / albums: enough to scroll shelves and grids. First album: 14 songs.
    for a in range(14):
        artist = "Northern Static" if a == 0 else "Artist %02d with a rather long stage name" % a
        title = "Signal Fires" if a == 0 else "Album %02d: A Very Long Title That Should Truncate Nicely" % a
        album = os.path.join(music, artist, title)
        os.makedirs(album)
        for i in range(1, 15 if a == 0 else int(os.environ.get("BIG", "3"))):
            name = "%02d Song number %d%s.wav" % (i, i, " with an extremely long title that keeps going and going" if i == 3 else "")
            fx.write_wav(os.path.join(album, name), seconds=40 if a == 0 else 8, rate=8000)
            if a == 0:
                names.append("%s/%s/%s" % (artist, title, name))
                with open(os.path.join(album, name[:-4] + ".lrc"), "w") as f:
                    f.write("".join("[00:%02d.00]Lyric line number %d\n" % (n * 2, n + 1) for n in range(20)))
        with open(os.path.join(album, "cover.png"), "wb") as f:
            f.write(cover)
    for p in range(3):
        with open(os.path.join(music, "Road Trip %d.m3u" % p), "w") as f:
            f.write("".join(n + "\n" for n in names))
    auth = srv.Auth(os.path.join(tmp, "state"), announce=lambda *_: None)
    lib = srv.Library([music])
    lib.scan()
    server = srv.Server(("127.0.0.1", 0), lib, auth)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    token, _ = auth.pair(auth.new_pin(), "walk")
    return "http://127.0.0.1:%d" % server.server_address[1], token, auth


class Session:
    def __init__(self, mode):
        self.mode = mode
        settings = None
        if mode == "computer":
            self.base, token, self.auth = start_companion()
            settings = {"host": self.base, "token": token}
        elif mode == "youtube":
            settings = {"mode": "youtube"}
            import relay
            self.relay = relay
            relay.start()
        lib = open(os.path.join(HERE, "lib.js")).read()
        # The app follows the TV's language; the walks read English unless TV_LANG says otherwise.
        seed = "Object.defineProperty(navigator, 'language', {value: %s});\n" % json.dumps(os.environ.get("TV_LANG", "en-US"))
        if settings:
            seed += "localStorage.setItem('bitchord.tv.settings.v1', %s);\n" % json.dumps(json.dumps(settings))
        fd, path = tempfile.mkstemp(suffix=".js")
        os.write(fd, (seed + lib).encode())
        os.close(fd)
        self.p = subprocess.Popen([build_driver(), os.path.join(ROOT, "app", "index.html"), path, TIZEN_UA],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.log = []
        for _ in range(60):
            time.sleep(0.5)
            try:
                if self.js("return !!(window.__w && document.querySelector('.focused'))"):
                    break
            except RuntimeError:
                pass
        time.sleep(1 if mode != "youtube" else 5)

    def js(self, code, wait=0.0, shot=None):
        cmd = {"js": "JSON.stringify((function(){%s})())" % code, "wait": wait}
        if shot:
            cmd["shot"] = os.path.join(OUT, shot + ".png")
        self.p.stdin.write(json.dumps(cmd) + "\n")
        self.p.stdin.flush()
        line = self.p.stdout.readline()
        if not line:
            raise RuntimeError("driver died")
        r = json.loads(line)
        if "error" in r:
            raise RuntimeError(r["error"])
        return json.loads(r["value"]) if isinstance(r["value"], str) else r["value"]

    def key(self, name, wait=0.12):
        for n in name.split():
            self.js("__w.key(%d)" % CODES[n], wait)
        return self.state()

    def state(self):
        return self.js("return __w.state()")

    def shot(self, name):
        for attempt in range(4):
            try:
                return self.js("return 1", 0.5, shot=name)
            except RuntimeError as e:
                err = e
        print("SHOT FAILED", name, err)

    def focus(self, wid):
        self.js("__w.focus(%s)" % json.dumps(wid), 0.02)

    def goto(self, key):
        """Reach the element with data-key `key` by arrows only (BFS plan from the graph)."""
        graph = self.graph()
        start = graph["start"]
        target = next((i for i, n in graph["nodes"].items() if n["key"] == key), None)
        if target is None:
            return None
        paths = {start: []}
        todo = [start]
        while todo:
            n = todo.pop(0)
            for d, m in graph["edges"].get(n, {}).items():
                if m not in paths:
                    paths[m] = paths[n] + [d]
                    todo.append(m)
        if target not in paths:
            return None
        self.focus(start)
        for d in paths[target]:
            self.key(d, 0.05)
        return paths[target]

    def graph(self):
        """Press every arrow on every element reachable from the current focus."""
        start = self.js("return __w.wid(__w.cur())")
        nodes, edges, bad, todo, seen = {}, {}, [], [start] if start else [], set()
        while todo and len(seen) < 160:
            n = todo.pop(0)
            if n in seen:
                continue
            seen.add(n)
            edges[n] = {}
            for d in ("up", "down", "left", "right"):
                self.focus(n)
                st = self.js("__w.key(%d); return __w.state()" % CODES[d], 0.02)
                nodes.setdefault(n, {"key": n})
                m = st["wid"]
                if st["focusCount"] != 1:
                    bad.append("%s %s: %d focused elements" % (n, d, st["focusCount"]))
                if m is None:
                    bad.append("%s %s: focus lost" % (n, d))
                    continue
                if m != n:
                    edges[n][d] = m
                    nodes[m] = {"key": st["key"], "text": st["text"]}
                    if st["offscreen"] or st["covered"]:
                        bad.append("%s %s -> %s: focused element %s %s" % (n, d, m, "off screen" if st["offscreen"] else "covered by " + str(st["covered"]), st["rect"]))
                    if m not in seen:
                        todo.append(m)
        for i in nodes:
            nodes[i]["key"] = self.js("var e=__w.byId(%s); return e&&e.getAttribute('data-key')" % json.dumps(i)) or i
        if start:
            self.focus(start)
        return {"start": start, "nodes": nodes, "edges": edges, "bad": sorted(set(bad))}

    def audit(self, name, graph=True):
        self.shot(name)
        r = {"screen": name, "state": self.state(), "text": self.js("return __w.text()"),
             "errors": self.js("return window.__errors")}
        if graph:
            g = self.graph()
            every = self.js("return __w.all()")
            r["unreachable"] = [e for e in every if e["wid"] not in g["nodes"]]
            r["bad"] = g["bad"]
            # One-way places: reachable, but the start cannot be reached again.
            back = {g["start"]}
            changed = True
            while changed:
                changed = False
                for n, es in g["edges"].items():
                    if n not in back and any(m in back for m in es.values()):
                        back.add(n)
                        changed = True
            r["noReturn"] = [n for n in g["edges"] if n not in back]
            r["count"] = [len(g["nodes"]), len(every)]
            r["edges"] = g["edges"]
        with open(os.path.join(OUT, name + ".json"), "w") as f:
            json.dump(r, f, indent=1)
        brief = {k: r[k] for k in ("screen", "count", "unreachable", "bad", "noReturn", "errors", "text") if k in r}
        brief["focus"] = r["state"]["wid"]
        brief["unreachable"] = [u["wid"] for u in brief.get("unreachable", [])][:30]
        brief["bad"] = brief.get("bad", [])[:15]
        brief["noReturn"] = brief.get("noReturn", [])[:10]
        print(json.dumps(brief, ensure_ascii=False))
        return r

    def close(self):
        self.p.kill()
