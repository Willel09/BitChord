"""Drives the party harness: one host and several guests, each its own process."""
import base64
import json
import os
import socket
import struct
import subprocess
import sys
import time
import urllib.request

BIN = sys.argv[1]
failures = []
processes = []


def check(ok, what, detail=None):
    print(("  ok   " if ok else "  FAIL ") + what, flush=True)
    if not ok:
        failures.append(what)
        if detail is not None:
            print("       ", detail)


class Device:
    def __init__(self, name, *args):
        # A binary name per device gives each its own preferences, so its own
        # install id, as two phones would have.
        path = os.path.join(os.path.dirname(BIN), "bcparty-" + name)
        if not os.path.exists(path):
            os.link(BIN, path)
        self.name = name
        self.log = open(path + ".log", "a")
        self.p = subprocess.Popen([path, *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=self.log, text=True)
        processes.append(self.p)

    def read(self):
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise RuntimeError(self.name + " died, see " + self.log.name)
            if line.startswith("JSON "):
                return json.loads(line[5:])

    def cmd(self, text):
        self.p.stdin.write(text + "\n")
        self.p.stdin.flush()
        return self.read()

    def wait(self, what, predicate, timeout=8):
        end = time.time() + timeout
        while True:
            state = self.cmd("state")
            if predicate(state):
                check(True, f"{self.name}: {what}")
                return state
            if time.time() > end:
                check(False, f"{self.name}: {what}", state)
                return state
            time.sleep(0.2)


def names(s):
    return sorted(m["name"] for m in s["members"])


def close_to(s, tolerance=1500):
    return abs(s["localPos"] - s["partyPos"]) < tolerance


def party():
    host = Device("host")
    started = host.cmd("play h1,h2")  # playing before the party exists
    h = host.cmd("host Hanna")
    check(h.get("inParty"), "create party on this Mac", h)
    h = host.wait("socket live, clock synced", lambda s: s["live"] and s["synced"])
    h = host.wait("host's own music seeds the party", lambda s: s["track"] == "h1" and s["queue"] == ["h1", "h2"])
    invite = h["invite"]
    check(invite.startswith("bitchord://party/") and "?server=http://" in invite, "invite link carries the server", invite)

    a = Device("anna")
    p = a.cmd("preview " + invite)
    check(p.get("host") == "Hanna" and p.get("count") == 1, "preview before joining", p)
    a.cmd("join " + invite + " Anna")
    a.wait("joined, live", lambda s: s["live"] and names(s) == ["Anna", "Hanna"])
    a.wait("plays the party song in step", lambda s: s["localTrack"] == "h1" and s["localState"] == "playing" and close_to(s), 12)
    b = Device("bo")
    b.cmd("joinlink " + invite + " Bo")
    for d in (host, a, b):
        d.wait("roster of three, all connected",
               lambda s: names(s) == ["Anna", "Bo", "Hanna"] and all(m["connected"] for m in s["members"]))

    host.cmd("toggle")
    for d in (host, a, b):
        d.wait("host pause pauses", lambda s: not s["playing"] and s["localState"] == "paused")
    pos = host.cmd("state")["partyPos"]
    time.sleep(1.2)
    check(host.cmd("state")["partyPos"] == pos, "paused position stands still")
    a.cmd("toggle")
    for d in (host, a, b):
        d.wait("guest play resumes everybody", lambda s: s["playing"] and s["localState"] == "playing")

    b.cmd("seek 90")
    for d in (host, a, b):
        d.wait("guest seek moves everybody", lambda s: s["partyPos"] >= 90000 and s["localPos"] >= 89000 and close_to(s))

    a.cmd("next")
    for d in (host, a, b):
        d.wait("next", lambda s: s["track"] == "h2" and s["localTrack"] == "h2" and s["localState"] == "playing")
    time.sleep(1.0)
    a.cmd("prev")
    for d in (host, b):
        d.wait("previous within 3 s goes back a song", lambda s: s["track"] == "h1" and s["localTrack"] == "h1")

    b.cmd("play s3a,s3b,x3")
    for d in (host, a, b):
        d.wait("picking a song in the app plays it for everybody",
               lambda s: s["track"] == "s3a" and s["localTrack"] == "s3a" and s["queue"] == ["s3a", "s3b", "x3"])
    for d in (host, a):
        d.wait("auto-advance at end of song", lambda s: s["track"] == "s3b" and s["localTrack"] == "s3b", 8)
    host.wait("auto-advance again", lambda s: s["track"] == "x3" and s["localTrack"] == "x3", 8)

    a.cmd("add q1")
    b.cmd("playnext q2")
    for d in (host, a):
        d.wait("add to queue and play next are shared", lambda s: s["queue"][-2:] == ["q2", "q1"])
    host.cmd("remove q2")
    a.wait("remove from queue", lambda s: "q2" not in s["queue"])

    host.cmd("play n1,n2")
    a.wait("song without duration plays", lambda s: s["track"] == "n1" and s["localTrack"] == "n1")
    a.cmd("end")
    time.sleep(1.0)
    check(host.cmd("state")["track"] == "n1", "a guest reaching the end does not skip")
    host.cmd("end")
    for d in (host, a, b):
        d.wait("host's end advances an unknown-length song", lambda s: s["track"] == "n2" and s["localTrack"] == "n2")

    host.cmd("play r1")
    a.wait("one-song queue", lambda s: s["track"] == "r1" and s["localTrack"] == "r1")
    host.cmd("seek 60")
    time.sleep(1.5)
    host.cmd("play r1")
    a.wait("same song picked again restarts", lambda s: s["partyPos"] < 20000 and close_to(s), 10)
    host.wait("and keeps playing on the host", lambda s: s["localState"] == "playing" and close_to(s), 10)

    a.cmd("play local1")
    s = a.cmd("state")
    check(s["refused"] and s["track"] == "r1", "local file is refused, not played", s)

    host.cmd("lock on")
    a.wait("lock reaches guests", lambda s: s["locked"])
    a.cmd("play z1")
    a.cmd("next")
    a.cmd("toggle")
    time.sleep(1.5)
    s = a.cmd("state")
    check(s["track"] == "r1" and s["playing"], "locked guest cannot drive the party", s)
    check(s["localState"] == "paused", "locked guest can still pause its own device", s)
    a.cmd("toggle")
    a.wait("and resume it", lambda s: s["localState"] == "playing" and close_to(s), 12)
    host.cmd("lock off")
    a.wait("unlock", lambda s: not s["locked"])

    host.cmd("size 3")
    host.wait("party size", lambda s: s["max"] == 3)
    c = Device("cleo")
    r = c.cmd("join " + invite + " Cleo")
    check("full" in r.get("error", "").lower(), "full party refuses a fourth", r)
    host.cmd("size 5")

    host.cmd("kick Bo")
    b.wait("kicked, told why", lambda s: not s["inParty"] and "removed" in s["failure"])
    host.wait("kick leaves roster", lambda s: names(s) == ["Anna", "Hanna"])
    check(b.cmd("state")["configuredServer"] == "", "guest's own server setting is restored")

    a.cmd("leave")
    host.wait("leave updates roster", lambda s: names(s) == ["Hanna"])
    a.cmd("join " + invite + " Anna")
    a.wait("rejoin", lambda s: s["live"] and names(s) == ["Anna", "Hanna"])

    # Reconnect: freeze the guest so the server sees nothing, then thaw it.
    a.p.send_signal(17)  # SIGSTOP
    time.sleep(2)
    host.cmd("play m1,m2")
    a.p.send_signal(19)  # SIGCONT
    a.wait("catches up after being frozen", lambda s: s["live"] and s["localTrack"] == "m1", 15)

    host.cmd("leave")
    a.wait("host leaving ends the party for guests", lambda s: not s["inParty"] and "ended" in s["failure"])
    a.cmd("toggle")
    a.cmd("play own1")
    a.wait("player is the guest's own again", lambda s: s["localTrack"] == "own1" and s["localState"] == "playing")

    # A second party from the same process: new server, new port.
    h = host.cmd("host Hanna")
    h = host.wait("can host again", lambda s: s["live"])
    a.cmd("join " + h["invite"] + " Anna")
    a.wait("and be joined again", lambda s: s["live"] and len(s["members"]) == 2)
    host.p.stdin.close()  # the host process just disappears
    host.p.wait(timeout=10)
    a.wait("host app vanishing shows as reconnecting", lambda s: not s["live"], 40)
    a.cmd("leave")
    a.wait("and leaving still works", lambda s: not s["inParty"])


def recv_frames(sock, seconds):
    sock.settimeout(seconds)
    data = b""
    try:
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                return data, True
            data += chunk
    except (TimeoutError, socket.timeout):
        return data, False


def server_checks():
    s = Device("server", "server")
    base = s.read()["address"]
    host, port = base[7:].split(":")

    def post(path, body, token=None):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        req = urllib.request.Request(base + path, json.dumps(body).encode(), headers)
        return json.load(urllib.request.urlopen(req, timeout=5))

    def preview(code):
        return json.load(urllib.request.urlopen(f"{base}/api/parties/{code}/preview", timeout=5))

    def raw(data):
        sock = socket.create_connection((host, int(port)))
        sock.sendall(data)
        return sock

    party = post("/api/parties", {"displayName": "H", "deviceId": "h"})
    code = party["code"]
    guest = post(f"/api/parties/{code}/join", {"displayName": "G", "deviceId": "g"})

    idle = raw(b"GET /heal")
    _, closed = recv_frames(idle, 6)
    check(closed, "server drops a connection that never finishes a request")

    def upgrade(token):
        key = base64.b64encode(os.urandom(16)).decode()
        return raw((f"GET /ws/parties/{code} HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer {token}\r\n\r\n").encode())

    silent = upgrade(guest["token"])
    _, closed = recv_frames(silent, 8)
    check(closed, "server drops a socket that goes silent")
    check(preview(code)["memberCount"] == 2, "away member keeps the slot at first")
    time.sleep(6)
    check(preview(code)["memberCount"] == 1, "long-away member is removed; host stays", preview(code))

    for bad in (b"POST /api/parties HTTP/1.1\r\nContent-Length: -5\r\n\r\n",
                b"POST /api/parties HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n"):
        raw(bad).close()
    huge = upgrade(party["token"])
    time.sleep(0.3)
    huge.sendall(bytes([0x81, 0xFF]) + struct.pack(">Q", 0xFFFFFFFFFFFFFFF0) + b"\0\0\0\0")
    time.sleep(0.5)
    check(preview(code)["code"] == code, "server survives hostile lengths")

    def heartbeats(token, control, seconds):
        sock = upgrade(token)
        def send(obj):
            payload = json.dumps(obj).encode()
            mask = os.urandom(4)
            sock.sendall(bytes([0x81, 0x80 | len(payload)]) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))
        time.sleep(0.3)
        send(control)
        recv_frames(sock, 0.3)
        count, end = 0, time.time() + seconds
        while time.time() < end:
            send({"type": "ping", "clientMs": 1})
            data, _ = recv_frames(sock, 1)
            count += data.count(b'"type":"state"')
        sock.close()
        return count

    track = {"videoId": "a", "title": "a", "artist": "a"}
    playing = heartbeats(party["token"], {"type": "control", "action": "setTrack", "track": track}, 7)
    paused = heartbeats(party["token"], {"type": "control", "action": "pause"}, 7)
    check(playing >= 2 and paused == 0, "heartbeat slows while paused", (playing, paused))
    s.p.stdin.close()
    s.p.wait(timeout=10)


try:
    party()
    server_checks()
finally:
    for p in processes:
        if p.poll() is None:
            p.send_signal(19)
            p.kill()

print(f"\n{len(failures)} check(s) failed" if failures else "\nall party end-to-end checks passed")
sys.exit(1 if failures else 0)
