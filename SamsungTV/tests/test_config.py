"""Checks the Tizen package: config.xml, icon, file references and DOM ids used by the app."""

import importlib.util
import os
import re
import struct
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
APP = os.path.join(ROOT, "app")
NS = {"w": "http://www.w3.org/ns/widgets", "tizen": "http://tizen.org/ns/widgets"}

spec = importlib.util.spec_from_file_location("package_wgt", os.path.join(ROOT, "tools", "package_wgt.py"))
pkg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pkg)


def read(rel):
    with open(os.path.join(APP, rel), encoding="utf-8") as f:
        return f.read()


class ConfigTests(unittest.TestCase):
    def setUp(self):
        self.cfg = ET.parse(os.path.join(APP, "config.xml")).getroot()

    def test_package_checker_is_clean(self):
        self.assertEqual(pkg.check(), [])

    def test_tv_profile_ids_and_privileges(self):
        app = self.cfg.find("tizen:application", NS)
        self.assertEqual(app.get("package"), "BtChordTV1")
        self.assertEqual(app.get("id"), "BtChordTV1.BitChord")
        self.assertEqual(app.get("required_version"), "4.0")
        self.assertEqual(self.cfg.find("tizen:profile", NS).get("name"), "tv-samsung")
        privs = sorted(p.get("name") for p in self.cfg.findall("tizen:privilege", NS))
        self.assertEqual(privs, ["http://tizen.org/privilege/application.launch", "http://tizen.org/privilege/internet", "http://tizen.org/privilege/tv.audio", "http://tizen.org/privilege/tv.inputdevice"])
        setting = self.cfg.find("tizen:setting", NS)
        self.assertEqual(setting.get("screen-orientation"), "landscape")
        self.assertEqual(self.cfg.find("w:name", NS).text, "BitChord")

    def test_relay_service_is_declared_and_local_only(self):
        service = self.cfg.find("tizen:service", NS)
        self.assertEqual(service.get("id"), "BtChordTV1.Service")
        src = read(service.find("tizen:content", NS).get("src"))
        self.assertIn("server.listen(PORT, '127.0.0.1')", src)
        self.assertNotIn("console.", src)

    def test_network_access_declared_for_lan_companion(self):
        access = self.cfg.find("w:access", NS)
        self.assertIsNotNone(access)
        self.assertEqual(access.get("origin"), "*")

    def test_icon_is_square_png(self):
        with open(os.path.join(APP, self.cfg.find("w:icon", NS).get("src")), "rb") as f:
            head = f.read(24)
        self.assertEqual(head[:8], b"\x89PNG\r\n\x1a\n")
        w, h = struct.unpack(">II", head[16:24])
        self.assertEqual((w, h), (512, 512))

    def test_no_third_party_service_branding(self):
        banned = re.compile(r"spotify|apple ?tv|tvos", re.I)
        for dirpath, _, files in os.walk(ROOT):
            if "/build" in dirpath or "__pycache__" in dirpath:
                continue
            for name in files:
                if name.endswith((".js", ".html", ".css", ".xml", ".py")) and name != os.path.basename(__file__):
                    with open(os.path.join(dirpath, name), encoding="utf-8") as f:
                        self.assertIsNone(banned.search(f.read()), os.path.join(dirpath, name))


class MarkupTests(unittest.TestCase):
    def test_every_id_the_app_uses_exists(self):
        html = read("index.html")
        ids = set(re.findall(r'id="([^"]+)"', html))
        dynamic = {"paged", "search-input", "search-results", "sheet-input"}  # rendered by views
        used = set(re.findall(r"\$\('([^']+)'\)", read("js/app.js")))
        self.assertEqual(sorted(used - ids - dynamic), [])

    def test_scripts_load_in_dependency_order(self):
        html = read("index.html")
        order = re.findall(r'<script src="js/([a-z0-9]+)\.js"', html)
        self.assertEqual(order, ["i18n", "util", "keys", "queue", "focus", "api", "ytm", "google", "stream", "player", "resume", "sleep", "library", "lyrics", "canvas", "remote", "vlist", "art", "warm", "app"])

    def test_icons_used_have_css(self):
        css = read("css/icons.css")
        defined = set(re.findall(r"\.ic-([a-z-]+)\{", css))
        used = set(re.findall(r"ic-([a-z-]+)", read("index.html") + read("js/app.js")))
        used -= {"" }
        self.assertEqual(sorted(u for u in used if u not in defined and u != "inline"), [])

    def test_no_modern_only_css(self):
        css = read("css/app.css")
        self.assertNotRegex(css, r"(?m)^\s*[^/]*\bgap\s*:", "flex gap needs Chromium 84")
        self.assertNotIn("display: grid", css)

    def test_js_avoids_syntax_older_tizen_engines_lack(self):
        for name in ("i18n", "util", "keys", "queue", "focus", "api", "ytm", "google", "stream", "player", "resume", "sleep", "library", "remote", "warm", "app"):
            src = read("js/%s.js" % name)
            code = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
            code = re.sub(r"(?m)//.*$", "", code)
            code = re.sub(r"'(?:\\.|[^'\\\n])*'", "''", code)  # string contents
            for pattern, what in ((r"=>", "arrow functions"), (r"\b(let|const|class|async|await)\s", "ES2015+ keywords"),
                                  (r"`", "template literals"), (r"\?\.|\?\?", "optional chaining")):
                m = re.search(pattern, code)
                self.assertIsNone(m, "%s.js uses %s" % (name, what))


class PackageTests(unittest.TestCase):
    def test_unsigned_widget_contains_exactly_the_app(self):
        out = os.path.join(tempfile.mkdtemp(), "x.wgt")
        pkg.build(out)
        with zipfile.ZipFile(out) as z:
            names = sorted(z.namelist())
        self.assertIn("config.xml", names)
        self.assertIn("index.html", names)
        self.assertIn("icon.png", names)
        self.assertEqual(names, sorted(p.replace(os.sep, "/") for p in pkg.app_files()))
        self.assertFalse(any(n.startswith(("tests/", "companion/")) for n in names))


if __name__ == "__main__":
    sys.exit(unittest.main())
