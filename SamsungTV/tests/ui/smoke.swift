// UI smoke test: loads the TV app in an offscreen 1920x1080 WKWebView (WebKit, like Tizen's
// web engine family), drives it with remote key events and prints JSON results.
// Usage: swift smoke.swift <app/index.html> <companion base URL> <token> <output dir>
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 6 else { FileHandle.standardError.write("usage: smoke.swift index.html base token outdir pin\n".data(using: .utf8)!); exit(2) }
let indexURL = URL(fileURLWithPath: args[1])
let base = args[2], token = args[3]
let outDir = URL(fileURLWithPath: args[4])
let pin = args[5]

final class Runner: NSObject, WKNavigationDelegate {
    let web: WKWebView
    var results: [String: Any] = [:]
    var steps: [(String, String, Double)] = []  // (name, script, wait seconds after)

    override init() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let settings = "{\"host\":\"\(base)\",\"token\":\"\(token)\"}"
        let seed = "try { localStorage.setItem('bitchord.tv.settings.v1', \(String(reflecting: settings))); } catch (e) {}\n" +
            // Never make a sound on the computer running the test.
            "(function () { var play = HTMLMediaElement.prototype.play; HTMLMediaElement.prototype.play = function () { this.muted = true; this.volume = 0; return play.apply(this, arguments); }; })();\n" +
            "window.__errors = []; window.addEventListener('error', function (e) { window.__errors.push(String(e.message)); });"
        config.userContentController.addUserScript(WKUserScript(source: seed, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1920, height: 1080), configuration: config)
        super.init()
        web.navigationDelegate = self
    }

    func start() {
        web.loadFileURL(indexURL, allowingReadAccessTo: indexURL.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.next() }
    }

    func next() {
        guard !steps.isEmpty else { finish(); return }
        let (name, script, wait) = steps.removeFirst()
        web.evaluateJavaScript(script) { value, error in
            if let error = error { self.results[name] = "JS error: \(error)" }
            else if let value = value { self.results[name] = value }
            if name.hasPrefix("shot:") { self.snapshot(String(name.dropFirst(5))) }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.next() }
        }
    }

    func snapshot(_ label: String) {
        let cfg = WKSnapshotConfiguration()
        web.takeSnapshot(with: cfg) { image, _ in
            guard let image = image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: outDir.appendingPathComponent("\(label).png"))
        }
    }

    func finish() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let data = try! JSONSerialization.data(withJSONObject: self.results, options: [.sortedKeys])
            print(String(data: data, encoding: .utf8)!)
            exit(0)
        }
    }
}

// Helpers injected into each step.
let lib = """
function key(code) {
  var e = document.createEvent('Event'); e.initEvent('keydown', true, true);
  Object.defineProperty(e, 'keyCode', { value: code }); Object.defineProperty(e, 'which', { value: code });
  document.dispatchEvent(e);
}
function focused() { var f = document.querySelector('.focused'); return f ? (f.getAttribute('data-key') || f.id || f.className) : null; }
"""
func step(_ name: String, _ body: String, wait: Double = 0.6) -> (String, String, Double) {
    return (name, lib + "(function(){ " + body + " })()", wait)
}

