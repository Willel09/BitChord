"""Builds small but structurally real audio files for the companion tests."""

import math
import os
import struct
import wave

JPEG = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00" + b"\x11" * 64 + b"\xff\xd9"
PNG = b"\x89PNG\r\n\x1a\n" + b"\x22" * 48


def write_wav(path, seconds=1.0, rate=8000):
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        frames = b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * 440 * i / rate))) for i in range(int(rate * seconds)))
        w.writeframes(frames)


def _syncsafe(n):
    return bytes([(n >> 21) & 0x7F, (n >> 14) & 0x7F, (n >> 7) & 0x7F, n & 0x7F])


def _id3_frame(fid, data):
    return fid.encode() + struct.pack(">I", len(data)) + b"\x00\x00" + data


def write_mp3(path, title, artist, album, track="1/10", year="2024", album_artist=None, art=JPEG, frames=38):
    """ID3v2.3 tag (UTF-16 + Latin-1 text, APIC) followed by CBR 128 kbps MPEG-1 Layer III frames."""
    body = _id3_frame("TIT2", b"\x01" + title.encode("utf-16"))
    body += _id3_frame("TPE1", b"\x00" + artist.encode("latin-1"))
    body += _id3_frame("TALB", b"\x03" + album.encode("utf-8"))
    body += _id3_frame("TRCK", b"\x00" + track.encode())
    body += _id3_frame("TYER", b"\x00" + year.encode())
    if album_artist:
        body += _id3_frame("TPE2", b"\x00" + album_artist.encode("latin-1"))
    if art:
        body += _id3_frame("APIC", b"\x00image/jpeg\x00\x03cover\x00" + art)
    body += b"\x00" * 32  # padding
    tag = b"ID3\x03\x00\x00" + _syncsafe(len(body)) + body
    frame = b"\xff\xfb\x90\x00" + b"\x00" * (417 - 4)  # 128 kbps, 44.1 kHz, no padding
    with open(path, "wb") as f:
        f.write(tag + frame * frames)
    return len(tag)


def _vorbis(fields):
    vendor = b"bitchord-test"
    out = struct.pack("<I", len(vendor)) + vendor + struct.pack("<I", len(fields))
    for k, v in fields:
        e = ("%s=%s" % (k, v)).encode("utf-8")
        out += struct.pack("<I", len(e)) + e
    return out


def write_flac(path, fields, seconds=3, rate=44100, art=PNG):
    total = seconds * rate
    info = struct.pack(">HH", 4096, 4096) + b"\x00\x00\x00" + b"\x00\x00\x00"
    packed = (rate << 44) | (1 << 41) | (15 << 36) | total  # rate, 2 channels, 16 bit, samples
    info += packed.to_bytes(8, "big") + b"\x00" * 16
    blocks = [(0, info), (4, _vorbis(fields))]
    if art:
        mime = b"image/png"
        pic = struct.pack(">I", 3) + struct.pack(">I", len(mime)) + mime + struct.pack(">I", 0)
        pic += struct.pack(">IIII", 1, 1, 24, 0) + struct.pack(">I", len(art)) + art
        blocks.append((6, pic))
    out = b"fLaC"
    for i, (kind, data) in enumerate(blocks):
        last = 0x80 if i == len(blocks) - 1 else 0
        out += bytes([last | kind]) + len(data).to_bytes(3, "big") + data
    with open(path, "wb") as f:
        f.write(out + b"\xff\xf8" + b"\x00" * 64)


def _atom(kind, payload):
    return struct.pack(">I", 8 + len(payload)) + kind + payload


def _data(dtype, payload):
    return _atom(b"data", struct.pack(">II", dtype, 0) + payload)


def write_m4a(path, title, artist, album, track=3, seconds=125, art=JPEG):
    mvhd = _atom(b"mvhd", b"\x00\x00\x00\x00" + b"\x00" * 8 + struct.pack(">II", 1000, seconds * 1000) + b"\x00" * 80)
    ilst = _atom(b"\xa9nam", _data(1, title.encode()))
    ilst += _atom(b"\xa9ART", _data(1, artist.encode()))
    ilst += _atom(b"\xa9alb", _data(1, album.encode()))
    ilst += _atom(b"trkn", _data(0, struct.pack(">HHHH", 0, track, 12, 0)))
    if art:
        ilst += _atom(b"covr", _data(13, art))
    hdlr = _atom(b"hdlr", b"\x00" * 8 + b"mdirappl" + b"\x00" * 9)
    meta = _atom(b"meta", b"\x00\x00\x00\x00" + hdlr + _atom(b"ilst", ilst))
    moov = _atom(b"moov", mvhd + _atom(b"udta", meta))
    ftyp = _atom(b"ftyp", b"M4A \x00\x00\x00\x00M4A mp42isom")
    with open(path, "wb") as f:
        f.write(ftyp + moov + _atom(b"mdat", b"\x00" * 256))


def build_library(root):
    """A small library: two albums, folder artwork, an untagged file, junk that must be ignored."""
    a = os.path.join(root, "The Harbour", "Tidelines")
    b = os.path.join(root, "Mira Vale", "Glass Rooms")
    c = os.path.join(root, "Loose")
    for d in (a, b, c):
        os.makedirs(d)
    write_mp3(os.path.join(a, "01 First Light.mp3"), "First Light", "The Harbour", "Tidelines", "1/3")
    write_mp3(os.path.join(a, "02 Undertow.mp3"), "Undertow", "The Harbour", "Tidelines", "2/3", art=None)
    write_m4a(os.path.join(a, "03 Low Tide.m4a"), "Low Tide", "The Harbour", "Tidelines", track=3)
    write_flac(os.path.join(b, "b.flac"), [("TITLE", "Ça Commence"), ("ARTIST", "Mira Vale"), ("ALBUM", "Glass Rooms"),
                                           ("TRACKNUMBER", "1"), ("DATE", "2021-05-01")], art=None)
    with open(os.path.join(b, "cover.png"), "wb") as f:
        f.write(PNG)
    write_wav(os.path.join(c, "07 - field recording.wav"))
    with open(os.path.join(c, ".hidden.mp3"), "wb") as f:
        f.write(b"junk")
    with open(os.path.join(c, "notes.txt"), "w") as f:
        f.write("not audio")
    return {"harbour": a, "mira": b, "loose": c}
