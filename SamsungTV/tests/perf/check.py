#!/usr/bin/env python3
"""Arrow-key checks for the speed work: long lists, page tint, cached home.

    CHROME=/path/to/chrome-headless-shell python3 tests/perf/check.py [--shots DIR]
"""
import argparse
import os
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bench  # noqa: E402
import fixtures  # noqa: E402

APP = os.path.join(os.path.dirname(os.path.dirname(bench.HERE)), "app")
FOCUS = """var f=document.querySelectorAll('.focused'),e=f[0],m=document.getElementById('main').getBoundingClientRect();
if(!e){return null} var r=e.getBoundingClientRect();
return {n:f.length,key:e.getAttribute('data-key'),index:+e.getAttribute('data-index'),
 seen:r.height>0&&r.top>=m.top-1&&r.bottom<=m.bottom+1,rows:document.querySelectorAll('#main .row:not(.off)').length,all:document.querySelectorAll('#main .row').length}"""
failed = []


def check(name, good, detail=""):
    print("  %s %s%s" % ("ok  " if good else "FAIL", name, "" if good else "  " + str(detail)))
    if not good:
        failed.append(name)


def session(base, mode, shots):
    c = bench.Chrome(os.environ["CHROME"])
    return c, bench.App(c, APP, base, 1, mode, shots)


def open_playlist(c, a):
    card = '#main .card[data-action="playlist"], #main .card[data-kind="playlist"]'
    a.click('[data-view="playlists"]')
    c.until("!document.querySelector('#main .home')&&!!document.querySelector('%s')" % card)
    a.idle()
    c.js("var l=document.querySelectorAll('%s');l[l.length>1?1:0].click()" % card)
    c.until("!!document.querySelector('#main .detail .row')")
    a.idle()


def long_list(base, mode, shots):
    print(mode + ": long list")
    c, a = session(base, mode, shots)
    try:
        a.load()
        open_playlist(c, a)
        a.shot("check-%s-playlist" % mode)
        check("cover tints the header", c.js("return !!document.querySelector('.page-wash.on')"))
        while (c.js(FOCUS)["key"] or "").find("-t-") < 0:
            a.key("down")
        bad = []
        start = c.js(FOCUS)["index"]
        for n in range(1, 131):
            a.key("down")
            f = c.js(FOCUS)
            if f["n"] != 1 or f["index"] != start + n or not f["seen"] or f["rows"] > 60:
                bad.append(f)
        check("130 presses down: one row each, always visible, few rows in layout", not bad, bad[:3])
        for n in range(1, 41):
            a.key("up")
            f = c.js(FOCUS)
            if f["index"] != start + 130 - n or not f["seen"]:
                bad.append(f)
        check("40 presses up", not bad, bad[:3])
        a.key("right")
        a.key("ok")
        where = c.js("return document.querySelector('#main .row-more[data-index=\"%d\"]').getAttribute('data-key')" % (start + 90))
        c.js("var i=[].filter.call(document.querySelectorAll('.sheet-item'),function(e){return /Go to artist/.test(e.textContent)})[0];i.click()")
        time.sleep(0.4)
        a.idle()
        check("left the playlist", not c.js("return !!document.querySelector('[data-key=\"%s\"].focused')" % where))
        a.key("back")
        a.idle()
        f = c.js(FOCUS)
        check("Back returns to the same row, visible", f and f["key"] == where and f["seen"], f)
        # A shelf below the list: up from it enters the list, at the last
        # used row (focus.js remembers it) or at the end; never at a row out of sight.
        c.js("document.querySelector('#main .page').insertAdjacentHTML('beforeend','<div class=\"card focusable\" data-key=\"below\">x</div>')")
        time.sleep(0.1)
        c.js("document.querySelector('[data-key=below]').dispatchEvent(new MouseEvent('mouseover',{bubbles:true}))")
        a.key("up")
        f = c.js(FOCUS)
        check("up from below enters the list at a visible row", "tracks-" in f["key"] and f["index"] >= start + 90 and f["seen"], f)
        a.click('[data-action="play"]')
        time.sleep(0.4)
        a.click('[data-action="now-playing"]')
        a.idle()
        a.shot("check-%s-player" % mode)
        over = c.js("var e=document.elementFromPoint(960,540);return !!e.closest('#player')")
        check("nothing covers Now Playing", over)
        check("no script errors", not a.errors, a.errors)
    finally:
        c.close()


def cached_home(base, mode):
    print(mode + ": cached home")
    c, a = session(base, mode, None)
    delay = fixtures.API_DELAY
    try:
        a.load()
        fixtures.API_DELAY = 1.5
        first = a.load()
        check("home shows before any answer (%d ms)" % first, first < 1000)
        c.call("Page.navigate", url="about:blank")
        time.sleep(0.2)
        c.call("Page.navigate", url=a.url)
        c.until("window.__first")
        a.key("right")
        a.key("down")
        before = c.js(FOCUS)
        time.sleep(3.5)
        after = c.js(FOCUS)
        check("a late answer does not move focus", before["key"] == after["key"] and after["n"] == 1 and after["seen"], [before, after])
        a.click('[data-view="settings"]')
        time.sleep(4)
        a.click('[data-action="change-server"]')
        check("the copy is removed on the setup screen", c.js("return localStorage.getItem('bitchord.tv.home.v1')===null"))
        check("no script errors", not a.errors, a.errors)
    finally:
        fixtures.API_DELAY = delay
        c.close()


def pure():
    print("sizes and windows")
    c, a = session("http://127.0.0.1:1", "computer", None)
    try:
        c.call("Page.navigate", url=a.url)
        time.sleep(1)
        got = c.js("""var u='https://lh3.googleusercontent.com/x=w544-h544-l90-rj',s=BC.Art.sized,w=BC.VList.windowFor;
          return [s(u,'tiny'),s(u,'square large'),s('/media/art/1','tiny'),s(null,'tiny'),w(0,600,null),w(599,600,null),w(100,600,{first:80,last:129}),w(120,600,{first:80,last:129})]""")
        check("covers are asked for at drawn size", got[0].endswith("=w120-h120-l90-rj") and got[1].endswith("=w544-h544-l90-rj") and got[2] == "/media/art/1" and got[3] is None, got[:4])
        check("window starts, ends, stays and moves", got[4:] == [{"first": 0, "last": 25}, {"first": 575, "last": 600}, {"first": 80, "last": 129}, {"first": 96, "last": 145}], got[4:])
    finally:
        c.close()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--shots")
    shots = ap.parse_args().shots
    if not os.environ.get("CHROME"):
        sys.exit("Set CHROME to a chrome-headless-shell or Chromium executable.")
    base = fixtures.serve()
    pure()
    for m in ("youtube", "computer"):
        long_list(base, m, shots)
        cached_home(base, m)
    print("\n%s" % ("failed: " + ", ".join(failed) if failed else "all passed"))
    sys.exit(1 if failed else 0)
