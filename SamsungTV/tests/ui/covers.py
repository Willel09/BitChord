#!/usr/bin/env python3
"""Every cover is a square without bars or stretching, whatever shape YouTube sends.

    CHROME=/path/to/chrome-headless-shell python3 tests/ui/covers.py [--shots DIR]

The fake pictures have a blue square cover (green ring inside), red sides (16:9)
and black bars (4:3). Any red or black inside a cover box is a failure.
"""
import argparse
import base64
import json
import os
import struct
import sys
import time
import zlib

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "perf"))
import bench  # noqa: E402
import fixtures  # noqa: E402

APP = os.path.join(os.path.dirname(os.path.dirname(HERE)), "app")
YT = "https://i.ytimg.com/vi/pic%d/"
FILES = {"mqdefault": (320, 180), "hqdefault": (480, 360), "sddefault": (640, 480), "hq720": (1280, 720)}
failed = []


def picture(w, h):
    """The cover in the middle of a w x h picture, as YouTube makes them."""
    side = h * 3 // 4 if w * 3 == h * 4 else h
    top, left = (h - side) // 2, (w - side) // 2
    rows = bytearray()
    for y in range(h):
        rows.append(0)
        for x in range(w):
            if not top <= y < top + side:
                rows += b"\x00\x00\x00"
            elif not left <= x < left + side:
                rows += b"\xff\x00\x00"
            else:
                d = ((x - w / 2) ** 2 + (y - h / 2) ** 2) ** 0.5 / side
                rows += b"\x00\xff\x00" if 0.25 < d < 0.32 else b"\x20\x40\xff"
    chunk = lambda tag, data: struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(rows))) + chunk(b"IEND", b"")


def thumbs(i):
    """Songs and cards take turns: 4:3 only (two sizes), 16:9, square."""
    one = lambda name: {"url": YT % i + name + ".jpg?sqp=x&rs=y", "width": FILES[name][0], "height": FILES[name][1]}
    lists = ([one("hqdefault")], [one("mqdefault"), one("sddefault")], [one("hqdefault"), one("hq720")],
             [{"url": "https://lh3.googleusercontent.com/p%d=w60-h60-l90-rj" % i, "width": 60, "height": 60}])
    return {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": lists[i % 4]}}}


def check(name, good, detail=""):
    print("  %s %s%s" % ("ok  " if good else "FAIL", name, "" if good else "  " + str(detail)))
    if not good:
        failed.append(name)


# Reads the screenshot inside every visible cover: box shape, colours near its edges, ring as wide as tall.
LOOK = """window.__look=null;var im=new Image();im.onload=function(){
 var c=document.createElement('canvas');c.width=1920;c.height=1080;var g=c.getContext('2d');g.drawImage(im,0,0);
 var out=[];[].forEach.call(document.querySelectorAll(%s),function(e){
  var p=e.querySelector('img'),r=e.getBoundingClientRect();if(!p||!r.width||r.top<0||r.left<0||r.right>1920||r.bottom>1080){return}
  var x=r.left+r.width/2,y=r.top+r.height/2;q=r.width/2-2;
  if([[0,0],[-q,0],[q,0],[0,-q],[0,q]].some(function(o){return !e.contains(document.elementFromPoint(x+o[0],y+o[1]))})){return} // partly scrolled away
 
  var px=function(a,b){var d=g.getImageData(Math.floor(a),Math.floor(b),1,1).data;return d[0]>70?'red':d[1]>110&&d[2]<110?'ring':d[2]>120?'blue':'dark'};
  var edge=[px(x-q,y),px(x+q,y),px(x,y-q),px(x,y+q)].join();
  var run=function(dx,dy){var n=0;for(var i=0;i<r.width/2;i++){if(px(x+dx*i,y+dy*i)!=='ring'){n++}else{break}}return n};
  out.push({w:r.width,h:r.height,edge:edge,rx:run(1,0),ry:run(0,1),src:p.src.slice(-60)})});
 window.__look=out};im.src='data:image/png;base64,'+%s;return 1"""


def look(c, a, name, selector, least):
    a.idle()
    a.shot("covers-" + name)
    time.sleep(0.4)
    c.js(LOOK % (json.dumps(selector), json.dumps(c.call("Page.captureScreenshot", format="png")["data"])))
    got = c.until("window.__look")
    bad = [x for x in got if abs(x["w"] - x["h"]) > 0.6 or x["edge"] != "blue,blue,blue,blue" or abs(x["rx"] - x["ry"]) > 2]
    check("%s: %d covers square, no bars, no stretching" % (name, len(got)), len(got) >= least and not bad, bad[:3])


def main(shots, app):
    fixtures.yt_thumb = thumbs
    pictures = {k: base64.b64encode(picture(*v)).decode() for k, v in FILES.items()}
    pictures["square"] = base64.b64encode(picture(544, 544)).decode()
    c = bench.Chrome(os.environ["CHROME"])
    a = bench.App(c, app, fixtures.serve(), 1, "youtube", shots)

    def answer(p):
        name = p["request"]["url"].rsplit("/", 1)[1].split(".")[0]
        c.send("Fetch.fulfillRequest", requestId=p["requestId"], responseCode=200,
               responseHeaders=[{"name": "Content-Type", "value": "image/png"}], body=pictures.get(name, pictures["square"]))
    c.on["Fetch.requestPaused"] = answer
    c.call("Fetch.enable", patterns=[{"urlPattern": "https://lh3.googleusercontent.com/*"}, {"urlPattern": "https://i.ytimg.com/*"}])
    try:
        a.load()
        look(c, a, "home", "#main .art:not(.round)", 6)
        a.click('[data-view="playlists"]')
        card = '#main .card[data-kind="playlist"]'
        c.until("!document.querySelector('#main .home')&&!!document.querySelector('%s')" % card)
        look(c, a, "library", "#main .art", 5)  # one whole row: the New playlist button is above it
        c.js("document.querySelectorAll('%s')[1].click()" % card)
        c.until("!!document.querySelector('#main .detail .row')")
        look(c, a, "playlist", "#main .art", 4)
        for i, shape in enumerate(("4x3-small", "4x3-large", "16x9", "square")):
            c.js("document.querySelector('#main [data-key=\"tracks-t-%d\"]').click()" % i)
            time.sleep(0.5)
            look(c, a, "bar-" + shape, "#bar-art", 1)
            a.click('[data-action="now-playing"]')
            look(c, a, "player-" + shape, "#np-art, #player .row .art, #np-upnext .art, #player .art.tiny", 1)
            a.key("back")
        a.click('[data-view="queue"]')
        look(c, a, "queue", "#main .art", 4)
        sent = c.js("return ['hqdefault','sddefault','hq720'].map(function(n){return BC.Remote.toWire({id:'x',artUrl:'https://i.ytimg.com/vi/x/'+n+'.jpg?a=1'}).thumbnail})")
        check("Connect remotes get pictures without bars", [u.split("/")[-1] for u in sent] == ["mqdefault.jpg", "mqdefault.jpg", "hq720.jpg?a=1"], sent)
        check("no script errors", not a.errors, a.errors)
    finally:
        c.close()
    print("\n%s" % ("failed: " + ", ".join(failed) if failed else "all passed"))
    return 1 if failed else 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--shots")
    ap.add_argument("--app", default=APP)
    args = ap.parse_args()
    if not os.environ.get("CHROME"):
        sys.exit("Set CHROME to a chrome-headless-shell or Chromium executable.")
    sys.exit(main(args.shots, args.app))
