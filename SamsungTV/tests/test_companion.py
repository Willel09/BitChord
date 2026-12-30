"""Tests for companion/bitchord_tv_server.py: tags, library, pairing, signed media, HTTP and file safety."""

import http.client
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import fixtures_audio as fx  # noqa: E402

spec = importlib.util.spec_from_file_location("bitchord_tv_server", os.path.join(ROOT, "companion", "bitchord_tv_server.py"))
srv = importlib.util.module_from_spec(spec)
spec.loader.exec_module(srv)

with open(os.path.join(HERE, "fixtures", "contract.json")) as fh:
    CONTRACT = json.load(fh)


class Clock:
    def __init__(self, t=1_800_000_000.0):
        self.t = t

    def __call__(self):
        return self.t


class TagTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_mp3_id3v23_text_art_and_duration(self):
        p = os.path.join(self.dir, "x.mp3")
        fx.write_mp3(p, "Ünïcode Title", "Artist", "Album", "4/12", "2019", album_artist="Various")
        m = srv.read_metadata(p)
        self.assertEqual(m["tags"]["title"], "Ünïcode Title")
        self.assertEqual(m["tags"]["artist"], "Artist")
        self.assertEqual(m["tags"]["albumArtist"], "Various")
        self.assertEqual(srv._number(m["tags"]["track"]), 4)
        offset, length, mime = m["art"]
        with open(p, "rb") as f:
            f.seek(offset)
            self.assertEqual(f.read(length), fx.JPEG)
        self.assertEqual(mime, "image/jpeg")
        self.assertAlmostEqual(m["duration"], 38 * 1152 / 44100, delta=0.2)

    def test_flac_vorbis_comments_picture_and_streaminfo(self):
        p = os.path.join(self.dir, "x.flac")
        fx.write_flac(p, [("TITLE", "Song"), ("ARTIST", "Band"), ("ALBUMARTIST", "Band"), ("TRACKNUMBER", "07")], seconds=3)
        m = srv.read_metadata(p)
        self.assertEqual(m["tags"]["title"], "Song")
        self.assertEqual(m["tags"]["track"], "07")
        self.assertAlmostEqual(m["duration"], 3.0, places=2)
        offset, length, mime = m["art"]
        with open(p, "rb") as f:
            f.seek(offset)
            self.assertEqual(f.read(length), fx.PNG)
        self.assertEqual(mime, "image/png")

    def test_m4a_ilst_and_mvhd(self):
        p = os.path.join(self.dir, "x.m4a")
        fx.write_m4a(p, "Low Tide", "The Harbour", "Tidelines", track=3, seconds=125)
        m = srv.read_metadata(p)
        self.assertEqual(m["tags"]["title"], "Low Tide")
        self.assertEqual(m["tags"]["album"], "Tidelines")
        self.assertEqual(m["tags"]["track"], "3")
        self.assertAlmostEqual(m["duration"], 125, places=2)
        offset, length, _ = m["art"]
        with open(p, "rb") as f:
            f.seek(offset)
            self.assertEqual(f.read(length), fx.JPEG)

    def test_wav_duration(self):
        p = os.path.join(self.dir, "x.wav")
        fx.write_wav(p, seconds=1.5)
        self.assertAlmostEqual(srv.read_metadata(p)["duration"], 1.5, places=2)

    def test_garbage_files_do_not_raise(self):
        for ext in (".mp3", ".flac", ".m4a", ".ogg", ".wav"):
            p = os.path.join(self.dir, "bad" + ext)
            with open(p, "wb") as f:
                f.write(b"ID3\x04\x00\x00\x7f\x7f\x7f\x7f" + os.urandom(300))
            m = srv.read_metadata(p)
            self.assertIsInstance(m["tags"], dict)


class LibraryTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.music = os.path.join(self.dir, "music")
        os.makedirs(self.music)
        self.paths = fx.build_library(self.music)
        self.outside = os.path.join(self.dir, "private")
        os.makedirs(self.outside)
        fx.write_mp3(os.path.join(self.outside, "secret.mp3"), "Secret", "X", "Y")
        os.symlink(os.path.join(self.outside, "secret.mp3"), os.path.join(self.paths["loose"], "link.mp3"))
        os.symlink(self.outside, os.path.join(self.music, "linked-folder"))
        self.lib = srv.Library([self.music])
        self.lib.scan()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def titles(self):
        return sorted(t["title"] for t in self.lib.tracks.values())

    def test_scan_groups_albums_and_ignores_junk(self):
        self.assertEqual(set(self.titles()), {"Ça Commence", "field recording", "First Light", "Low Tide", "Undertow"})
        albums = {a["title"]: a for a in self.lib.albums.values()}
        self.assertEqual(set(albums), {"Tidelines", "Glass Rooms", "Loose"})
        tide = [self.lib.tracks[i]["title"] for i in albums["Tidelines"]["trackIds"]]
        self.assertEqual(tide, ["First Light", "Undertow", "Low Tide"])
        self.assertEqual(albums["Glass Rooms"]["year"], 2021)

    def test_symlinks_leaving_the_music_folder_are_skipped(self):
        self.assertNotIn("Secret", self.titles())
        for t in self.lib.tracks.values():
            self.assertTrue(srv.inside(self.music, t["path"]))

    def test_artwork_embedded_and_folder(self):
        albums = {a["title"]: a for a in self.lib.albums.values()}
        self.assertEqual(self.lib.read_art(albums["Tidelines"]["id"]), (fx.JPEG, "image/jpeg"))
        self.assertEqual(self.lib.read_art(albums["Glass Rooms"]["id"]), (fx.PNG, "image/png"))
        self.assertIsNone(self.lib.read_art(albums["Loose"]["id"]))
        self.assertIsNone(self.lib.read_art("nope"))

    def test_search_folds_accents_and_case(self):
        t, a, r = self.lib.search("ca commence")
        self.assertEqual([self.lib.tracks[i]["title"] for i in t], ["Ça Commence"])
        t, a, r = self.lib.search("HARBOUR")
        self.assertEqual(len(t), 3)
        self.assertEqual([self.lib.artists[i]["name"] for i in r], ["The Harbour"])
        self.assertEqual(self.lib.search("   "), ([], [], []))

    def test_ids_are_stable_across_rescans(self):
        before = set(self.lib.tracks)
        self.lib.scan()
        self.assertEqual(before, set(self.lib.tracks))


class AuthTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.clock = Clock()
        self.said = []
        self.auth = srv.Auth(os.path.join(self.dir, "state"), announce=self.said.append, clock=self.clock)

    def tearDown(self):
        shutil.rmtree(self.dir)

    def test_state_files_are_private_and_tokens_hashed(self):
        pin = self.auth.new_pin()
        token, cid = self.auth.pair(pin, "TV")
        state = os.path.join(self.dir, "state")
        self.assertEqual(os.stat(state).st_mode & 0o777, 0o700)
        self.assertEqual(os.stat(os.path.join(state, "secret.key")).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(os.path.join(state, "clients.json")).st_mode & 0o777, 0o600)
        with open(os.path.join(state, "clients.json")) as f:
            self.assertNotIn(token, f.read())
        again = srv.Auth(state, announce=lambda *_: None, clock=self.clock)
        self.assertEqual(again.client_for_token(token), cid)

    def test_pin_is_single_use(self):
        pin = self.auth.new_pin()
        self.auth.pair(pin, "TV")
        if self.auth.pin != pin:
            with self.assertRaises(PermissionError):
                self.auth.pair(pin, "Other")

    def test_pin_expires(self):
        pin = self.auth.new_pin()
        self.clock.t += srv.PIN_LIFETIME + 1
        with self.assertRaises(PermissionError) as cm:
            self.auth.pair(pin, "TV")
        self.assertEqual(str(cm.exception), "expired")

    def test_lockout_after_wrong_pins(self):
        pin = self.auth.new_pin()
        wrong = "%06d" % ((int(pin) + 1) % 1000000)
        reasons = []
        orig_timer = srv.threading.Timer
        srv.threading.Timer = lambda *a, **k: type("T", (), {"start": lambda self: None})()
        try:
            for _ in range(srv.PIN_MAX_FAILURES):
                with self.assertRaises(PermissionError) as cm:
                    self.auth.pair(wrong, "TV")
                reasons.append(str(cm.exception))
            with self.assertRaises(PermissionError) as cm:
                self.auth.pair(pin, "TV")  # even the right PIN is refused while locked
        finally:
            srv.threading.Timer = orig_timer
        self.assertEqual(reasons[-1], "locked")
        self.assertEqual(str(cm.exception), "locked")

    def test_signatures_bind_kind_id_client_and_expiry(self):
        token, cid = self.auth.pair(self.auth.new_pin(), "TV")
        url, exp = self.auth.sign("stream", "t1", cid, 60)
        from urllib.parse import parse_qs, urlsplit
        q = parse_qs(urlsplit(url).query)
        self.assertTrue(self.auth.verify("stream", "t1", q))
        self.assertFalse(self.auth.verify("stream", "t2", q))
        self.assertFalse(self.auth.verify("art", "t1", q))
        bad = dict(q, s=["0" * 40])
        self.assertFalse(self.auth.verify("stream", "t1", bad))
        self.clock.t += 61
        self.assertFalse(self.auth.verify("stream", "t1", q))
        self.clock.t -= 61
        self.auth.revoke(cid)
        self.assertFalse(self.auth.verify("stream", "t1", q))
        self.assertIsNone(self.auth.client_for_token(token))


