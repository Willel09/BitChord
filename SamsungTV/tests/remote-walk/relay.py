"""Python stand-in for app/service/service.js (this Mac has no Node): /ping, /yt, /media, /web.

Anonymous only, 127.0.0.1 only. Logs every media request so tests can see failures.
"""
import http.server
import json
import threading
import urllib.error
import urllib.parse
import urllib.request

LOG = []
ORIGIN = "https://music.youtube.com"


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body=b"", kind="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-BC-Cookie, X-BC-AuthUser, X-BC-PageId, X-BC-Bearer, X-Goog-Visitor-Id")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def fetch(self, req, label):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                data = r.read()
                LOG.append((label, r.status, len(data)))
                return self.reply(r.status, data, "application/octet-stream" if label.startswith("media") else "application/json")
        except urllib.error.HTTPError as e:
            LOG.append((label, e.code, 0))
            return self.reply(e.code, e.read())
        except Exception as e:  # network
            LOG.append((label, 502, str(e)))
            return self.reply(502)

    def do_OPTIONS(self):
        self.reply(204)

    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(url.query)
        if url.path == "/ping":
            return self.reply(200, b'{"ok":true,"v":2}')
        target = q.get("url", [""])[0]
        host = urllib.parse.urlparse(target).hostname or ""
        if url.path == "/media" and host.endswith(".googlevideo.com"):
            rng = q["range"][0]
            return self.fetch(urllib.request.Request(target, headers={"Range": "bytes=" + rng, "User-Agent": self.headers.get("User-Agent", "")}), "media " + rng)
        if url.path == "/web" and host:
            return self.fetch(urllib.request.Request(target, headers={"User-Agent": "Mozilla/5.0"}), "web " + host)
        self.reply(404)

    def do_POST(self):
        url = urllib.parse.urlparse(self.path)
        target = urllib.parse.parse_qs(url.query).get("url", [""])[0]
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if url.path != "/yt" or urllib.parse.urlparse(target).hostname not in ("music.youtube.com", "www.youtube.com"):
            return self.reply(404)
        headers = {"Content-Type": "application/json", "User-Agent": self.headers.get("User-Agent", "")}
        if self.headers.get("X-Goog-Visitor-Id"):
            headers["X-Goog-Visitor-Id"] = self.headers["X-Goog-Visitor-Id"]
        if "music.youtube.com" in target:
            headers.update({"Origin": ORIGIN, "X-Origin": ORIGIN, "Referer": ORIGIN + "/"})
        self.fetch(urllib.request.Request(target, data=body, headers=headers), "yt " + urllib.parse.urlparse(target).path.split("/v1/")[-1])


def start():
    try:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 8769), Handler)
    except OSError as e:
        print("relay port busy:", e)
        return None
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server
