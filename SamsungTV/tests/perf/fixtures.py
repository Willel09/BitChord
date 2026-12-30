"""A fake companion and a fake YouTube Music relay with a large library, on 127.0.0.1.

Every API answer is delayed by API_DELAY and every cover by ART_DELAY, so loading
order shows up in the numbers. Covers are real JPEGs made with macOS `sips`.
"""
import json
import os
import re
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, unquote, urlparse

API_DELAY = 0.08
ART_DELAY = 0.01
SONGS = 600
COVERS = 12
SIZES = (60, 120, 226, 320, 544)


def _png(path, seed, side=544):
    """Soft blobs plus stripes: compresses like a cover, not like a flat colour."""
    import math
    hue = seed * 0.9
    base = [int(110 + 100 * math.sin(hue + k * 2.1)) for k in range(3)]
    raw = bytearray()
    for y in range(side):
        raw.append(0)
        for x in range(side):
            d = math.hypot(x - side * 0.35, y - side * 0.4) / side
            s = 1.15 - d + (0.18 if ((x + y * (seed % 3 + 1)) // 34) % 3 == 0 else 0)
            for b in base:
                raw.append(max(0, min(255, int(b * s))))
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", side, side, 8, 2, 0, 0, 0)) +
                chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b""))


def covers():
    folder = os.path.join(tempfile.gettempdir(), "bitchord-tv-perf-covers-v1")
    os.makedirs(folder, exist_ok=True)
    for i in range(COVERS):
        done = [os.path.join(folder, "%d-%d.jpg" % (i, s)) for s in SIZES]
        if all(os.path.exists(p) for p in done):
            continue
        png = os.path.join(folder, "%d.png" % i)
        _png(png, i)
        for s, out in zip(SIZES, done):
            subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "85", "-z", str(s), str(s), png, "--out", out],
                           check=True, stdout=subprocess.DEVNULL)
    return {(i, s): open(os.path.join(folder, "%d-%d.jpg" % (i, s)), "rb").read() for i in range(COVERS) for s in SIZES}


WORDS = "Signal Fires Northern Static Paper Moon Glass Harbour Slow Light Velvet Road Night Atlas Golden Hour".split()


def name(i, n=3):
    return " ".join(WORDS[(i * 7 + k * 5) % len(WORDS)] for k in range(n))


# ---- companion ------------------------------------------------------------------

def track(i):
    return {"id": "t%d" % i, "title": name(i) + " %d" % (i + 1), "artist": name(i + 3, 2), "artistId": "r%d" % (i % 40), "album": name(i + 5, 2),
            "albumId": "a%d" % (i % 60), "trackNumber": i + 1, "duration": 150 + i % 120, "format": "AAC", "year": 2020,
            "artUrl": "/media/art/%d" % (i % COVERS)}


def album(i):
    return {"id": "a%d" % i, "title": name(i, 2), "artist": name(i + 3, 2), "artistId": "r%d" % (i % 40), "year": 2000 + i % 25,
            "trackCount": 12, "duration": 2400, "artUrl": "/media/art/%d" % (i % COVERS)}


def artist(i):
    return {"id": "r%d" % i, "name": name(i + 3, 2), "albumCount": 3, "trackCount": 30, "artUrl": "/media/art/%d" % ((i + 4) % COVERS)}


def playlist(i):
    return {"id": "p%d" % i, "title": name(i + 9, 2), "trackCount": SONGS, "artUrl": "/media/art/%d" % ((i + 2) % COVERS)}


def companion(path, q):
    lim = int(q.get("limit", ["60"])[0])
    off = int(q.get("offset", ["0"])[0])
    page = lambda make, total: {"items": [make(i) for i in range(off, min(total, off + lim))], "total": total}
    if path == "/api/library":
        return {"tracks": 3000, "albums": 300, "artists": 120, "scanning": False}
    if path == "/api/info":
        return {"name": "BitChord TV Companion", "host": "perf", "version": "1"}
    if path == "/api/albums":
        return page(album, 300)
    if path == "/api/artists":
        return page(artist, 120)
    if path == "/api/tracks":
        return page(track, 3000)
    if path == "/api/playlists":
        return {"items": [playlist(i) for i in range(12)]}
    if path.startswith("/api/playlists/"):
        return dict(playlist(int(path.rsplit("p", 1)[1])), tracks=[track(i) for i in range(SONGS)], duration=SONGS * 200)
    if path.startswith("/api/albums/"):
        return dict(album(int(path.rsplit("a", 1)[1])), tracks=[track(i) for i in range(12)])
    if path.endswith("/source"):
        return {"url": "/media/stream/x.wav", "mime": "audio/wav", "expires": 0}
    if path.endswith("/lyrics"):
        return {"synced": True, "lines": [{"t": n * 2, "text": "Lyric line %d" % n} for n in range(40)]}
    if path == "/api/bitchord":
        return {"playlists": [], "pins": [], "homePins": [], "sorts": {}, "covers": {}}
    return None


# ---- YouTube Music --------------------------------------------------------------

def runs(*parts):
    return {"runs": [{"text": p} if isinstance(p, str) else p for p in parts]}


def browse(text, bid):
    return {"text": text, "navigationEndpoint": {"browseEndpoint": {"browseId": bid}}}


