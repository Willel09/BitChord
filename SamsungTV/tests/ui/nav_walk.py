#!/usr/bin/env python3
"""Every screen with only the four arrows, OK and Back; fails on anything a remote cannot do.

Fails when a control cannot be reached, a move lands off screen or under something,
focus is lost or doubled, there is no way back, the menu cannot be reached with Left,
or Back leaves the app without asking. Offscreen and muted; YouTube Music is faked.
"""
import json
import os
import re
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tests", "remote-walk"))
import walk  # noqa: E402

walk.OUT = os.path.join(ROOT, "build", "nav-walk" + ("-" + os.environ["TV_LANG"] if "TV_LANG" in os.environ else ""))
os.makedirs(walk.OUT, exist_ok=True)

# The same fake YouTube Music as the library walk, with lists short enough to walk in full.
source = open(os.path.join(HERE, "library_walk.py")).read()
FAKE = re.search(r'FAKE = r"""(.*?)"""', source, re.S).group(1).replace("songs(100)", "songs(20)").replace("continuation:'100'", "continuation:null")
FAKE = FAKE.replace("P.lyrics = function () { return ok({synced:false, lines:[]}); };",
                    "P.lyrics = function () { var l=[]; for (var i=0;i<30;i++) l.push({t:i*4,text:'Lyric line '+i}); return ok({synced:true, lines:l}); };")

# Now Playing asks lyrics.js, not the YouTube client.
FAKE = FAKE.replace("return 1;", "BC.Lyrics.prototype.get = BC.YouTube.prototype.lyrics; return 1;")

failures = []


def check(cond, what):
    print(("  ok   " if cond else "  FAIL ") + what)
    if not cond:
        failures.append(what)


