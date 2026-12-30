#!/usr/bin/env python3
"""BitChord TV companion: serves a local music library to the BitChord Samsung TV app.

Python 3.7+ standard library only. Run it on a computer on the same private
network as the TV:

    python3 bitchord_tv_server.py --music ~/Music

Security model
--------------
* Only clients with private, loopback or link-local addresses are answered.
* A TV must pair with the six-digit PIN printed in this terminal. The PIN is
  single-use, expires after ten minutes and is replaced after five wrong tries.
* Pairing returns a random bearer token. Only its SHA-256 hash is stored.
* Files are never addressed by path. Every track and artwork has an opaque ID
  from the scanned index, and its file must resolve inside a configured music
  folder (symlinks that leave the folder are skipped). Audio and artwork URLs
  carry an HMAC signature bound to the paired client and an expiry time,
  because the TV's <audio> and <img> elements cannot send headers.
* Revoking a client (--revoke) invalidates its token and all its signed URLs.
"""

import argparse
import hashlib
import hmac
import ipaddress
import json
import os
import random
import re
import secrets
import socket
import struct
import sys
import threading
import time
import unicodedata
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlsplit

VERSION = "1.0.0"
API_VERSION = 1
DEFAULT_PORT = 8765
AUDIO_TYPES = {
    ".mp3": "audio/mpeg",
    ".m4a": "audio/mp4",
    ".aac": "audio/aac",
    ".flac": "audio/flac",
    ".wav": "audio/wav",
    ".ogg": "audio/ogg",
    ".oga": "audio/ogg",
    ".opus": "audio/ogg; codecs=opus",
}
FOLDER_ART = ("cover", "folder", "front", "album", "artwork")
IMAGE_TYPES = {".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".webp": "image/webp"}
PIN_LIFETIME = 600
PIN_MAX_FAILURES = 5
PIN_COOLDOWN = 30
# After this many lockouts in one run no new PIN is offered until a restart,
# so a guesser on the network cannot keep pairing open forever.
PIN_MAX_LOCKOUTS = 3
STREAM_URL_LIFETIME = 6 * 3600
ART_URL_LIFETIME = 7 * 24 * 3600
MAX_BODY = 4096
MAX_PAGE = 500
MAX_ART_BYTES = 16 * 1024 * 1024


# --------------------------------------------------------------------------
# Tag reading
# --------------------------------------------------------------------------

def _syncsafe(b):
    return (b[0] << 21) | (b[1] << 14) | (b[2] << 7) | b[3]


def _decode_text(data):
    if not data:
        return ""
    enc, body = data[0], data[1:]
    try:
        if enc == 0:
            text = body.decode("latin-1")
        elif enc == 1:
            text = body.decode("utf-16")
        elif enc == 2:
            text = body.decode("utf-16-be")
        else:
            text = body.decode("utf-8")
    except UnicodeDecodeError:
        text = body.decode("latin-1", "replace")
    # ID3v2.4 separates multiple values with NUL; keep the first.
    return text.split("\x00")[0].strip()


def _split_terminated(data, enc):
    """Split an ID3 string terminated by NUL (or NUL NUL for UTF-16)."""
    if enc in (1, 2):
        i = 0
        while i + 1 < len(data):
            if data[i] == 0 and data[i + 1] == 0:
                return data[:i], data[i + 2:]
            i += 2
        return data, b""
    i = data.find(b"\x00")
    if i < 0:
        return data, b""
    return data[:i], data[i + 1:]


def _number(value):
    m = re.match(r"\s*(\d+)", value or "")
    return int(m.group(1)) if m else 0


def _year(value):
    m = re.search(r"(\d{4})", value or "")
    return int(m.group(1)) if m else 0


ID3_FIELDS = {
    "TIT2": "title", "TT2": "title",
    "TPE1": "artist", "TP1": "artist",
    "TALB": "album", "TAL": "album",
    "TPE2": "albumArtist", "TP2": "albumArtist",
    "TRCK": "track", "TRK": "track",
    "TPOS": "disc", "TPA": "disc",
    "TYER": "year", "TDRC": "year", "TYE": "year",
    "TCON": "genre", "TCO": "genre",
}


def read_id3(f):
    """Return (tags, art_location, audio_start). art_location is (offset, length, mime)."""
    tags, art = {}, None
    f.seek(0)
    header = f.read(10)
    if len(header) < 10 or header[:3] != b"ID3":
        return tags, art, 0
    major, flags = header[3], header[5]
    size = _syncsafe(header[6:10])
    audio_start = 10 + size + (10 if flags & 0x10 else 0)
    body = f.read(size)
    if major < 4 and flags & 0x80:
        body = body.replace(b"\xff\x00", b"\xff")  # whole-tag unsynchronisation
    pos = 0
    if flags & 0x40 and major >= 3 and len(body) >= 4:  # extended header
        ext = _syncsafe(body[:4]) if major == 4 else struct.unpack(">I", body[:4])[0] + 4
        pos = ext
    id_len, hdr_len = (3, 6) if major == 2 else (4, 10)
    while pos + hdr_len <= len(body):
        frame_id = body[pos:pos + id_len]
        if not frame_id.strip(b"\x00") or not re.match(rb"^[A-Z0-9]+$", frame_id):
            break
        if major == 2:
            fsize = int.from_bytes(body[pos + 3:pos + 6], "big")
        elif major == 4:
            fsize = _syncsafe(body[pos + 4:pos + 8])
        else:
            fsize = struct.unpack(">I", body[pos + 4:pos + 8])[0]
        data_start = pos + hdr_len
        data = body[data_start:data_start + fsize]
        pos = data_start + fsize
        if fsize <= 0:
            continue
        name = frame_id.decode("latin-1")
        key = ID3_FIELDS.get(name)
        if key and key not in tags:
            tags[key] = _decode_text(data)
        elif name in ("APIC", "PIC") and art is None and len(data) > 4:
            enc = data[0]
            if name == "APIC":
                mime, rest = _split_terminated(data[1:], 0)
                mime = mime.decode("latin-1", "replace") or "image/jpeg"
            else:
                fmt = data[1:4].upper()
                mime = "image/png" if fmt == b"PNG" else "image/jpeg"
                rest = data[4:]
            rest = rest[1:]  # picture type
            _, picture = _split_terminated(rest, enc)
            if picture and (major == 4 or not flags & 0x80):
                offset = 10 + data_start + (len(data) - len(picture))
                art = (offset, len(picture), mime if mime.startswith("image/") else "image/jpeg")
    return tags, art, audio_start


def read_id3v1(f, size):
    if size < 128:
        return {}
    f.seek(size - 128)
    block = f.read(128)
    if block[:3] != b"TAG":
        return {}

    def field(a, b):
        return block[a:b].split(b"\x00")[0].decode("latin-1").strip()

    tags = {"title": field(3, 33), "artist": field(33, 63), "album": field(63, 93), "year": field(93, 97)}
    if block[125] == 0 and block[126]:
        tags["track"] = str(block[126])
    return {k: v for k, v in tags.items() if v}


_MP3_BITRATES = {
    (1, 1): [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448],
    (1, 2): [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384],
    (1, 3): [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320],
    (2, 1): [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256],
    (2, 2): [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160],
}
_MP3_RATES = {3: [44100, 48000, 32000], 2: [22050, 24000, 16000], 0: [11025, 12000, 8000]}


def mp3_duration(f, start, size):
    f.seek(start)
    buf = f.read(65536)
    for i in range(len(buf) - 4):
        if buf[i] != 0xFF or (buf[i + 1] & 0xE0) != 0xE0:
            continue
        b1, b2, b3 = buf[i + 1], buf[i + 2], buf[i + 3]
        version_bits, layer_bits = (b1 >> 3) & 3, (b1 >> 1) & 3
        br_index, sr_index = b2 >> 4, (b2 >> 2) & 3
        if version_bits == 1 or layer_bits == 0 or br_index in (0, 15) or sr_index == 3:
            continue
        mpeg = 1 if version_bits == 3 else 2
        layer = 4 - layer_bits
        bitrate = _MP3_BITRATES[(mpeg, layer) if mpeg == 1 else (2, 1 if layer == 1 else 2)][br_index] * 1000
        rate = _MP3_RATES[version_bits][sr_index]
        samples = 384 if layer == 1 else (1152 if mpeg == 1 or layer == 2 else 576)
        mono = (b3 >> 6) == 3
        side = (17 if mono else 32) if mpeg == 1 else (9 if mono else 17)
        xing = buf[i + 4 + side:i + 4 + side + 12]
        if xing[:4] in (b"Xing", b"Info") and struct.unpack(">I", xing[4:8])[0] & 1:
            frames = struct.unpack(">I", xing[8:12])[0]
            return frames * samples / rate
        vbri = buf[i + 36:i + 54]
        if vbri[:4] == b"VBRI":
            frames = struct.unpack(">I", vbri[14:18])[0]
            return frames * samples / rate
        return max(0, size - start - i) * 8 / bitrate if bitrate else 0
    return 0


def read_flac(f):
    tags, art, duration = {}, None, 0
    f.seek(0)
    head = f.read(4)
    if head[:3] == b"ID3":
        _, _, start = read_id3(f)
        f.seek(start)
        head = f.read(4)
    if head != b"fLaC":
        return tags, art, duration
    while True:
        bh = f.read(4)
        if len(bh) < 4:
            break
        last, btype, blen = bh[0] & 0x80, bh[0] & 0x7F, int.from_bytes(bh[1:4], "big")
        block_start = f.tell()
        if btype == 0 and blen >= 18:
            info = f.read(18)
            rate = (info[10] << 12) | (info[11] << 4) | (info[12] >> 4)
            total = ((info[13] & 0x0F) << 32) | struct.unpack(">I", info[14:18])[0]
            duration = total / rate if rate else 0
        elif btype == 4:
            tags.update(_vorbis_comments(f.read(blen)))
        elif btype == 6 and art is None:
            data = f.read(min(blen, 8192))
            try:
                p = 4
                mlen = struct.unpack(">I", data[p:p + 4])[0]
                mime = data[p + 4:p + 4 + mlen].decode("latin-1")
                p += 4 + mlen
                dlen = struct.unpack(">I", data[p:p + 4])[0]
                p += 4 + dlen + 16
                plen = struct.unpack(">I", data[p:p + 4])[0]
                art = (block_start + p + 4, plen, mime or "image/jpeg")
            except (struct.error, IndexError):
                pass
        f.seek(block_start + blen)
        if last:
            break
    return tags, art, duration


VORBIS_FIELDS = {
    "title": "title", "artist": "artist", "album": "album", "albumartist": "albumArtist",
    "album artist": "albumArtist", "tracknumber": "track", "discnumber": "disc",
    "date": "year", "year": "year", "genre": "genre",
}


def _vorbis_comments(data):
    tags = {}
    try:
        vlen = struct.unpack("<I", data[:4])[0]
        p = 4 + vlen
        count = struct.unpack("<I", data[p:p + 4])[0]
        p += 4
        for _ in range(count):
            clen = struct.unpack("<I", data[p:p + 4])[0]
            entry = data[p + 4:p + 4 + clen].decode("utf-8", "replace")
            p += 4 + clen
            if "=" in entry:
                k, v = entry.split("=", 1)
                key = VORBIS_FIELDS.get(k.lower())
                if key and key not in tags:
                    tags[key] = v.strip()
    except (struct.error, IndexError):
        pass
    return tags


def read_ogg(f, size):
    """Vorbis/Opus comments from the first pages, and duration from the last granule."""
    tags, duration = {}, 0
    f.seek(0)
    head = f.read(min(size, 262144))
    rate, pre_skip = 0, 0
    i = head.find(b"\x01vorbis")
    if i >= 0 and len(head) >= i + 16:
        rate = struct.unpack("<I", head[i + 12:i + 16])[0]
    i = head.find(b"OpusHead")
    if i >= 0 and len(head) >= i + 12:
        rate, pre_skip = 48000, struct.unpack("<H", head[i + 10:i + 12])[0]
    for marker in (b"\x03vorbis", b"OpusTags"):
        i = head.find(marker)
        if i >= 0:
            tags = _vorbis_comments(head[i + len(marker):])
            break
    tail_len = min(size, 65536)
    f.seek(size - tail_len)
    tail = f.read(tail_len)
    j = tail.rfind(b"OggS")
    if j >= 0 and rate and len(tail) >= j + 14:
        granule = struct.unpack("<q", tail[j + 6:j + 14])[0]
        if granule > 0:
            duration = max(0, granule - pre_skip) / rate
    return tags, duration


def _mp4_atoms(f, start, end):
    pos = start
    while pos + 8 <= end:
        f.seek(pos)
        head = f.read(8)
        if len(head) < 8:
            return
        size, kind = struct.unpack(">I4s", head)
        hdr = 8
        if size == 1:
            size = struct.unpack(">Q", f.read(8))[0]
            hdr = 16
        elif size == 0:
            size = end - pos
        if size < hdr:
            return
        yield kind, pos + hdr, pos + size
        pos += size


MP4_FIELDS = {
    b"\xa9nam": "title", b"\xa9ART": "artist", b"\xa9alb": "album", b"aART": "albumArtist",
    b"\xa9day": "year", b"\xa9gen": "genre",
}


def read_mp4(f, size):
    tags, art, duration = {}, None, 0

    def walk(start, end, path):
        nonlocal art, duration
        for kind, body, stop in _mp4_atoms(f, start, end):
            if kind in (b"moov", b"udta", b"ilst", b"trak", b"mdia"):
                walk(body, stop, path + [kind])
            elif kind == b"meta":
                walk(body + 4, stop, path + [kind])
            elif kind == b"mvhd":
                f.seek(body)
                vh = f.read(32)
                if vh[0] == 1:
                    scale, length = struct.unpack(">IQ", vh[20:32])
                else:
                    scale, length = struct.unpack(">II", vh[12:20])
                duration = length / scale if scale else 0
            elif path and path[-1] == b"ilst":
                for dkind, dbody, dstop in _mp4_atoms(f, body, stop):
                    if dkind != b"data":
                        continue
                    payload_start = dbody + 8
                    length = dstop - payload_start
                    if kind == b"covr":
                        if art is None and length > 0:
                            f.seek(dbody)
                            dtype = struct.unpack(">I", f.read(4))[0] & 0xFFFFFF
                            art = (payload_start, length, "image/png" if dtype == 14 else "image/jpeg")
                    elif kind in (b"trkn", b"disk"):
                        f.seek(payload_start)
                        raw = f.read(min(length, 8))
                        if len(raw) >= 4:
                            tags["track" if kind == b"trkn" else "disc"] = str(struct.unpack(">H", raw[2:4])[0])
                    elif kind in MP4_FIELDS:
                        f.seek(payload_start)
                        tags.setdefault(MP4_FIELDS[kind], f.read(min(length, 4096)).decode("utf-8", "replace").strip())
                    break

    walk(0, size, [])
    return tags, art, duration


def read_wav(f, size):
    f.seek(0)
    head = f.read(12)
    if head[:4] != b"RIFF" or head[8:12] != b"WAVE":
        return 0
    byte_rate, pos = 0, 12
    while pos + 8 <= size:
        f.seek(pos)
        ck, clen = struct.unpack("<4sI", f.read(8))
        if ck == b"fmt ":
            fmt = f.read(16)
            byte_rate = struct.unpack("<I", fmt[8:12])[0]
        elif ck == b"data":
            return clen / byte_rate if byte_rate else 0
        pos += 8 + clen + (clen & 1)
    return 0


def read_metadata(path):
    """Return dict with tags, duration and embedded art location for an audio file."""
    ext = os.path.splitext(path)[1].lower()
    size = os.path.getsize(path)
    tags, art, duration = {}, None, 0
    with open(path, "rb") as f:
        try:
            if ext == ".mp3":
                tags, art, start = read_id3(f)
                if not tags:
                    tags = read_id3v1(f, size)
                duration = mp3_duration(f, start, size)
            elif ext == ".flac":
                tags, art, duration = read_flac(f)
            elif ext == ".m4a":
                tags, art, duration = read_mp4(f, size)
            elif ext == ".aac":
                tags, art, _ = read_id3(f)
            elif ext in (".ogg", ".oga", ".opus"):
                tags, duration = read_ogg(f, size)
            elif ext == ".wav":
                duration = read_wav(f, size)
        except (OSError, struct.error, ValueError, IndexError):
            pass
    return {"tags": tags, "art": art, "duration": duration, "size": size}


# --------------------------------------------------------------------------
# Library
# --------------------------------------------------------------------------

def _hid(prefix, *parts):
    h = hashlib.sha256("\x1f".join(parts).encode("utf-8", "surrogateescape")).hexdigest()
    return prefix + h[:20]


def _fold(text):
    text = unicodedata.normalize("NFKD", text or "")
    return "".join(c for c in text if not unicodedata.combining(c)).casefold()


def _sort_key(text):
    t = _fold(text).strip()
    for article in ("the ", "a ", "an "):
        if t.startswith(article):
            t = t[len(article):]
            break
    return t


def inside(root, path):
    """True when the real path of `path` is inside the real path of `root`."""
    try:
        root_real = os.path.realpath(root)
        real = os.path.realpath(path)
        return os.path.commonpath([root_real, real]) == root_real
    except ValueError:
        return False


def _read_text(path, limit=512 * 1024):
    try:
        with open(path, "rb") as f:
            data = f.read(limit)
    except OSError:
        return ""
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("latin-1")


def bitchord_playlists(path):
    """Playlists made or imported in BitChord on this computer: titles and video ids only."""
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return []
    out = []
    for p in data if isinstance(data, list) else []:
        if not isinstance(p, dict):
            continue
        tracks = []
        for t in p.get("tracks") or []:
            video = t.get("videoId") if isinstance(t, dict) else None
            if not isinstance(video, str) or not re.match(r"^[\w-]{6,20}$", video):
                continue
            length = 0
            for part in str(t.get("durationText") or "").split(":"):
                length = length * 60 + (int(part) if part.isdigit() else 0)
            tracks.append({"id": video, "title": str(t.get("title") or ""), "artist": str(t.get("artist") or ""),
                           "album": "", "artUrl": t.get("thumbnailUrl"), "duration": length, "format": ""})
        if tracks:
            out.append({"id": str(p.get("id") or len(out)), "title": str(p.get("title") or "Playlist"), "tracks": tracks})
    return out


def bitchord_extras(path):
    """Pins, track sorting and custom covers, as BitChord for Mac wrote them for the TV.
    Keys that are not there are left out, so the TV keeps its copy."""
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    if not isinstance(data, dict):
        return {}
    out = {}
    if isinstance(data.get("pins"), list):
        out["pins"] = [x for x in data["pins"] if isinstance(x, str)]
    if isinstance(data.get("homePins"), list):
        out["homePins"] = [x for x in data["homePins"] if isinstance(x, dict) and isinstance(x.get("id"), str)]
    for key, ok in (("sorts", r"^[a-z]{1,12}$"), ("covers", r"^[A-Za-z0-9+/]+=*$")):
        if isinstance(data.get(key), dict):
            out[key] = {k: v for k, v in data[key].items() if isinstance(v, str) and re.match(ok, v)}
    return out


def parse_lrc(text):
    """{synced, lines:[{t, text}]}. Files without timestamps come back as plain lines."""
    timed, plain = [], []
    for line in text.splitlines():
        stamps = []
        rest = line.strip()
        while True:
            m = re.match(r"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]", rest)
            if not m:
                break
            stamps.append(int(m.group(1)) * 60 + float(m.group(2).replace(":", ".")))
            rest = rest[m.end():]
        rest = re.sub(r"<\d{1,3}:[\d.:]+>", "", rest).strip()
        if stamps:
            timed.extend({"t": round(s, 2), "text": rest} for s in stamps)
        elif rest and not re.match(r"\[[a-z#]+:.*\]$", rest, re.I):
            plain.append({"t": 0, "text": rest})
    if timed:
        return {"synced": True, "lines": sorted(timed, key=lambda x: x["t"])}
    return {"synced": False, "lines": plain}


class Library:
    def __init__(self, roots):
        self.roots = [os.path.realpath(os.path.expanduser(r)) for r in roots]
        self.lock = threading.Lock()
        self.tracks, self.albums, self.artists = {}, {}, {}
        self.playlists = {}
        self.track_order, self.album_order, self.artist_order = [], [], []
        self.scanning = False
        self.scanned_at = 0
        self._meta_cache = {}

    def scan(self):
        with self.lock:
            if self.scanning:
                return False
            self.scanning = True
        try:
            tracks = {}
            for root in self.roots:
                if not os.path.isdir(root):
                    continue
                for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
                    dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
                    for name in sorted(filenames):
                        if name.startswith("."):
                            continue
                        ext = os.path.splitext(name)[1].lower()
                        if ext not in AUDIO_TYPES:
                            continue
                        path = os.path.join(dirpath, name)
                        if not inside(root, path) or not os.path.isfile(path):
                            continue
                        track = self._track(root, path, ext)
                        if track:
                            tracks[track["id"]] = track
            self._build(tracks)
            self.playlists = self._playlists(tracks)
            return True
        finally:
            with self.lock:
                self.scanning = False

    def _track(self, root, path, ext):
        try:
            st = os.stat(path)
        except OSError:
            return None
        cache_key = (path, st.st_size, st.st_mtime)
        meta = self._meta_cache.get(cache_key)
        if meta is None:
            meta = read_metadata(path)
            self._meta_cache[cache_key] = meta
        tags = meta["tags"]
        rel = os.path.relpath(path, root)
        parts = rel.split(os.sep)
        stem = os.path.splitext(parts[-1])[0]
        folder_album = parts[-2] if len(parts) >= 2 else ""
        folder_artist = parts[-3] if len(parts) >= 3 else ""
        title = tags.get("title") or re.sub(r"^\d{1,3}[\s.\-_]+", "", stem) or stem
        artist = tags.get("artist") or tags.get("albumArtist") or folder_artist or "Unknown Artist"
        album_artist = tags.get("albumArtist") or artist
        album = tags.get("album") or folder_album or "Unknown Album"
        track_no = _number(tags.get("track")) or _number(stem)
        return {
            "id": _hid("t", path),
            "path": path,
            "root": root,
            "mime": AUDIO_TYPES[ext],
            "format": ext[1:].upper(),
            "size": meta["size"],
            "mtime": st.st_mtime,
            "title": title,
            "artist": artist,
            "albumArtist": album_artist,
            "album": album,
            "albumId": _hid("a", _fold(album_artist), _fold(album)),
            "artistId": _hid("r", _fold(album_artist)),
            "trackNumber": track_no,
            "discNumber": _number(tags.get("disc")) or 1,
            "year": _year(tags.get("year")),
            "genre": tags.get("genre", ""),
            "duration": round(meta["duration"] or 0, 2),
            "art": meta["art"],
        }

    def _playlists(self, tracks):
        """.m3u / .m3u8 files in the music folders; only songs already indexed."""
        by_path = {os.path.realpath(t["path"]): i for i, t in tracks.items()}
        found = {}
        for root in self.roots:
            for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
                dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
                for name in sorted(filenames):
                    stem, ext = os.path.splitext(name)
                    path = os.path.join(dirpath, name)
                    if name.startswith(".") or ext.lower() not in (".m3u", ".m3u8") or not inside(root, path):
                        continue
                    ids = []
                    for line in _read_text(path).splitlines():
                        line = line.strip()
                        if not line or line.startswith("#"):
                            continue
                        entry = os.path.realpath(os.path.join(dirpath, line.replace("\\", os.sep)))
                        if entry in by_path:
                            ids.append(by_path[entry])
                    if ids:
                        pid = _hid("p", path)
                        found[pid] = {"id": pid, "title": stem, "trackIds": ids}
        return found

    def lyrics(self, track_id):
        """The .lrc file next to a song, as timed lines."""
        track = self.tracks.get(track_id)
        if not track:
            return None
        path = os.path.splitext(track["path"])[0] + ".lrc"
        if not any(inside(r, path) for r in self.roots) or not os.path.isfile(path):
            return {"synced": False, "lines": []}
        return parse_lrc(_read_text(path))

    def _build(self, tracks):
        albums, artists = {}, {}
        for t in tracks.values():
            a = albums.get(t["albumId"])
            if a is None:
                a = albums[t["albumId"]] = {
                    "id": t["albumId"], "title": t["album"], "artist": t["albumArtist"],
                    "artistId": t["artistId"], "year": t["year"], "trackIds": [], "added": 0,
                    "art": None, "duration": 0,
                }
            a["trackIds"].append(t["id"])
            a["added"] = max(a["added"], t["mtime"])
            a["year"] = a["year"] or t["year"]
            a["duration"] += t["duration"]
            if a["art"] is None:
                a["art"] = self._art_for(t)
            r = artists.get(t["artistId"])
            if r is None:
                r = artists[t["artistId"]] = {"id": t["artistId"], "name": t["albumArtist"], "albumIds": set(), "trackIds": []}
            r["albumIds"].add(t["albumId"])
            r["trackIds"].append(t["id"])
        for a in albums.values():
            a["trackIds"].sort(key=lambda i: (tracks[i]["discNumber"], tracks[i]["trackNumber"], _sort_key(tracks[i]["title"])))
        order = sorted(tracks, key=lambda i: (_sort_key(tracks[i]["title"]), _sort_key(tracks[i]["artist"])))
        with self.lock:
            self.tracks, self.albums, self.artists = tracks, albums, artists
            self.track_order = order
            self.album_order = sorted(albums, key=lambda i: (_sort_key(albums[i]["title"]), _sort_key(albums[i]["artist"])))
            self.artist_order = sorted(artists, key=lambda i: _sort_key(artists[i]["name"]))
            self.scanned_at = time.time()

    @staticmethod
    def _art_for(track):
        if track["art"]:
            return ("embedded", track["path"], track["art"])
        folder = os.path.dirname(track["path"])
        try:
            names = os.listdir(folder)
        except OSError:
            return None
        for name in sorted(names):
            stem, ext = os.path.splitext(name)
            if stem.lower() in FOLDER_ART and ext.lower() in IMAGE_TYPES:
                path = os.path.join(folder, name)
                if inside(track["root"], path) and os.path.isfile(path):
                    return ("file", path, IMAGE_TYPES[ext.lower()])
        return None

    def read_art(self, album_id):
        album = self.albums.get(album_id)
        if not album or not album["art"]:
            return None
        kind, path, info = album["art"]
        if not any(inside(r, path) for r in self.roots):
            return None
        try:
            if kind == "embedded":
                offset, length, mime = info
                if length > MAX_ART_BYTES:
                    return None
                with open(path, "rb") as f:
                    f.seek(offset)
                    return f.read(length), mime
            if os.path.getsize(path) > MAX_ART_BYTES:
                return None
            with open(path, "rb") as f:
                return f.read(), info
        except OSError:
            return None

    def search(self, query, limit=30):
        terms = [t for t in _fold(query).split() if t]
        if not terms:
            return [], [], []

        def hit(*fields):
            hay = " ".join(_fold(x) for x in fields)
            return all(t in hay for t in terms)

        def rank(text):
            f = _fold(text)
            q = " ".join(terms)
            return (0 if f == q else 1 if f.startswith(q) else 2, _sort_key(text))

        tracks = [i for i in self.track_order if hit(self.tracks[i]["title"], self.tracks[i]["artist"], self.tracks[i]["album"])]
        albums = [i for i in self.album_order if hit(self.albums[i]["title"], self.albums[i]["artist"])]
        artists = [i for i in self.artist_order if hit(self.artists[i]["name"])]
        tracks.sort(key=lambda i: rank(self.tracks[i]["title"]))
        albums.sort(key=lambda i: rank(self.albums[i]["title"]))
        artists.sort(key=lambda i: rank(self.artists[i]["name"]))
        return tracks[:limit], albums[:limit], artists[:limit]


# --------------------------------------------------------------------------
# Pairing and signed URLs
# --------------------------------------------------------------------------

class Auth:
    def __init__(self, state_dir, announce=print, clock=time.time):
        self.state_dir = state_dir
        self.announce = announce
        self.clock = clock
        self.lock = threading.Lock()
        os.makedirs(state_dir, mode=0o700, exist_ok=True)
        self.secret = self._load_secret()
        self.clients_path = os.path.join(state_dir, "clients.json")
        self.clients = self._load_clients()
        self.pin = None
        self.pin_expires = 0
        self.failures = 0
        self.locked_until = 0
        self.lockouts = 0

    def _load_secret(self):
        path = os.path.join(self.state_dir, "secret.key")
        if os.path.exists(path):
            with open(path, "rb") as f:
                data = f.read()
            if len(data) >= 32:
                return data
        data = secrets.token_bytes(32)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        return data

    def _load_clients(self):
        try:
            with open(self.clients_path) as f:
                data = json.load(f)
            return data if isinstance(data, dict) else {}
        except (OSError, ValueError):
            return {}

    def _save_clients(self):
        tmp = self.clients_path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(self.clients, f, indent=1)
        os.replace(tmp, self.clients_path)

    def new_pin(self):
        with self.lock:
            self.pin = "%06d" % secrets.randbelow(1000000)
            self.pin_expires = self.clock() + PIN_LIFETIME
            self.failures = 0
            pin = self.pin
        self.announce("Pairing PIN: %s  (valid %d minutes, single use)" % (pin, PIN_LIFETIME // 60))
        return pin

    def pair(self, pin, device):
        """Return (token, client_id) or raise PermissionError with a reason."""
        now = self.clock()
        with self.lock:
            if now < self.locked_until:
                raise PermissionError("locked")
            if not self.pin or now > self.pin_expires:
                self.pin = None
                expired = True
            else:
                expired = False
            if not expired and hmac.compare_digest(str(pin).encode(), self.pin.encode()):
                token = secrets.token_urlsafe(32)
                client_id = secrets.token_hex(6)
                name = re.sub(r"[^\w .\-()]", "", str(device or "TV"))[:60] or "TV"
                self.clients[client_id] = {
                    "name": name,
                    "tokenHash": hashlib.sha256(token.encode()).hexdigest(),
                    "created": int(now),
                }
                self._save_clients()
                self.pin = None
                ok = True
            else:
                ok = False
                if not expired:
                    self.failures += 1
                    if self.failures >= PIN_MAX_FAILURES:
                        self.pin = None
                        self.locked_until = now + PIN_COOLDOWN
                        self.lockouts += 1
        if ok:
            self.announce("Paired %s (client %s)." % (name, client_id))
            self.new_pin()
            return token, client_id
        if expired:
            raise PermissionError("expired")
        if self.pin is None:
            if self.lockouts >= PIN_MAX_LOCKOUTS:
                self.announce("Too many wrong PINs. Pairing is off; restart the companion to pair a TV.")
            else:
                self.announce("Too many wrong PINs. A new PIN follows in %d seconds." % PIN_COOLDOWN)
                threading.Timer(PIN_COOLDOWN, self.new_pin).start()
            raise PermissionError("locked")
        raise PermissionError("wrong")

    def client_for_token(self, token):
        if not token:
            return None
        digest = hashlib.sha256(token.encode()).hexdigest()
        with self.lock:
            for cid, c in self.clients.items():
                if hmac.compare_digest(c.get("tokenHash", ""), digest):
                    return cid
        return None

    def revoke(self, client_id):
        with self.lock:
            if client_id in self.clients:
                del self.clients[client_id]
                self._save_clients()
                return True
        return False

    def sign(self, kind, item_id, client_id, lifetime):
        exp = int(self.clock()) + lifetime
        msg = ("%s:%s:%d:%s" % (kind, item_id, exp, client_id)).encode()
        sig = hmac.new(self.secret, msg, hashlib.sha256).hexdigest()[:40]
        return "/media/%s/%s?e=%d&c=%s&s=%s" % (kind, quote(item_id), exp, client_id, sig), exp

    def verify(self, kind, item_id, query):
        try:
            exp = int(query.get("e", [""])[0])
            cid = query.get("c", [""])[0]
            sig = query.get("s", [""])[0]
        except ValueError:
            return False
        if exp < self.clock() or cid not in self.clients:
            return False
        msg = ("%s:%s:%d:%s" % (kind, item_id, exp, cid)).encode()
        good = hmac.new(self.secret, msg, hashlib.sha256).hexdigest()[:40]
        return hmac.compare_digest(good, sig)


def allowed_client(address):
    try:
        ip = ipaddress.ip_address(address.split("%")[0])
    except ValueError:
        return False
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return ip.is_private or ip.is_loopback or ip.is_link_local


# --------------------------------------------------------------------------
# HTTP
# --------------------------------------------------------------------------

def parse_range(header, size):
    """Return (start, end) inclusive, None for whole file, or 'invalid'."""
    if not header:
        return None
    m = re.match(r"^bytes=(\d*)-(\d*)$", header.strip())
    if not m or (not m.group(1) and not m.group(2)):
        return "invalid"
    if m.group(1):
        start = int(m.group(1))
        end = int(m.group(2)) if m.group(2) else size - 1
    else:
        length = int(m.group(2))
        if length == 0:
            return "invalid"
        start, end = max(0, size - length), size - 1
    end = min(end, size - 1)
    if start > end or start >= size:
        return "invalid"
    return start, end


def _is_ip_literal(host):
    try:
        ipaddress.ip_address(host.strip("[]"))
        return True
    except ValueError:
        return False


def host_header_ok(host):
    """The Host header names this machine by IP, localhost or a .local name.

    Anything else is a DNS name pointing here from outside (DNS rebinding):
    a web page would get its own origin for requests to this server."""
    if not host:
        return True  # HTTP/1.0 clients; browsers always send one
    name = host.strip()
    if name.startswith("["):
        name = name[:name.find("]") + 1]
    elif name.count(":") == 1:
        name = name.split(":", 1)[0]
    name = name.rstrip(".").lower()
    if _is_ip_literal(name) or name == "localhost" or name.endswith(".local"):
        return True
    return name == socket.gethostname().lower()


def origin_ok(origin):
    """The TV app runs from its package (Origin "null" or file://). A web page
    in some browser on the network sends its http(s) origin: refused, so it
    can neither guess PINs nor read a token. Loopback origins stay allowed
    for local development."""
    if not origin or origin in ("null", "file://"):
        return True
    lowered = origin.lower()
    if not (lowered.startswith("http://") or lowered.startswith("https://")):
        return True  # app:// and other packaged schemes
    host = urlsplit(lowered).hostname or ""
    return host in ("localhost", "127.0.0.1", "::1")


class Handler(BaseHTTPRequestHandler):
    server_version = "BitChordTV/" + VERSION
    protocol_version = "HTTP/1.1"
    # A stalled or slow client must not hold a thread forever.
    timeout = 30

    # -- plumbing ---------------------------------------------------------
    def log_message(self, fmt, *args):
        if self.server.verbose:
            sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def _common_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Headers", "Authorization, Content-Type")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Expose-Headers", "Content-Range, Content-Length")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")

    def _json(self, status, payload):
        body = json.dumps(payload, separators=(",", ":")).encode()
        self.send_response(status)
        self._common_headers()
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _error(self, status, code, message):
        self._json(status, {"error": code, "message": message})

    def _guard(self):
        if not allowed_client(self.client_address[0]) \
                or not host_header_ok(self.headers.get("Host", "")) \
                or not origin_ok(self.headers.get("Origin", "")):
            self.send_response(403)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True
            return False
        return True

    def _client(self):
        auth = self.headers.get("Authorization", "")
        token = auth[7:].strip() if auth.lower().startswith("bearer ") else ""
        return self.server.auth.client_for_token(token)

    def _body(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length < 0 or length > MAX_BODY:
            raise ValueError("bad length")
        # A body must be declared JSON: a browser cannot send that cross-site
        # without a preflight, which origin_ok refuses.
        ctype = (self.headers.get("Content-Type") or "").split(";", 1)[0].strip().lower()
        if length and ctype != "application/json":
            raise ValueError("JSON expected")
        raw = self.rfile.read(length) if length else b"{}"
        data = json.loads(raw.decode("utf-8") or "{}")
        if not isinstance(data, dict):
            raise ValueError("object expected")
        return data

    def do_OPTIONS(self):
        if not self._guard():
            return
        self.send_response(204)
        self._common_headers()
        self.send_header("Access-Control-Max-Age", "600")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        if not self._guard():
            return
        url = urlsplit(self.path)
        path, query = url.path, parse_qs(url.query)
        try:
            if path.startswith("/media/"):
                return self._media(path, query)
            if path == "/api/info":
                lib = self.server.library
                return self._json(200, {
                    "name": "BitChord TV Companion", "version": VERSION, "apiVersion": API_VERSION,
                    "host": socket.gethostname(), "pairing": "pin",
                    "paired": self._client() is not None, "scanning": lib.scanning,
                })
            client = self._client()
            if client is None:
                return self._error(401, "unpaired", "Pair this TV with the PIN shown by the companion.")
            self.client_id = client
            return self._api_get(path, query)
        except ConnectionError:  # the TV closed the stream (seek, skip)
            self.close_connection = True
        except (ValueError, KeyError) as exc:
            self._error(400, "bad_request", str(exc))

    def do_POST(self):
        if not self._guard():
            return
        path = urlsplit(self.path).path
        try:
            body = self._body()
        except (ValueError, UnicodeDecodeError):
            self.close_connection = True  # an unread body would desync keep-alive
            return self._error(400, "bad_request", "Expected a small JSON object.")
        if path == "/api/pair":
            try:
                token, cid = self.server.auth.pair(str(body.get("pin", "")).strip(), body.get("device"))
            except PermissionError as exc:
                messages = {
                    "wrong": "That PIN is not right. Check the companion window.",
                    "expired": "The PIN expired. Restart the companion for a new PIN.",
                    "locked": "Too many wrong PINs. Wait for the new PIN.",
                }
                return self._error(403, "pairing_" + str(exc), messages.get(str(exc), "Pairing failed."))
            return self._json(200, {"token": token, "clientId": cid, "name": socket.gethostname()})
        client = self._client()
        if client is None:
            return self._error(401, "unpaired", "Pair this TV with the PIN shown by the companion.")
        if path == "/api/rescan":
            threading.Thread(target=self.server.library.scan, daemon=True).start()
            return self._json(202, {"scanning": True})
        if path == "/api/unpair":
            self.server.auth.revoke(client)
            return self._json(200, {"unpaired": True})
        self._error(404, "not_found", "Unknown endpoint.")

    # -- JSON views -------------------------------------------------------
    def _art_url(self, album):
        if not album or not album["art"]:
            return None
        return self.server.auth.sign("art", album["id"], self.client_id, ART_URL_LIFETIME)[0]

    def _track_json(self, t):
        lib = self.server.library
        return {
            "id": t["id"], "title": t["title"], "artist": t["artist"], "album": t["album"],
            "albumId": t["albumId"], "artistId": t["artistId"], "trackNumber": t["trackNumber"],
            "discNumber": t["discNumber"], "year": t["year"], "duration": t["duration"],
            "mime": t["mime"], "format": t["format"], "artUrl": self._art_url(lib.albums.get(t["albumId"])),
        }

    def _album_json(self, a):
        return {
            "id": a["id"], "title": a["title"], "artist": a["artist"], "artistId": a["artistId"],
            "year": a["year"], "trackCount": len(a["trackIds"]), "duration": round(a["duration"], 2),
            "artUrl": self._art_url(a),
        }

    def _artist_json(self, r):
        lib = self.server.library
        first = next((lib.albums[i] for i in sorted(r["albumIds"]) if lib.albums[i]["art"]), None)
        return {
            "id": r["id"], "name": r["name"], "albumCount": len(r["albumIds"]),
            "trackCount": len(r["trackIds"]), "artUrl": self._art_url(first),
        }

    def _playlist_json(self, p):
        lib = self.server.library
        tracks = [lib.tracks[i] for i in p["trackIds"] if i in lib.tracks]
        album = next((lib.albums[t["albumId"]] for t in tracks if lib.albums[t["albumId"]]["art"]), None)
        return {"id": p["id"], "title": p["title"], "trackCount": len(tracks), "artUrl": self._art_url(album)}

    @staticmethod
    def _page(query, total):
        offset = max(0, int(query.get("offset", ["0"])[0]))
        limit = max(1, min(MAX_PAGE, int(query.get("limit", ["60"])[0])))
        return offset, min(total, offset + limit)

    def _api_get(self, path, query):
        lib = self.server.library
        parts = [p for p in path.split("/") if p]
        if parts[:1] != ["api"]:
            return self._error(404, "not_found", "Unknown endpoint.")
        parts = parts[1:]
        if parts == ["library"]:
            return self._json(200, {
                "tracks": len(lib.tracks), "albums": len(lib.albums), "artists": len(lib.artists),
                "scanning": lib.scanning, "scannedAt": int(lib.scanned_at),
            })
        if parts == ["albums"]:
            order = list(lib.album_order)
            if query.get("sort", [""])[0] == "recent":
                order.sort(key=lambda i: -lib.albums[i]["added"])
            a, b = self._page(query, len(order))
            return self._json(200, {"total": len(order), "offset": a, "items": [self._album_json(lib.albums[i]) for i in order[a:b]]})
        if len(parts) == 2 and parts[0] == "albums":
            album = lib.albums.get(parts[1])
            if not album:
                return self._error(404, "not_found", "Album not found.")
            data = self._album_json(album)
            data["tracks"] = [self._track_json(lib.tracks[i]) for i in album["trackIds"]]
            return self._json(200, data)
        if parts == ["artists"]:
            a, b = self._page(query, len(lib.artist_order))
            return self._json(200, {"total": len(lib.artist_order), "offset": a,
                                    "items": [self._artist_json(lib.artists[i]) for i in lib.artist_order[a:b]]})
        if len(parts) == 2 and parts[0] == "artists":
            artist = lib.artists.get(parts[1])
            if not artist:
                return self._error(404, "not_found", "Artist not found.")
            albums = sorted((lib.albums[i] for i in artist["albumIds"]), key=lambda x: (-(x["year"] or 0), _sort_key(x["title"])))
            data = self._artist_json(artist)
            data["albums"] = [self._album_json(x) for x in albums]
            tracks = [t for x in albums for t in x["trackIds"]]
            data["tracks"] = [self._track_json(lib.tracks[i]) for i in tracks]
            return self._json(200, data)
        if parts == ["tracks"]:
            a, b = self._page(query, len(lib.track_order))
            return self._json(200, {"total": len(lib.track_order), "offset": a,
                                    "items": [self._track_json(lib.tracks[i]) for i in lib.track_order[a:b]]})
        if parts == ["bitchord"]:
            data = bitchord_extras(self.server.extras_file)
            data["playlists"] = bitchord_playlists(self.server.bitchord_file)
            return self._json(200, data)
        if parts == ["playlists"]:
            items = sorted(lib.playlists.values(), key=lambda p: _sort_key(p["title"]))
            return self._json(200, {"total": len(items), "offset": 0, "items": [self._playlist_json(p) for p in items]})
        if len(parts) == 2 and parts[0] == "playlists":
            playlist = lib.playlists.get(parts[1])
            if not playlist:
                return self._error(404, "not_found", "Playlist not found.")
            data = self._playlist_json(playlist)
            data["tracks"] = [self._track_json(lib.tracks[i]) for i in playlist["trackIds"] if i in lib.tracks]
            return self._json(200, data)
        if len(parts) == 3 and parts[0] == "tracks" and parts[2] == "lyrics":
            lyrics = lib.lyrics(parts[1])
            if lyrics is None:
                return self._error(404, "not_found", "Track not found.")
            return self._json(200, lyrics)
        if len(parts) == 3 and parts[0] == "tracks" and parts[2] == "source":
            track = lib.tracks.get(parts[1])
            if not track:
                return self._error(404, "not_found", "Track not found.")
            url, exp = self.server.auth.sign("stream", track["id"], self.client_id, STREAM_URL_LIFETIME)
            return self._json(200, {"id": track["id"], "url": url, "mime": track["mime"], "format": track["format"],
                                    "size": track["size"], "duration": track["duration"], "expires": exp})
        if len(parts) == 2 and parts[0] == "tracks":
            track = lib.tracks.get(parts[1])
            if not track:
                return self._error(404, "not_found", "Track not found.")
            return self._json(200, self._track_json(track))
        if parts == ["search"]:
            q = query.get("q", [""])[0][:200]
            t, a, r = lib.search(q)
            return self._json(200, {"query": q,
                                    "tracks": [self._track_json(lib.tracks[i]) for i in t],
                                    "albums": [self._album_json(lib.albums[i]) for i in a],
                                    "artists": [self._artist_json(lib.artists[i]) for i in r]})
        if parts == ["shuffle"]:
            limit = max(1, min(MAX_PAGE, int(query.get("limit", ["200"])[0])))
            ids = random.sample(lib.track_order, min(limit, len(lib.track_order)))
            return self._json(200, {"items": [self._track_json(lib.tracks[i]) for i in ids]})
        return self._error(404, "not_found", "Unknown endpoint.")

    # -- media ------------------------------------------------------------
    def _media(self, path, query):
        parts = [p for p in path.split("/") if p]
        if len(parts) != 3 or parts[1] not in ("stream", "art"):
            return self._error(404, "not_found", "Unknown media.")
        kind, item_id = parts[1], parts[2]
        if not self.server.auth.verify(kind, item_id, query):
            return self._error(403, "bad_signature", "This media link expired or was revoked.")
        lib = self.server.library
        if kind == "art":
            art = lib.read_art(item_id)
            if not art:
                return self._error(404, "not_found", "No artwork.")
            data, mime = art
            self.send_response(200)
            self._common_headers()
            self.send_header("Content-Type", mime)
            self.send_header("Cache-Control", "private, max-age=86400")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(data)
            return
        track = lib.tracks.get(item_id)
        if not track or not inside(track["root"], track["path"]) or track["root"] not in lib.roots:
            return self._error(404, "not_found", "Track not found.")
        try:
            f = open(track["path"], "rb")
        except OSError:
            return self._error(404, "not_found", "Track file is missing.")
        with f:
            size = os.fstat(f.fileno()).st_size
            rng = parse_range(self.headers.get("Range"), size)
            if rng == "invalid":
                self.send_response(416)
                self._common_headers()
                self.send_header("Content-Range", "bytes */%d" % size)
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            start, end = rng if rng else (0, size - 1)
            length = end - start + 1 if size else 0
            self.send_response(206 if rng else 200)
            self._common_headers()
            self.send_header("Content-Type", track["mime"])
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Cache-Control", "private, no-transform")
            if rng:
                self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
            self.send_header("Content-Length", str(length))
            self.end_headers()
            if self.command == "HEAD":
                return
            f.seek(start)
            remaining = length
            while remaining > 0:
                chunk = f.read(min(262144, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)


BITCHORD_PLAYLISTS = os.path.join("~", "Library", "Application Support", "BitChord", "imported-playlists.json")
BITCHORD_EXTRAS = os.path.join("~", "Library", "Application Support", "BitChord", "tv-extras.json")


class Server(ThreadingHTTPServer):
    bitchord_file = os.path.expanduser(BITCHORD_PLAYLISTS)
    extras_file = os.path.expanduser(BITCHORD_EXTRAS)

    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address, library, auth, verbose=False):
        self.library, self.auth, self.verbose = library, auth, verbose
        super().__init__(address, Handler)

    def handle_error(self, request, client_address):
        # TVs drop media connections all the time when seeking or skipping.
        if isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError)):
            return
        super().handle_error(request, client_address)


def lan_addresses():
    found = []
    for probe in ("10.255.255.255", "192.168.255.255", "172.31.255.255"):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect((probe, 1))  # UDP connect sends nothing; it only picks a route.
            ip = s.getsockname()[0]
            if ip not in found and allowed_client(ip) and not ip.startswith("127."):
                found.append(ip)
        except OSError:
            pass
        finally:
            s.close()
    return found


def default_state_dir():
    return os.path.join(os.path.expanduser("~"), ".bitchord-tv")


def main(argv=None):
    p = argparse.ArgumentParser(description="Serve a local music library to the BitChord Samsung TV app.")
    p.add_argument("--music", action="append", metavar="FOLDER", help="music folder (repeatable); default ~/Music")
    p.add_argument("--port", type=int, default=DEFAULT_PORT)
    p.add_argument("--bind", default="0.0.0.0", help="address to listen on (default all IPv4 interfaces)")
    p.add_argument("--state", default=default_state_dir(), help="folder for the pairing secret and paired TVs")
    p.add_argument("--list-clients", action="store_true", help="list paired TVs and exit")
    p.add_argument("--revoke", metavar="CLIENT_ID", help="remove a paired TV and exit")
    p.add_argument("--no-pair", action="store_true", help="do not offer a pairing PIN this run")
    p.add_argument("--verbose", action="store_true")
    args = p.parse_args(argv)
    try:
        sys.stdout.reconfigure(line_buffering=True)  # show the PIN at once, even when piped
    except AttributeError:
        pass

    auth = Auth(args.state)
    if args.list_clients:
        if not auth.clients:
            print("No paired TVs.")
        for cid, c in sorted(auth.clients.items()):
            print("%s  %s  paired %s" % (cid, c.get("name"), time.strftime("%Y-%m-%d %H:%M", time.localtime(c.get("created", 0)))))
        return 0
    if args.revoke:
        print("Revoked." if auth.revoke(args.revoke) else "No such client.")
        return 0

    roots = args.music or [os.path.join(os.path.expanduser("~"), "Music")]
    missing = [r for r in roots if not os.path.isdir(os.path.expanduser(r))]
    if missing:
        print("Music folder not found: %s" % ", ".join(missing), file=sys.stderr)
        return 2
    library = Library(roots)
    server = Server((args.bind, args.port), library, auth, args.verbose)
    port = server.server_address[1]
    print("BitChord TV Companion %s" % VERSION)
    print("Music: %s" % ", ".join(library.roots))
    addresses = lan_addresses() if args.bind in ("0.0.0.0", "") else [args.bind]
    for ip in addresses or ["<this computer's LAN address>"]:
        print("On the TV, enter server: %s:%d" % (ip, port))
    print("Paired TVs: %d (state in %s)" % (len(auth.clients), args.state))
    if not args.no_pair:
        auth.new_pin()

    def scan():
        started = time.time()
        library.scan()
        print("Library ready: %d tracks, %d albums, %d artists (%.1fs)." % (
            len(library.tracks), len(library.albums), len(library.artists), time.time() - started))

    threading.Thread(target=scan, daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
