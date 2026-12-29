#!/usr/bin/env python3
"""End-to-end UI smoke test on macOS: real companion + the TV app in WebKit, driven by remote keys.

    python3 tests/ui/smoke.py [--keep]

Builds a temporary library (real PCM WAV, plus AAC via afconvert when present),
starts the companion on 127.0.0.1, pairs, then runs smoke.swift. Screenshots go to
build/ui-smoke/. Not part of run-tests.sh because it needs Swift and a GUI session.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.dirname(HERE))
import fixtures_audio as fx  # noqa: E402
import importlib.util  # noqa: E402

spec = importlib.util.spec_from_file_location("srv", os.path.join(ROOT, "companion", "bitchord_tv_server.py"))
srv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(srv)


def main():
    tmp = tempfile.mkdtemp()
    music = os.path.join(tmp, "music")
    album = os.path.join(music, "Northern Static", "Signal Fires")
    os.makedirs(album)
    for i, name in enumerate(["Signal Fires", "Low Orbit", "Tide Tables", "Afterglow"], 1):
        path = os.path.join(album, "%02d %s.wav" % (i, name))
        fx.write_wav(path, seconds=6 + i, rate=22050)
        if shutil.which("afconvert") and i == 4:
            m4a = path[:-4] + ".m4a"
            subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", path, m4a], check=True)
            os.remove(path)
    with open(os.path.join(album, "cover.png"), "wb") as f:
        f.write(open(os.path.join(ROOT, "app", "icon.png"), "rb").read())
    fx.build_library(os.path.join(music, "more"))
    names = sorted(n for n in os.listdir(album) if n.endswith((".wav", ".m4a")))
    with open(os.path.join(music, "Road Trip.m3u"), "w") as f:
        f.write("".join("Northern Static/Signal Fires/%s\n" % n for n in names))
    for n in names:
        with open(os.path.join(album, os.path.splitext(n)[0] + ".lrc"), "w") as f:
            f.write("[00:00.00]First line of the song\n[00:02.00]Second line\n[00:04.00]Third line\n")

    auth = srv.Auth(os.path.join(tmp, "state"), announce=lambda *_: None)
    lib = srv.Library([music])
    lib.scan()
    server = srv.Server(("127.0.0.1", 0), lib, auth)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    token, _ = auth.pair(auth.new_pin(), "UI smoke")
    base = "http://127.0.0.1:%d" % server.server_address[1]

    out = os.path.join(ROOT, "build", "ui-smoke")
    os.makedirs(out, exist_ok=True)
    proc = subprocess.run(["swift", os.path.join(HERE, "smoke.swift"), os.path.join(ROOT, "app", "index.html"), base, token, out, auth.new_pin()],
                          capture_output=True, text=True, timeout=240)
    server.shutdown()
    if "--keep" not in sys.argv:
        shutil.rmtree(tmp)
    if proc.returncode != 0:
        print(proc.stdout, proc.stderr, file=sys.stderr)
        return 1
    res = json.loads(proc.stdout.strip().splitlines()[-1])
    print(json.dumps(res, indent=1, sort_keys=True))

    checks = [
        ("home shows the library", res["shot:home"]["layer"] == "shell" and res["shot:home"]["shelves"] >= 3),
        ("arrow + OK opens an album", bool(res["shot:album"]["title"]) and res["shot:album"]["rows"] > 0),
        ("OK on a song plays real audio", not res["playing"]["paused"] and res["playing"]["time"] > 0.3 and "/media/stream/" in res["playing"]["src"]),
        ("track next media key changes song", res["afterNext"]["bar"] != res["playing"]["bar"] and not res["afterNext"]["paused"]),
        ("play/pause key pauses", res["pause"] is True),
        ("play/pause key resumes", res["resumed"] is True),
        ("more button opens the action sheet", res["openMore"]["sheet"] and res["shot:sheet"] == 5),
        ("sheet action adds to queue", not res["sheetAddQueue"]["sheet"] and "Added" in res["sheetAddQueue"]["toast"]),
        ("blue key opens now playing", res["blueNowPlaying"]["player"]),
        ("seek bar rewinds 10 s with Left", res["seek"]["focus"] == "np-seek" and res["seek"]["moved"] < -1),
        ("back closes now playing", not res["backFromPlayer"]["player"]),
        ("search finds songs", res["shot:search"]["songs"] >= 1),
        ("queue view lists the queue", res["shot:queue"]["rows"] >= 4 and res["shot:queue"]["current"]),
        ("settings shows the companion", "127.0.0.1" in (res["shot:settings"] or "")),
        ("wrong PIN is reported", "PIN" in res["wrongPinStatus"]),
        ("pairing from the setup screen works", res["paired"]["shell"] and res["paired"]["saved"]),
        ("no script errors", res["errors"] == []),
    ]
    failed = [name for name, ok in checks if not ok]
    for name, ok in checks:
        print(("ok   " if ok else "FAIL ") + name)
    print("screenshots in", os.path.relpath(out, os.getcwd()))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
