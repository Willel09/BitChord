"""Reads the probe's queue with Vorssaint's own Now Playing adapter, as its notch does."""
import base64, json, subprocess, sys, threading, time, uuid

app, bundle, log = sys.argv[1:4]
vorssaint = "/Applications/Vorssaint.app/Contents"
subprocess.run(["open", "-g", "-n", "--stderr", log, app], check=True)
time.sleep(1)
pid = int(subprocess.check_output(["pgrep", "-n", "-f", app + "/Contents/MacOS"], text=True))
replies = []
adapter = None
try:
    time.sleep(2)
    adapter = subprocess.Popen(
        ["/usr/bin/perl", vorssaint + "/Resources/now-playing.pl",
         vorssaint + "/Frameworks/libVorssaintNowPlaying.dylib", "watch_all"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    threading.Thread(target=lambda: [replies.append(json.loads(line)) for line in adapter.stdout], daemon=True).start()

    def send(line):
        adapter.stdin.write(line + "\n")
        adapter.stdin.flush()

    def b64(text):
        return base64.b64encode(text.encode()).decode()

    def latest(key):
        return next((r for r in reversed(replies) if key in r and r.get("pid", pid) == pid), None)

    time.sleep(1.5)
    send(f"source {pid} {b64(bundle)}")
    time.sleep(2)
    # Never go on while the adapter follows another app: that is the listener's.
    if not (replies and replies[-1].get("pid") == pid):
        sys.exit("FAIL: the adapter did not follow the probe")
    request = str(uuid.uuid4()).upper()
    send("queue " + request)
    time.sleep(3)

    def show(label):
        queue = latest("queueItems")
        if not queue:
            sys.exit(f"FAIL: no queue ({label})")
        print(f"{label}: playing {queue['currentIdentifier']}, canPlay {queue['queueCanPlay']}, "
              f"current cover {len(queue.get('currentArtworkBase64') or '')}")
        for row in queue["queueItems"]:
            print(f"  {row['offset']} {row['id']} {row['title']} / {row['artist']} cover {len(row.get('artworkBase64', ''))}")
        return queue

    queue = show("before")
    row = queue["queueItems"][1]
    send(f"queue-play {request} {pid} {row['offset']} {b64(queue['currentIdentifier'])} {b64(row['id'])}")
    time.sleep(4)
    action = next((r for r in replies if "queueActionOK" in r), {})
    print("jump to", row["id"], "->", action.get("queueActionOK"))
    after = show("after")
    now = next((r for r in reversed(replies) if r.get("pid") == pid and "kMRMediaRemoteNowPlayingInfoTitle" in r), {})
    print("now playing:", {k.replace("kMRMediaRemoteNowPlayingInfo", ""): v for k, v in now.items()
                           if k.endswith(("Title", "Artist", "Duration", "ElapsedTime", "PlaybackRate"))})
    send("queue-stop")
    time.sleep(0.3)
    if not (action.get("queueActionOK") and after["currentIdentifier"] == row["id"]):
        sys.exit("FAIL: jump")
    print("PASS")
finally:
    if adapter:
        adapter.kill()
    subprocess.run(["kill", str(pid)])
    print(open(log).read())