class AddressTests(unittest.TestCase):
    def test_only_private_clients(self):
        for ip in ("192.168.1.4", "10.1.2.3", "172.16.0.9", "127.0.0.1", "::1", "fe80::1%en0", "fd12::3", "::ffff:192.168.0.2", "169.254.3.3"):
            self.assertTrue(srv.allowed_client(ip), ip)
        for ip in ("8.8.8.8", "1.1.1.1", "2001:4860::8888", "::ffff:8.8.8.8", "garbage"):
            self.assertFalse(srv.allowed_client(ip), ip)

    def test_parse_range(self):
        self.assertIsNone(srv.parse_range(None, 100))
        self.assertEqual(srv.parse_range("bytes=0-9", 100), (0, 9))
        self.assertEqual(srv.parse_range("bytes=90-", 100), (90, 99))
        self.assertEqual(srv.parse_range("bytes=-10", 100), (90, 99))
        self.assertEqual(srv.parse_range("bytes=50-500", 100), (50, 99))
        for bad in ("bytes=100-", "bytes=5-1", "bytes=-0", "items=0-1", "bytes=-", "bytes=0-1,4-5"):
            self.assertEqual(srv.parse_range(bad, 100), "invalid", bad)


class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.music = os.path.join(cls.dir, "music")
        os.makedirs(cls.music)
        fx.build_library(cls.music)
        cls.clock = Clock()
        cls.said = []
        cls.auth = srv.Auth(os.path.join(cls.dir, "state"), announce=cls.said.append, clock=cls.clock)
        cls.lib = srv.Library([cls.music])
        cls.lib.scan()
        cls.server = srv.Server(("127.0.0.1", 0), cls.lib, cls.auth)
        cls.port = cls.server.server_address[1]
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        status, body, _ = cls.call("POST", "/api/pair", {"pin": cls.auth.new_pin(), "device": "Test TV <script>"})
        assert status == 200, body
        cls.token = body["token"]
        cls.client_id = body["clientId"]

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        shutil.rmtree(cls.dir)

    @classmethod
    def call(cls, method, path, payload=None, token=None, headers=None, raw=False):
        conn = http.client.HTTPConnection("127.0.0.1", cls.port, timeout=5)
        h = dict(headers or {})
        body = None
        if payload is not None:
            body = json.dumps(payload).encode()
            h["Content-Type"] = "application/json"
        if token:
            h["Authorization"] = "Bearer " + token
        conn.request(method, path, body=body, headers=h)
        res = conn.getresponse()
        data = res.read()
        hdrs = {k.lower(): v for k, v in res.getheaders()}
        conn.close()
        if raw:
            return res.status, data, hdrs
        try:
            return res.status, json.loads(data.decode() or "null"), hdrs
        except ValueError:
            return res.status, data, hdrs

    def get(self, path, **kw):
        return self.call("GET", path, token=kw.pop("token", self.token), **kw)

    def assertShape(self, actual, name):
        expected = CONTRACT[name]
        for key, sample in expected.items():
            self.assertIn(key, actual, "%s.%s missing" % (name, key))
            value = actual[key]
            if sample is None or value is None:
                self.assertTrue(value is None or isinstance(value, str), "%s.%s" % (name, key))
            elif isinstance(sample, bool):
                self.assertIsInstance(value, bool, "%s.%s" % (name, key))
            elif isinstance(sample, (int, float)):
                self.assertIsInstance(value, (int, float), "%s.%s" % (name, key))
            else:
                self.assertIsInstance(value, type(sample), "%s.%s" % (name, key))

    def album(self, title):
        status, page, _ = self.get("/api/albums?limit=500")
        return next(a for a in page["items"] if a["title"] == title)

    # -- auth and pairing -------------------------------------------------
    def test_info_is_public_and_matches_contract(self):
        status, body, hdrs = self.call("GET", "/api/info")
        self.assertEqual(status, 200)
        self.assertShape(body, "info")
        self.assertFalse(body["paired"])
        self.assertEqual(hdrs["access-control-allow-origin"], "*")
        self.assertEqual(self.get("/api/info")[1]["paired"], True)

    def test_everything_else_needs_a_token(self):
        for path in ("/api/library", "/api/albums", "/api/tracks", "/api/search?q=a", "/api/shuffle"):
            status, body, _ = self.call("GET", path)
            self.assertEqual(status, 401, path)
            self.assertShape(body, "error")
            self.assertEqual(self.call("GET", path, token="not-a-token")[0], 401)
        self.assertEqual(self.call("POST", "/api/rescan", {})[0], 401)

    def test_playlists_only_hold_indexed_songs(self):
        song = self.lib.tracks[self.lib.track_order[0]]["path"]
        path = os.path.join(self.music, "Road Trip.m3u")
        with open(path, "w") as f:
            f.write("#EXTM3U\n%s\n/etc/passwd\nmissing.mp3\n" % os.path.relpath(song, self.lib.roots[0]))
        try:
            self.lib.scan()
            status, page, _ = self.get("/api/playlists")
            self.assertEqual((status, [(p["title"], p["trackCount"]) for p in page["items"]]), (200, [("Road Trip", 1)]))
            status, body, _ = self.get("/api/playlists/" + page["items"][0]["id"])
            self.assertEqual(len(body["tracks"]), 1)
            self.assertEqual(self.get("/api/playlists/nope")[0], 404)
        finally:
            os.remove(path)
            self.lib.scan()

    def test_lyrics_from_lrc_next_to_the_song(self):
        tid = self.lib.track_order[0]
        self.assertEqual(self.get("/api/tracks/%s/lyrics" % tid)[1], {"synced": False, "lines": []})
        path = os.path.splitext(self.lib.tracks[tid]["path"])[0] + ".lrc"
        with open(path, "w") as f:
            f.write("[ar:x]\n[00:12.50]second\n[00:01.00][01:00]first\n")
        try:
            body = self.get("/api/tracks/%s/lyrics" % tid)[1]
            self.assertTrue(body["synced"])
            self.assertEqual([(x["t"], x["text"]) for x in body["lines"]], [(1.0, "first"), (12.5, "second"), (60.0, "first")])
        finally:
            os.remove(path)
        self.assertEqual(srv.parse_lrc("just words\n"), {"synced": False, "lines": [{"t": 0, "text": "just words"}]})

    def test_bitchord_playlists_need_a_token_and_keep_only_video_ids(self):
        path = os.path.join(self.dir, "bc.json")
        with open(path, "w") as f:
            json.dump([{"id": "p", "title": "Mine", "secret": "x", "tracks": [
                {"videoId": "dQw4w9WgXcQ", "title": "A", "artist": "B", "durationText": "3:05"}, {"title": "unmatched"}]}], f)
        before = self.server.bitchord_file
        self.server.bitchord_file = path
        try:
            self.assertEqual(self.call("GET", "/api/bitchord")[0], 401)
            status, body, _ = self.get("/api/bitchord")
            self.assertEqual((status, body["playlists"][0]["title"], [(t["id"], t["duration"]) for t in body["playlists"][0]["tracks"]]),
                             (200, "Mine", [("dQw4w9WgXcQ", 185)]))
            self.assertNotIn("secret", json.dumps(body))
        finally:
            self.server.bitchord_file = before

    def test_pairing_name_is_sanitised(self):
        self.assertEqual(self.auth.clients[self.client_id]["name"], "Test TV script")

    def test_wrong_pin_is_refused(self):
        self.auth.new_pin()
        wrong = "%06d" % ((int(self.auth.pin) + 1) % 1000000)
        status, body, _ = self.call("POST", "/api/pair", {"pin": wrong})
        self.assertEqual(status, 403)
        self.assertEqual(body["error"], "pairing_wrong")
        self.auth.failures = 0

    def test_bad_bodies(self):
        self.assertEqual(self.call("POST", "/api/pair", raw=True, headers={"Content-Length": "99999"})[0], 400)
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("POST", "/api/pair", body=b"[1,2]", headers={"Content-Type": "application/json"})
        self.assertEqual(conn.getresponse().status, 400)
        conn.close()

    def test_negative_length_and_non_json_bodies_are_refused(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        conn.request("POST", "/api/pair", body=b"", headers={"Content-Length": "-1"})
        self.assertEqual(conn.getresponse().status, 400)
        conn.close()
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        # What a web page can send cross-site without a preflight.
        conn.request("POST", "/api/pair", body=b'{"pin":"123456"}', headers={"Content-Type": "text/plain"})
        self.assertEqual(conn.getresponse().status, 400)
        conn.close()

    def test_web_page_origins_and_rebound_hosts_are_refused(self):
        for headers in ({"Origin": "http://evil.example"}, {"Origin": "https://192.168.1.9"},
                        {"Host": "rebind.evil.example:8765"}):
            status = self.call("GET", "/api/info", raw=True, headers=headers)[0]
            self.assertEqual(status, 403, headers)
        for headers in ({"Origin": "null"}, {"Origin": "file://"}, {"Host": "192.168.1.20:8765"},
                        {"Host": "studio.local:8765"}, {"Origin": "http://localhost:8000"}):
            status = self.call("GET", "/api/info", raw=True, headers=headers)[0]
            self.assertEqual(status, 200, headers)

    def test_cors_preflight(self):
        status, _, hdrs = self.call("OPTIONS", "/api/library", raw=True)
        self.assertEqual(status, 204)
        self.assertIn("Authorization", hdrs["access-control-allow-headers"])

    # -- browsing ----------------------------------------------------------
    def test_library_albums_artists_tracks_match_contract(self):
        status, lib, _ = self.get("/api/library")
        self.assertShape(lib, "library")
        self.assertEqual((lib["tracks"], lib["albums"]), (5, 3))
        status, page, _ = self.get("/api/albums?sort=recent&limit=2")
        self.assertShape(page, "page")
        self.assertEqual(len(page["items"]), 2)
        self.assertEqual(page["total"], 3)
        for a in page["items"]:
            self.assertShape(a, "album")
        status, page2, _ = self.get("/api/albums?sort=recent&offset=2&limit=2")
        self.assertEqual(len(page2["items"]), 1)
        status, artists, _ = self.get("/api/artists")
        for r in artists["items"]:
            self.assertShape(r, "artist")
        status, tracks, _ = self.get("/api/tracks?limit=500")
        for t in tracks["items"]:
            self.assertShape(t, "track")
            self.assertNotIn("path", t)
            self.assertNotIn(self.music, json.dumps(t))

    def test_album_and_artist_detail(self):
        a = self.album("Tidelines")
        status, detail, _ = self.get("/api/albums/" + a["id"])
        self.assertEqual([t["title"] for t in detail["tracks"]], ["First Light", "Undertow", "Low Tide"])
        self.assertEqual([t["mime"] for t in detail["tracks"]], ["audio/mpeg", "audio/mpeg", "audio/mp4"])
        status, artist, _ = self.get("/api/artists/" + a["artistId"])
        self.assertShape(artist, "artist")
        self.assertEqual(len(artist["tracks"]), 3)
        self.assertEqual(self.get("/api/albums/nope")[0], 404)

    def test_search_and_shuffle(self):
        status, res, _ = self.get("/api/search?q=low%20tide")
        self.assertShape(res, "search")
        self.assertEqual([t["title"] for t in res["tracks"]], ["Low Tide"])
        status, res, _ = self.get("/api/shuffle?limit=3")
        self.assertEqual(len(res["items"]), 3)
        self.assertEqual(len({t["id"] for t in res["items"]}), 3)

    # -- playback source and media ------------------------------------------
    def source_for(self, title):
        status, tracks, _ = self.get("/api/tracks?limit=500")
        track = next(t for t in tracks["items"] if t["title"] == title)
        status, src, _ = self.get("/api/tracks/%s/source" % track["id"])
        self.assertEqual(status, 200)
        self.assertShape(src, "source")
        return track, src

    def file_bytes(self, *parts):
        with open(os.path.join(self.music, *parts), "rb") as f:
            return f.read()

    def test_stream_full_file_needs_no_token_but_a_signature(self):
        track, src = self.source_for("First Light")
        self.assertTrue(src["url"].startswith("/media/stream/"))
        status, data, hdrs = self.call("GET", src["url"], raw=True)
        self.assertEqual(status, 200)
        self.assertEqual(data, self.file_bytes("The Harbour", "Tidelines", "01 First Light.mp3"))
        self.assertEqual(hdrs["content-type"], "audio/mpeg")
        self.assertEqual(hdrs["accept-ranges"], "bytes")

    def test_stream_ranges_for_seeking(self):
        track, src = self.source_for("field recording")
        whole = self.file_bytes("Loose", "07 - field recording.wav")
        status, data, hdrs = self.call("GET", src["url"], raw=True, headers={"Range": "bytes=100-199"})
        self.assertEqual(status, 206)
        self.assertEqual(data, whole[100:200])
        self.assertEqual(hdrs["content-range"], "bytes 100-199/%d" % len(whole))
        status, data, _ = self.call("GET", src["url"], raw=True, headers={"Range": "bytes=-16"})
        self.assertEqual(data, whole[-16:])
        status, _, hdrs = self.call("GET", src["url"], raw=True, headers={"Range": "bytes=%d-" % (len(whole) + 5)})
        self.assertEqual(status, 416)
        status, data, hdrs = self.call("HEAD", src["url"], raw=True)
        self.assertEqual((status, data, int(hdrs["content-length"])), (200, b"", len(whole)))

    def test_tampered_expired_and_revoked_links_fail(self):
        track, src = self.source_for("Undertow")
        self.assertEqual(self.call("GET", src["url"][:-1] + ("0" if src["url"][-1] != "0" else "1"), raw=True)[0], 403)
        other = self.source_for("Low Tide")[1]
        swapped = src["url"].split("?")[0] + "?" + other["url"].split("?")[1]
        self.assertEqual(self.call("GET", swapped, raw=True)[0], 403, "signature from another track")
        self.clock.t += srv.STREAM_URL_LIFETIME + 1
        try:
            self.assertEqual(self.call("GET", src["url"], raw=True)[0], 403)
        finally:
            self.clock.t -= srv.STREAM_URL_LIFETIME + 1
        self.assertEqual(self.call("GET", src["url"], raw=True)[0], 200)

    def test_paths_are_never_accepted(self):
        for path in ("/media/stream/../../../etc/passwd", "/media/stream/%2e%2e%2fetc%2fpasswd?e=9999999999&c=x&s=y",
                     "/media/file/etc/passwd", "/api/tracks/..%2F..%2Fetc%2Fpasswd/source", "/../../etc/passwd"):
            status, data, _ = self.call("GET", path, token=self.token, raw=True)
            self.assertIn(status, (401, 403, 404), path)
            self.assertNotIn(b"root:", data)

    def test_artwork_embedded_and_folder(self):
        tide = self.album("Tidelines")
        status, data, hdrs = self.call("GET", tide["artUrl"], raw=True)
        self.assertEqual((status, data, hdrs["content-type"]), (200, fx.JPEG, "image/jpeg"))
        glass = self.album("Glass Rooms")
        status, data, hdrs = self.call("GET", glass["artUrl"], raw=True)
        self.assertEqual((status, data, hdrs["content-type"]), (200, fx.PNG, "image/png"))
        self.assertIsNone(self.album("Loose")["artUrl"])
        stream_sig = self.source_for("First Light")[1]["url"].split("?")[1]
        self.assertEqual(self.call("GET", "/media/art/%s?%s" % (tide["id"], stream_sig), raw=True)[0], 403)

    def test_unpair_revokes_token_and_links(self):
        status, body, _ = self.call("POST", "/api/pair", {"pin": self.auth.pin or self.auth.new_pin(), "device": "Second"})
        self.assertEqual(status, 200)
        token = body["token"]
        status, tracks, _ = self.get("/api/tracks", token=token)
        src = self.get("/api/tracks/%s/source" % tracks["items"][0]["id"], token=token)[1]
        self.assertEqual(self.call("GET", src["url"], raw=True)[0], 200)
        self.assertEqual(self.call("POST", "/api/unpair", {}, token=token)[0], 200)
        self.assertEqual(self.get("/api/library", token=token)[0], 401)
        self.assertEqual(self.call("GET", src["url"], raw=True)[0], 403)


if __name__ == "__main__":
    unittest.main()