def yt_thumb(i):
    base = "https://lh3.googleusercontent.com/perf%d" % (i % COVERS)
    return {"musicThumbnailRenderer": {"thumbnail": {"thumbnails": [
        {"url": base + "=w60-h60-l90-rj", "width": 60, "height": 60}, {"url": base + "=w226-h226-l90-rj", "width": 226, "height": 226}]}}}


def yt_row(i):
    return {"musicResponsiveListItemRenderer": {
        "thumbnail": yt_thumb(i), "playlistItemData": {"videoId": "v%09d_" % i},
        "flexColumns": [{"musicResponsiveListItemFlexColumnRenderer": {"text": r}} for r in (
            runs(name(i) + " %d" % (i + 1)), runs(browse(name(i + 3, 2), "UCperf%d" % (i % 40))), runs(browse(name(i + 5, 2), "MPREperf%d" % (i % 60))))],
        "fixedColumns": [{"musicResponsiveListItemFixedColumnRenderer": {"text": runs("3:%02d" % (i % 60))}}],
        "menu": {"menuRenderer": {"items": [{"menuNavigationItemRenderer": {"text": runs("Item %d" % k), "trackingParams": "x" * 60}} for k in range(8)]}}}}


def yt_card(i):
    kind = ("VLPLperf%d", "MPREperf%d", "UCperf%d")[i % 3] % i
    return {"musicTwoRowItemRenderer": {"title": runs(name(i + 9, 2)), "subtitle": runs("Playlist", " • ", name(i, 2)), "thumbnailRenderer": yt_thumb(i),
                                        "navigationEndpoint": {"browseEndpoint": {"browseId": kind}}}}


def yt_playlist(i):
    c = yt_card(i * 3)
    return c


def cont(n):
    return [{"nextContinuationData": {"continuation": "songs%d" % n}}] if n < SONGS else []


def youtube(body):
    bid, token = body.get("browseId"), body.get("continuation")
    ctx = {"responseContext": {"visitorData": "perf"}}
    if body.get("contentCheckOk"):  # the player endpoint; bench.py never loads the URL
        return dict(ctx, playabilityStatus={"status": "OK"}, streamingData={"adaptiveFormats": [
            {"itag": 140, "url": "https://perf.googlevideo.com/x", "mimeType": 'audio/mp4; codecs="mp4a.40.2"'}]})
    if token and token.startswith("songs"):
        at = int(token[5:])
        shelf = {"contents": [yt_row(i) for i in range(at, min(SONGS, at + 100))], "continuations": cont(at + 100)}
        return dict(ctx, continuationContents={"musicPlaylistShelfContinuation": shelf})
    if bid == "FEmusic_home":
        shelves = [{"musicCarouselShelfRenderer": {"header": {"h": {"title": runs(name(s + 2, 2))}}, "contents": [yt_card(s * 20 + i) for i in range(20)]}} for s in range(10)]
        return dict(ctx, contents={"sectionListRenderer": {"contents": shelves}})
    if bid and bid.startswith("VL"):
        shelf = {"contents": [yt_row(i) for i in range(100)], "continuations": cont(100)}
        return dict(ctx, header={"musicDetailHeaderRenderer": {"title": runs(name(4, 2)), "subtitle": runs("Playlist"), "thumbnail": yt_thumb(3)}},
                    contents={"sectionListRenderer": {"contents": [{"musicPlaylistShelfRenderer": shelf}]}})
    if bid and bid.startswith("FEmusic_liked_playlists"):
        return dict(ctx, contents={"gridRenderer": {"items": [yt_playlist(i) for i in range(40)]}})
    if bid:
        return dict(ctx, contents={"gridRenderer": {"items": [yt_card(i) for i in range(60)]}})
    return ctx


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    art = {}
    cache = {}

    def log_message(self, *a):
        pass

    def _send(self, body, kind="application/json", status=200, cacheable=False):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "*, Authorization, Content-Type, X-BC-Cookie, X-BC-AuthUser, X-Goog-Visitor-Id")
        self.send_header("Access-Control-Max-Age", "600")
        self.send_header("Cache-Control", "max-age=86400" if cacheable else "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self._send(b"")

    def _api(self, key, make):
        time.sleep(API_DELAY)
        if key not in self.cache:
            data = make()
            self.cache[key] = None if data is None else json.dumps(data).encode()
        body = self.cache[key]
        self._send(body or b"{}", status=200 if body else 404)

    def do_GET(self):
        u = urlparse(self.path)
        m = re.match(r"/(?:media/art/|yt/perf)(\d+)(?:=w(\d+))?", u.path)
        if m:
            time.sleep(ART_DELAY)
            want = int(m.group(2) or 544)
            size = next((s for s in SIZES if s >= want), SIZES[-1])
            return self._send(self.art[(int(m.group(1)), size)], "image/jpeg", cacheable=True)
        if u.path == "/relay/ping":
            return self._send(b"{}")
        if u.path.startswith("/api/"):
            return self._api(self.path, lambda: companion(unquote(u.path), parse_qs(u.query)))
        return self._send(b"", status=404)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        self._api("yt:%s:%s:%s" % (body.get("browseId"), body.get("continuation"), body.get("contentCheckOk")), lambda: youtube(body))


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def handle_error(self, request, client_address):
        pass  # the page went away mid-answer


def serve():
    Handler.art = covers()
    server = Server(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return "http://127.0.0.1:%d" % server.server_address[1]


if __name__ == "__main__":
    print(serve())
    sys.stdout.flush()
    threading.Event().wait()
