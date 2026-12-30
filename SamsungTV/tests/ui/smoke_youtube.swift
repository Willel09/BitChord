// Live YouTube smoke test (needs the internet; no account): loads the TV app in an offscreen 1920x1080 WKWebView (WebKit, like Tizen's
// web engine family), drives it with remote key events and prints JSON results.
// Usage: swift smoke_youtube.swift <app/index.html> <output dir>
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 3 else { FileHandle.standardError.write("usage: smoke_youtube.swift index.html outdir\n".data(using: .utf8)!); exit(2) }
let indexURL = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2])

final class Runner: NSObject, WKNavigationDelegate {
    let web: WKWebView
    var results: [String: Any] = [:]
    var steps: [(String, String, Double)] = []  // (name, script, wait seconds after)

    override init() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        // Tizen lets a packaged app call any host in its access policy; WebKit needs this for the same.
        config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        let seed = "try { localStorage.clear(); } catch (e) {}\n" +
            // Never make a sound on the computer running the test.
            "(function () { var play = HTMLMediaElement.prototype.play; HTMLMediaElement.prototype.play = function () { this.muted = true; this.volume = 0; return play.apply(this, arguments); }; })();\n" +
            "window.__errors = []; window.addEventListener('error', function (e) { window.__errors.push(String(e.message)); });"
        config.userContentController.addUserScript(WKUserScript(source: seed, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1920, height: 1080), configuration: config)
        super.init()
        web.customUserAgent = "Mozilla/5.0 (SMART-TV; LINUX; Tizen 6.0) AppleWebKit/537.36 (KHTML, like Gecko) 76.0.3809.146/6.0 TV Safari/537.36"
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
    step("shot:yt-setup", "return { focus: focused() };"),
    step("signin", "document.querySelector('[data-key=\"setup-youtube\"]').click(); return true;", wait: 6),
    step("shot:yt-code", "return { url: document.getElementById('yt-url').textContent, codeLength: document.getElementById('yt-code').textContent.length, visible: !document.getElementById('yt-code-box').hidden, status: document.getElementById('yt-status').textContent };"),
    step("browse", "document.querySelector('[data-key=\"setup-browse\"]').click(); return true;", wait: 6),
    step("shot:yt-home", "return { shelves: document.querySelectorAll('.shelf').length, cards: document.querySelectorAll('.card').length, albumsNavHidden: document.querySelector('#rail [data-view=albums]').hidden, focus: focused(), message: (document.querySelector('.empty-state') || {}).textContent || null };"),
    step("seedBitChord", "var st = JSON.parse(localStorage.getItem('bitchord.tv.settings.v1') || '{}'); return true;", wait: 0.2),
    step("library", "document.querySelector('#rail [data-view=playlists]').click(); return true;", wait: 2),
    step("shot:yt-library", "return (document.querySelector('.empty-state h2') || {}).textContent || null;"),
    step("navSearch", "document.querySelector('#rail [data-view=search]').click(); return true;", wait: 1),
    step("type", "var i = document.getElementById('search-input'); i.value = 'daft punk get lucky'; i.dispatchEvent(new Event('input')); return true;", wait: 5),
    step("shot:yt-search", "return { rows: document.querySelectorAll('#search-results .row').length, first: (document.querySelector('#search-results .row-title') || {}).textContent || null };"),
    step("hook", "window.__log = []; var p = HTMLMediaElement.prototype.play; HTMLMediaElement.prototype.play = function () { var a = this; return p.call(a).catch(function (e) { window.__log.push([e.name, e.message, a.error && a.error.code, a.readyState, a.networkState, (a.src.match(/itag=([0-9]+)/) || [])[1]]); throw e; }); }; return true;", wait: 0.2),
    step("play", "document.querySelector('#search-results .row-main').click(); return true;", wait: 7),
    step("playing", "var a = document.getElementById('audio'); return { muted: a.muted, host: a.src.split('/')[2] || '', paused: a.paused, time: a.currentTime, duration: isFinite(a.duration) ? a.duration : -1, state: document.getElementById('np-kicker').textContent, toast: document.getElementById('toast').textContent, title: document.getElementById('bar-title').textContent };", wait: 0.3),
    step("next", "key(10233); return true;", wait: 6),
    step("afterNext", "var a = document.getElementById('audio'); return { paused: a.paused, time: a.currentTime, title: document.getElementById('bar-title').textContent };"),
    step("previous", "document.getElementById('audio').currentTime = 0; key(10232); return true;", wait: 5),
    step("afterPrevious", "var a = document.getElementById('audio'); return { paused: a.paused, title: document.getElementById('bar-title').textContent };"),
    step("shuffle", "document.querySelector('[data-key=\"bar-shuffle\"]').click(); return document.querySelector('[data-key=\"bar-shuffle\"]').classList.contains('on');", wait: 0.5),
    step("seek", "var a = document.getElementById('audio'); a.currentTime = 150; return true;", wait: 4),
    step("afterSeek", "var a = document.getElementById('audio'); return { paused: a.paused, time: a.currentTime };"),
    step("list", "var s = new BC.Settings({ getItem: function () { return null; }, setItem: function () {} }); var y = new BC.YouTube({ store: s }); window.__pl = null; y.playlist('PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i').then(function (p) { window.__pl = { title: p.title, songs: p.tracks.length, first: p.tracks[0] }; }, function (e) { window.__pl = e.message; }); return true;", wait: 8),
    step("playlist", "return window.__pl;"),
    step("playLog", "return window.__log;"),
    step("nearEnd", "var a = document.getElementById('audio'); window.__before = document.getElementById('bar-title').textContent; window.__ev = []; window.__tu = []; a.addEventListener('timeupdate', function () { if (window.__tu.length < 60) window.__tu.push(Math.round(a.currentTime * 10) / 10); }); var t0 = Date.now(); ['seeking','seeked','playing','pause','ended','error','emptied','waiting','stalled'].forEach(function (n) { a.addEventListener(n, function () { window.__ev.push([(Date.now() - t0) / 1000, n, Math.round(a.currentTime), document.getElementById('bar-title').textContent.slice(0, 20), document.getElementById('np-kicker').textContent]); }); }); a.currentTime = a.duration / 2 - 4; return { before: window.__before, at: a.currentTime || 0, reported: a.duration || -1 };", wait: 12),
    step("afterEnd", "var a = document.getElementById('audio'); return { title: document.getElementById('bar-title').textContent, changed: document.getElementById('bar-title').textContent !== window.__before, paused: a.paused, time: a.currentTime, toast: document.getElementById('toast').textContent, kicker: document.getElementById('np-kicker').textContent, events: window.__ev, updates: window.__tu.slice(0, 40), total: document.getElementById('np-total') && document.getElementById('np-total').textContent };"),
    step("wake", "return 1;", wait: 6),
    step("nextPlays", "var a = document.getElementById('audio'); return { title: document.getElementById('bar-title').textContent, paused: a.paused, time: a.currentTime, kicker: document.getElementById('np-kicker').textContent };"),
    step("fakeSignIn", "var Y = BC.YouTube.prototype, P = 'PL4fGSI1pDJn6puJdseH2Rt9sMvt9E2M4i'; Y.signedIn = function () { return true; }; Y._tv = function (e, b) { var self = this; if (b.browseId === 'FEplaylist_aggregation') { return Promise.resolve({ items: ['Gym', 'Summer', 'Chill'].map(function (n, i) { return { tileRenderer: { contentType: 'TILE_CONTENT_TYPE_PLAYLIST', contentId: 'x' + i, metadata: { tileMetadataRenderer: { title: { simpleText: n } } } } }; }) }); } if (b.browseId === 'VLLM') { b = { browseId: 'VL' + P }; } return self._post('tv', e, b); }; document.querySelector('#rail [data-view=playlists]').click(); return true;", wait: 9),
    step("shot:yt-signed-library", "return { playlists: document.querySelectorAll('.card').length, songs: document.querySelectorAll('.list .row').length };"),
    step("signedHome", "document.querySelector('#rail [data-view=home]').click(); return true;", wait: 7),
    step("shot:yt-signed-home", "return { quicks: document.querySelectorAll('.quick').length };"),
    step("errors", "return window.__errors;"),
]
// Media only advances in a view that is in a window; keep it off-screen and unfocused.
NSApplication.shared.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1920, height: 1080), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = r.web
window.orderBack(nil)
r.start()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 200))
FileHandle.standardError.write("timed out\n".data(using: .utf8)!)
exit(1)
