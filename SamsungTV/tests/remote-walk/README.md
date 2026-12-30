# Remote-only walkthrough

Offscreen, muted WKWebView; arrows, OK and Back only. Needs Swift and Python. Output in `build/remote-walk/`.

    python3 run_computer.py [home search playlists albums artists songs queue settings]
    BIG=40 python3 run_computer.py songs   # long lists
    python3 flows.py                        # real key sequences, computer mode
    python3 run_youtube.py                  # anonymous YouTube Music (needs internet; relay.py stands in for the TV service)
    python3 probe.py                        # short repros of the reported focus bugs
