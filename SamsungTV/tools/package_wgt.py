#!/usr/bin/env python3
"""Check the TV app and zip it into an unsigned .wgt (Python stdlib only).

    python3 tools/package_wgt.py            -> build/BitChord-unsigned.wgt

Samsung TVs only install signed packages. Sign the app folder with Tizen Studio
(see SamsungTV/README.md); this script verifies the contents and gives you a
reviewable archive of exactly what will be packaged.
"""

import os
import re
import sys
import xml.etree.ElementTree as ET
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "app")
NS = {"w": "http://www.w3.org/ns/widgets", "tizen": "http://tizen.org/ns/widgets"}
ALLOWED = {".html", ".css", ".js", ".png", ".xml", ".jpg", ".svg", ".json"}


def app_files():
    out = []
    for dirpath, dirnames, filenames in os.walk(APP):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
        for name in sorted(filenames):
            if name.startswith("."):
                continue
            out.append(os.path.relpath(os.path.join(dirpath, name), APP))
    return out


def check():
    """Return a list of problems; empty means the app folder is ready to sign."""
    problems = []
    try:
        cfg = ET.parse(os.path.join(APP, "config.xml")).getroot()
    except (OSError, ET.ParseError) as exc:
        return ["config.xml: %s" % exc]
    app = cfg.find("tizen:application", NS)
    if app is None:
        problems.append("config.xml: missing tizen:application")
    else:
        pkg, app_id = app.get("package", ""), app.get("id", "")
        if not re.match(r"^[A-Za-z0-9]{10}$", pkg):
            problems.append("package id must be 10 letters or digits")
        if not re.match(r"^%s\.[A-Za-z0-9]{1,52}$" % re.escape(pkg), app_id):
            problems.append("application id must be <package>.<name>")
    if not re.match(r"^\d+\.\d+\.\d+$", cfg.get("version", "")):
        problems.append("widget version must be x.y.z")
    content = cfg.find("w:content", NS)
    icon = cfg.find("w:icon", NS)
    for el, what in ((content, "content"), (icon, "icon")):
        if el is None or not os.path.isfile(os.path.join(APP, el.get("src", ""))):
            problems.append("config.xml %s file missing" % what)
    profile = cfg.find("tizen:profile", NS)
    if profile is None or profile.get("name") != "tv-samsung":
        problems.append("tizen:profile must be tv-samsung")
    privs = {p.get("name") for p in cfg.findall("tizen:privilege", NS)}
    for needed in ("http://tizen.org/privilege/internet", "http://tizen.org/privilege/tv.inputdevice"):
        if needed not in privs:
            problems.append("missing privilege " + needed)
    files = app_files()
    for f in files:
        if os.path.splitext(f)[1].lower() not in ALLOWED:
            problems.append("unexpected file in app/: " + f)
    if content is not None and os.path.isfile(os.path.join(APP, content.get("src", ""))):
        with open(os.path.join(APP, content.get("src")), encoding="utf-8") as fh:
            html = fh.read()
        for ref in re.findall(r'(?:src|href)="([^"#:]+)"', html):
            # $WEBAPIS/... is provided by the TV's runtime, not the package.
            if ref.startswith("$WEBAPIS/"):
                continue
            if not os.path.isfile(os.path.join(APP, ref)):
                problems.append("index.html references missing " + ref)
    return problems


def build(out_path):
    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with zipfile.ZipFile(out_path, "w", zipfile.ZIP_DEFLATED) as z:
        for rel in app_files():
            info = zipfile.ZipInfo(rel.replace(os.sep, "/"), date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            with open(os.path.join(APP, rel), "rb") as fh:
                z.writestr(info, fh.read())
    return out_path


def main():
    problems = check()
    if problems:
        for p in problems:
            print("error:", p, file=sys.stderr)
        return 1
    out = build(os.path.join(ROOT, "build", "BitChord-unsigned.wgt"))
    print("App folder OK: %d files." % len(app_files()))
    print("Wrote %s (unsigned; sign with Tizen Studio before installing)." % os.path.relpath(out, os.getcwd()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