s = walk.Session("youtube")
try:
    s.js(FAKE)

    def audit(name):
        print("== " + name)
        s.shot(name)
        g = s.graph()
        every = s.js("return __w.all()")
        missing = [e["wid"] for e in every if e["wid"] not in g["nodes"]]
        # Songs and names may end in an ellipsis; the app's own words may not, in any language (TV_LANG=sv).
        cut = s.js("""return Array.prototype.filter.call(document.querySelectorAll(
          '.btn, .chip, .nav span, .np-tab, .np-kicker, .kicker, .help, .lede, .status, .legend, .search-hint, .sheet-title, .sheet-sub, .sheet-item, .page-head h1, .shelf-head h2, .queue-head, label, #bar-title, #bar-sub'),
          function (e) { var r = e.getBoundingClientRect(); return r.width && (e.scrollWidth > e.clientWidth + 1 && getComputedStyle(e).display !== 'inline' || r.right > innerWidth && !e.closest('.scroll-x')); })
          .map(function (e) { return e.textContent; })""")
        check(not cut, "%s: no text cut off %s" % (name, cut[:5] or ""))
        back = {g["start"]}
        changed = True
        while changed:
            changed = False
            for n, es in g["edges"].items():
                if n not in back and any(m in back for m in es.values()):
                    back.add(n)
                    changed = True
        stuck = [n for n in g["edges"] if n not in back]
        check(g["start"] is not None, name + ": something is focused")
        check(not missing, "%s: all %d controls reachable %s" % (name, len(every), missing[:8] or ""))
        check(not g["bad"], "%s: focus stays visible %s" % (name, g["bad"][:4] or ""))
        check(not stuck, "%s: no one-way places %s" % (name, stuck[:8] or ""))
        errors = s.js("return window.__errors")
        check(not errors, "%s: no script errors %s" % (name, errors[:3] or ""))
        return g

    def left_reaches_menu(name):
        for _ in range(14):
            st = s.key("left", 0.1)
            if str(st["wid"]).startswith("nav-"):
                break
        check(str(st["wid"]).startswith("nav-"), "%s: Left reaches the menu (%s)" % (name, st["wid"]))

    def open_view(view):
        for _ in range(4):
            if s.state()["layer"] == "shell":
                break
            s.key("back", 0.5)
        s.focus("nav-" + view)
        s.key("ok", 1.2)

    def open_first(selector, wait=1.2):
        wid = s.js("var e=document.querySelector(%s); return e && __w.wid(e)" % json.dumps(selector))
        check(wid is not None, "there is " + selector)
        if wid:
            s.focus(wid)
            s.key("ok", wait)
        return wid

    audit("start")

    for view in ("home", "search", "playlists", "queue", "settings"):
        open_view(view)
        audit(view)
        left_reaches_menu(view)

    # The setup screen, reached the way a person would: Settings, "Play from a computer".
    open_view("settings")
    if open_first('#main [data-action="change-server"]', 0.8):
        check(s.state()["layer"] == "setup", "settings: the other-computer button opens setup")
        audit("setup")
        s.key("back", 1.0)
        check(s.state()["layer"] == "shell", "setup: Back returns to the app")

    # A search, typed as the TV keyboard would deliver it.
    open_view("search")
    s.focus("search-input")
    s.key("ok", 0.3)
    s.js("var i=document.getElementById('search-input'); i.value='song'; i.dispatchEvent(new Event('input')); return 1", 1.5)
    s.key("ok", 0.5)
    check(not s.state()["input"], "search: OK closes the keyboard")
    audit("search-results")

    for kind in ("playlist", "album", "artist"):
        open_view("home" if kind == "album" else "playlists")
        if kind == "artist":
            open_view("search")
            s.js("var i=document.getElementById('search-input'); i.value='song'; i.dispatchEvent(new Event('input')); return 1", 1.5)
        before = s.state()["wid"]
        opened = open_first('#main [data-action="lib-open"][data-kind="%s"]' % kind)
        if opened:
            audit(kind + "-page")
            left_reaches_menu(kind + "-page")
            s.key("back", 1.2)
            st = s.state()
            check(st["layer"] == "shell" and st["wid"] is not None, "%s: Back goes up one level (%s)" % (kind, st["wid"]))
            if not str(st["wid"]).startswith("nav-"):
                check(st["wid"] == opened, "%s: focus returns to what was opened (%s, was %s)" % (kind, st["wid"], opened))

    # Rows remember their place: down a shelf and back up lands on the same card.
    open_view("home")
    s.key("right", 0.3)
    s.key("down down", 0.3)
    s.key("right right", 0.3)
    was = s.state()["wid"]
    s.key("down", 0.3)
    s.key("up", 0.3)
    check(s.state()["wid"] == was, "home: Up returns to the card left behind (%s, was %s)" % (s.state()["wid"], was))

    # Play something, open the track menu, then Now Playing with queue and lyrics.
    open_view("playlists")
    open_first('#main [data-action="lib-open"][data-kind="playlist"]')
    s.js("BC.YouTube.prototype.source = function () { return Promise.resolve({url:'data:audio/mpeg;base64,', mime:'audio/mpeg'}); }; return 1")
    open_first('#main .row-main', 1.0)
    more = s.js("var e=document.querySelector('#main .row-more, #main [data-action=\"more\"]'); return e && __w.wid(e)")
    if more:
        s.focus(more)
        s.key("ok", 0.8)
        audit("track-menu")
        s.key("back", 0.6)
        check(s.state()["layer"] == "shell", "track menu: Back closes it")
    s.focus("bar-track")
    s.key("ok", 1.2)
    check(s.state()["layer"] == "player", "bar: OK opens Now Playing")
    audit("player-queue")
    s.focus("np-lyrics-btn")
    s.key("ok", 1.2)
    audit("player-lyrics")
    s.focus("np-lyrics")
    top = s.js("return document.getElementById('np-lyrics').scrollTop")
    s.key("down down", 0.3)
    check(s.js("return document.getElementById('np-lyrics').scrollTop") > top, "lyrics: Down scrolls them")
    s.key("back", 0.8)
    check(s.state()["layer"] == "shell", "player: Back returns to the page")

    # Back, pressed over and over, ends in a question and never in an exit.
    for _ in range(12):
        s.key("back", 0.5)
        if s.state()["layer"] == "sheet":
            break
    check(s.state()["layer"] == "sheet", "Back at the top asks before leaving")
    audit("leave-question")
    s.key("back", 0.5)
    check(s.state()["layer"] == "shell", "Back answers the question with Stay")
finally:
    s.close()

print("%d failed" % len(failures))
sys.exit(1 if failures else 0)
