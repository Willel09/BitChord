// Offscreen, muted 1920x1080 WKWebView driven by JSON lines on stdin.
// {"js": "...", "wait": 0.3, "shot": "/path.png"} -> {"value": ...} on stdout.
// usage: driver <index.html> <seed.js> [user agent]
import AppKit
import WebKit

let args = CommandLine.arguments
let indexURL = URL(fileURLWithPath: args[1])
let seed = try! String(contentsOfFile: args[2], encoding: .utf8)

final class Driver: NSObject, WKNavigationDelegate {
    let web: WKWebView
    var loaded = false
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        config.setValue(true, forKey: "allowUniversalAccessFromFileURLs")
        config.userContentController.addUserScript(WKUserScript(source: seed, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1920, height: 1080), configuration: config)
        super.init()
        // Mute the whole page at engine level, before anything loads.
        let sel = NSSelectorFromString("_setPageMuted:")
        guard web.responds(to: sel) else { FileHandle.standardError.write("cannot mute, abort\n".data(using: .utf8)!); exit(3) }
        typealias Fn = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(web.method(for: sel), to: Fn.self)(web, sel, 1)
        if args.count > 3 { web.customUserAgent = args[3] }
        web.navigationDelegate = self
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded = true }

    func reply(_ obj: [String: Any]) {
        let data = try! JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed])
        FileHandle.standardOutput.write(data + "\n".data(using: .utf8)!)
    }

    func handle(_ cmd: [String: Any], done: @escaping () -> Void) {
        let js = cmd["js"] as? String ?? "null"
        let wait = cmd["wait"] as? Double ?? 0
        web.evaluateJavaScript(js) { value, error in
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                var out: [String: Any] = [:]
                if let e = error as NSError? { out["error"] = "\(e.userInfo["WKJavaScriptExceptionMessage"] ?? e.localizedDescription)" }
                out["value"] = value ?? NSNull()
                guard let shot = cmd["shot"] as? String else { self.reply(out); done(); return }
                let cfg = WKSnapshotConfiguration()
                cfg.afterScreenUpdates = true
                self.web.takeSnapshot(with: cfg) { image, _ in
                    if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1920, pixelsHigh: 1080, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                        NSGraphicsContext.current!.cgContext.draw(cg, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
                        NSGraphicsContext.restoreGraphicsState()
                        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: shot))
                    } else { out["error"] = "snapshot failed" }
                    self.reply(out); done()
                }
            }
        }
    }
}

NSApplication.shared.setActivationPolicy(.prohibited)
let d = Driver()
let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1920, height: 1080), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = d.web
window.orderBack(nil)
d.web.loadFileURL(indexURL, allowingReadAccessTo: indexURL.deletingLastPathComponent())

DispatchQueue.global().async {
    while let line = readLine() {
        guard let cmd = (try? JSONSerialization.jsonObject(with: line.data(using: .utf8)!)) as? [String: Any] else { continue }
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { d.handle(cmd) { sem.signal() } }
        sem.wait()
    }
    exit(0)
}
RunLoop.main.run()
