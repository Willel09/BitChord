#!/usr/bin/env python3
"""library.js pages in a real engine (offscreen, muted), YouTube Music faked, remote keys only.
Long lists are only walked for the first 160 controls (walk.py's limit)."""
import json
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "remote-walk"))
import walk  # noqa: E402

FAKE = r"""
var P = BC.YouTube.prototype, log = window.__log = [];
function song(i, p) { return {kind:'song', id:(p||'s')+i, title:'Song '+(p||'')+i, artist:'Artist '+(i%7), artistId:'UC'+(i%7), album:'Album', albumId:'MPRE1', artUrl:null, duration:180, setVideoId:'V'+i, like:'INDIFFERENT'}; }
function songs(n, p, from) { var o=[]; for (var i=from||0;i<(from||0)+n;i++) o.push(song(i,p)); return o; }
var al = {kind:'album', id:'MPRE1', title:'Album One', subtitle:'Album', artUrl:null}, ar = {kind:'artist', id:'UC1', title:'Artist One', subtitle:'', artUrl:null}, pl = {kind:'playlist', id:'PL1', title:'Big list', subtitle:'900 songs', artUrl:null};
var ok = function (v) { return Promise.resolve(v); };
P.signedIn = function () { return true; };
P.signedInWith = function () { return 'mac'; };
P.canManage = function () { return true; };
P.createPlaylist = function (t, v) { log.push('create '+t+' '+v); return ok('PLnew'); };
P.renamePlaylist = function (id, t) { log.push('rename '+id+' '+t); return ok(); };
P.deletePlaylist = function (id) { log.push('delete '+id); return ok(); };
P.home = function () { return ok({chips:[{title:'Relax', params:'x'}], shelves:[{title:'Quick picks', items:songs(6,'h'), more:null},{title:'Albums for you', items:[al,al], more:{id:'MPREmore', params:null}}], continuation:null}); };
P.library = function (k) { return ok({items: k==='songs'||k==='history' ? songs(30) : k==='albums' ? [al] : k==='artists'||k==='subscriptions' ? [ar] : [pl], continuation:null}); };
P.page = function (id) {
  var base = {id:id, title:'Big list', subtitle:'900 songs', artUrl:null, shelves:[], continuation:null, playlistId:'PL1', editable:true, saved:null, channelId:null, subscribed:null, artistId:null};
  if (/^MPRE/.test(id)) return ok(Object.assign(base, {title:'Album One', artistId:'UC1', subtitle:'Artist One', tracks:songs(10,'a'), editable:false, saved:false}));
  if (/^UC/.test(id)) return ok(Object.assign(base, {title:'Artist One', tracks:songs(5,'t'), editable:false, channelId:'UC1', subscribed:false, shelves:[{title:'Albums', items:[al], more:null}]}));
  return ok(Object.assign(base, {tracks:songs(100), continuation:'100'}));
};
P.rest = function (token, onPage) { var at = +token; function step() { if (at >= 900) return ok(); var part = songs(100,'s',at); at += 100; return new Promise(function (r) { setTimeout(r, 20); }).then(function () { return onPage(part) === false ? null : step(); }); } return step(); };
P.search = function () { return ok({tracks:songs(12,'q'), videos:songs(3,'v'), albums:[al], artists:[ar], playlists:[pl], continuation:null}); };
P.radio = function (id) { return ok(songs(20, 'r'+id+'-')); };
P.like = function (id, on) { log.push('like '+id+' '+on); return ok(); };
P.addToPlaylist = function (p, v) { log.push('add '+p+' '+v); return ok(); };
P.removeFromPlaylist = function (p, s, v) { log.push('remove '+p+' '+v); return ok(); };
P.source = function () { return new Promise(function () {}); };
P.lyrics = function () { return ok({synced:false, lines:[]}); };
return 1;
"""

failures = []


def check(cond, what):
    print(("  ok   " if cond else "  FAIL ") + what)
    if not cond:
        failures.append(what)