let r = Runner()
r.steps = [
    step("shot:home", "return { layer: document.getElementById('shell').hidden ? 'setup' : 'shell', focus: focused(), shelves: document.querySelectorAll('.shelf').length, cards: document.querySelectorAll('.card').length, hero: (document.querySelector('.hero h1') || {}).textContent || null };"),
    step("down1", "key(40); return focused();", wait: 0.3),
    // Down visits every row in turn; stop at the first album card (the WAV/AAC album, which really decodes).
    step("openAlbum", "for (var i = 0; i < 6 && (focused() || '').indexOf('-a-') < 0; i++) { key(40); } for (var r = 0; r < 5 && !/Signal Fires/.test((document.querySelector('.focused .card-title') || {}).textContent); r++) { key(39); } var at = focused(); key(13); return at;", wait: 1.2),
    step("shot:album", "return { title: (document.querySelector('.detail-text h1') || {}).textContent || null, rows: document.querySelectorAll('#main .row').length, focus: focused() };"),
    step("toFirstRow", "for (var i = 0; i < 4 && (focused() || '').indexOf('tracks-t-') !== 0; i++) { key(40); } return focused();", wait: 0.3),
    step("play", "key(13); return focused();", wait: 2.5),
    step("playing", "var a = document.getElementById('audio'); return { src: a.src.replace(/\\?.*/, ''), paused: a.paused, time: a.currentTime, bar: document.getElementById('bar-title').textContent, rowPlaying: !!document.querySelector('#main .row.playing') };"),
    step("mediaNext", "key(10233); return true;", wait: 2.0),
    step("afterNext", "var a = document.getElementById('audio'); return { bar: document.getElementById('bar-title').textContent, paused: a.paused, time: a.currentTime };"),
    step("pause", "key(10252); return document.getElementById('audio').paused;", wait: 0.4),
    step("resume", "key(10252); return true;", wait: 1.0),
    step("resumed", "return !document.getElementById('audio').paused;"),
    step("openMore", "key(39); var f = focused(); key(13); if (f.indexOf('-m-') < 0) { return { sheet: false, focus: f }; } return { sheet: !document.getElementById('sheet').hidden, focus: focused() };", wait: 0.4),
    step("shot:sheet", "return document.querySelectorAll('.sheet-item').length;"),
    step("sheetAddQueue", "key(40); key(40); key(13); return { sheet: !document.getElementById('sheet').hidden, toast: document.getElementById('toast').textContent };", wait: 0.4),
    step("blueNowPlaying", "key(406); return { player: !document.getElementById('player').hidden, focus: focused() };", wait: 0.8),
    step("shot:nowplaying", "return { title: document.getElementById('np-title').textContent, up: document.querySelectorAll('#np-upnext .up-row').length };"),
    step("lyrics", "document.querySelector('[data-action=\"lyrics\"]').click(); return true;", wait: 1.0),
    step("shot:lyrics", "return { lines: document.querySelectorAll('.lyric').length, now: (document.querySelector('.lyric.now') || {}).textContent || null };"),
    step("lyricsOff", "document.querySelector('[data-action=\"np-queue\"]').click(); document.querySelector('[data-key=\"np-toggle\"]').dispatchEvent(new MouseEvent('mouseover', {bubbles: true})); return document.getElementById('np-lyrics').hidden;", wait: 0.4),
    step("jump", "var a = document.getElementById('audio'); a.currentTime = Math.min(a.duration - 3, 15); return a.currentTime;", wait: 0.6),
    step("seek", "var a = document.getElementById('audio'); key(38); var f = focused(); var t0 = a.currentTime; key(37); return { focus: f, from: t0, moved: a.currentTime - t0 };", wait: 0.4),
    step("backFromPlayer", "key(10009); return { player: !document.getElementById('player').hidden, focus: focused() };", wait: 0.4),
    step("toSearch", "key(10009); key(10009); var navs = document.querySelectorAll('#rail .nav'); return focused();", wait: 1.0),
    step("navSearch", "var el = document.querySelector('[data-view=\"search\"]'); el.click(); return focused();", wait: 0.8),
    step("typeSearch", "var i = document.getElementById('search-input'); i.value = 'tide'; i.dispatchEvent(new Event('input')); return true;", wait: 1.2),
    step("shot:search", "return { songs: document.querySelectorAll('#search-results .row').length, albums: document.querySelectorAll('#search-results .card').length };"),
    step("playlistsView", "document.querySelector('[data-view=\"playlists\"]').click(); return true;", wait: 1.0),
    step("shot:playlists", "return document.querySelectorAll('#main .card').length;"),
    step("openPlaylist", "document.querySelector('#main .card').click(); return true;", wait: 1.2),
    step("shot:playlist", "return { title: document.querySelector('.detail-text h1').textContent, rows: document.querySelectorAll('#main .row').length };"),
    step("queueView", "document.querySelector('[data-view=\"queue\"]').click(); return true;", wait: 0.8),
    step("shot:queue", "return { rows: document.querySelectorAll('.queue-list .row').length, current: (document.querySelector('.queue-list .row.playing .row-title') || {}).textContent || null };"),
    step("settings", "document.querySelector('[data-view=\"settings\"]').click(); return true;", wait: 1.0),
    step("shot:settings", "return document.querySelector('.settings dl') ? document.querySelector('.settings dl').textContent : null;"),
    step("changeServer", "document.querySelector('[data-key=\"set-server\"]').click(); return !document.getElementById('setup').hidden;", wait: 0.6),
    step("shot:setup", "return focused();"),
    step("wrongPin", "document.getElementById('setup-host').value = '\(base.replacingOccurrences(of: "http://", with: ""))'; document.getElementById('setup-pin').value = '000000' === '\(pin)' ? '111111' : '000000'; document.querySelector('[data-key=\"setup-connect\"]').click(); return true;", wait: 1.0),
    step("wrongPinStatus", "return document.getElementById('setup-status').textContent;"),
    step("rightPin", "document.getElementById('setup-pin').value = '\(pin)'; var c = document.querySelector('[data-key=\"setup-connect\"]'); c.click(); return true;", wait: 1.5),
    step("paired", "return { shell: !document.getElementById('shell').hidden, status: document.getElementById('setup-status').textContent, saved: JSON.parse(localStorage.getItem('bitchord.tv.settings.v1')).token !== '\(token)' };"),
    step("errors", "return window.__errors;"),
]
// Media only advances in a view that is in a window; keep it off-screen and unfocused.
NSApplication.shared.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1920, height: 1080), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = r.web
window.orderBack(nil)
r.start()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 60))
FileHandle.standardError.write("timed out\n".data(using: .utf8)!)
exit(1)