s = walk.Session("youtube")
try:
    s.js(FAKE)

    def nav(key):
        s.focus(key)
        s.key("ok", 0.6)

    def press(key, wait=0.5):
        there = s.js("var e=__w.byId(%s); return !!e && !!e.getClientRects().length" % json.dumps(key))
        check(there, "on screen: " + key)
        if there:
            s.focus(key)
            s.key("ok", wait)

    def audit(name):
        r = s.audit(name)
        check((r["count"][0] >= 160 or not r["unreachable"]) and not r["noReturn"], "%s: every control reachable by arrows (%s, lost %s)" % (name, r["count"], [u["wid"] for u in r["unreachable"]][:6]))

    def text(sel="#main"):
        return s.js("return document.querySelector(%s).innerText" % json.dumps(sel))

    def count(sel):
        return s.js("return document.querySelectorAll(%s).length" % json.dumps(sel))

    nav("nav-playlists")
    check(count('[data-action="lib-tab"]') == 6, "six library tabs")
    s.shot("lib-library")
    audit("lib-library")
    press("tabs-2")
    check(count('[data-kind="album"]') == 1, "albums tab")
    nav("nav-playlists")
    s.focus("tabs-0"); s.key("ok", 0.5)
    press("lib-playlist-PL1", 1.2)
    s.shot("lib-playlist")
    audit("lib-playlist")
    press("list-play", 1.0)
    state = s.js("return document.querySelector('#bar-title').textContent")
    check(state == "Song 0", "playlist plays: " + str(state))
    nav("nav-queue")
    check(text().find("900") >= 0, "queue holds all 900 songs")
    s.shot("lib-queue")
    press("q-shuffle")
    press("q-shuffle")
    check("Smart Shuffle on" in text(), "smart shuffle state shown")
    check("✦" in text(), "suggestions marked")
    s.shot("lib-queue-smart")
    audit("lib-queue-smart")
    press("q-m-1")
    check("Keep in queue" not in text("#sheet-card"), "ordinary row has no keep")
    check("Add to playlist" in text("#sheet-card") and "Like" in text("#sheet-card"), "song actions in queue menu")
    s.shot("lib-sheet")
    audit("lib-sheet")
    s.key("back", 0.4)
    nav("nav-search")
    s.js("var i=document.getElementById('search-input'); i.value='x'; i.dispatchEvent(new Event('input')); return 1", 0.8)
    check(count('[data-action="lib-filter"]') == 6, "six search filters")
    s.shot("lib-search")
    audit("lib-search")
    press("filters-3")
    check("Songs" not in text("#search-results") and "Album One" in text("#search-results"), "albums filter")
    press("s-albums-album-MPRE1", 1.0)
    check("Album One" in text() and "Save to library" in text(), "album page")
    s.shot("lib-album")
    audit("lib-album")
    press("page-artist", 1.0)
    check("Subscribe" in text(), "artist page")
    s.shot("lib-artist")
    audit("lib-artist")
    nav("nav-home")
    check("Quick picks" in text() and "Relax" in text(), "home sections and moods")
    s.shot("lib-home")
    audit("lib-home")
    press("bar-track", 0.8)
    s.shot("lib-player")
    audit("lib-player")
    press("np-like")
    press("np-add")
    check("Big list" in text("#sheet-card") and "New playlist" in text("#sheet-card"), "add-to-playlist picker")
    s.key("down ok", 0.4)
    log = s.js("return window.__log")
    check(any(l.startswith("like ") for l in log) and any(l.startswith("add PL1") for l in log), "like and add sent: %s" % log)

    # Own playlists: made-up answers, real keys.
    def name(text):
        s.key("ok", 0.3)
        s.js("document.getElementById('sheet-input').value=%s; return 1" % json.dumps(text))
        s.key("ok", 0.3)
        check(s.state()["wid"] == "sheet-0", "name typed: focus is on the button (%s)" % s.state()["wid"])
        s.key("ok", 0.8)

    while s.state()["layer"] != "shell":
        s.key("back", 0.5)
    nav("nav-playlists")
    press("tabs-0", 0.6)
    press("lib-create")
    s.shot("lib-create")
    audit("lib-create")
    name("Road trip")
    check("Road trip" in text(), "the new playlist is listed")
    press("lib-playlist-PL1", 1.2)
    press("page-rename")
    name("Bigger list")
    check("Bigger list" in text("#main h1"), "renamed on the page")
    press("page-delete")
    s.shot("lib-delete")
    audit("lib-delete")
    check(s.state()["wid"] == "sheet-0" and "Cancel" in s.state()["text"], "delete asks, Cancel has the focus")
    s.key("down ok", 1.0)
    check("Bigger list" not in text() and s.state()["layer"] == "shell", "deleted and back in the library")
    s.shot("lib-after-delete")
    log = s.js("return window.__log.slice(-3)")
    check(log == ["create Road trip null", "rename PL1 Bigger list", "delete PL1"], "requests: %s" % log)

    # Latest searches.
    nav("nav-search")
    for q in ("å ä ö", "a rather long search for something that will not fit on one single chip", "x"):
        s.focus("search-input")
        s.key("ok", 0.3)
        s.js("document.getElementById('search-input').value=%s; return 1" % json.dumps(q))
        s.key("ok", 0.6)
    nav("nav-search")
    check(count('[data-action="lib-recent"]') == 3, "three latest searches")
    s.shot("lib-recents")
    audit("lib-recents")
    press("recents-2", 1.0)
    check("Song q0" in text("#search-results") and s.state()["wid"] == "results-t-0", "a latest search runs again, focus on its first hit (%s)" % s.state()["wid"])
    nav("nav-search")
    press("recents-clear")
    check(count('[data-action="lib-recent"]') == 0 and s.state()["wid"] == "search-input", "cleared")

    # Sleep timer.
    press("bar-track", 0.8)
    press("np-sleep")
    s.shot("lib-sleep")
    audit("lib-sleep")
    s.key("down ok", 0.6)
    check(s.js("return document.getElementById('np-sleep').textContent") == "Sleep in 30 min", "time left is shown")
    s.shot("lib-sleep-on")
    audit("lib-sleep-on")
    press("np-sleep")
    check("Turn off" in text("#sheet-card") and "Sleep in 30 min" in text("#sheet-card"), "can be switched off")
    s.key("ok", 0.5)
    errors = s.js("return window.__errors")
    check(not errors, "no script errors: %s" % errors)
finally:
    s.close()
print("%d failed" % len(failures))
sys.exit(1 if failures else 0)
