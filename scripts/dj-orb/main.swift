// Bakes the DJ orb's stills, captures frames and measures what it costs.
// Built by run.sh together with the app's DJOrbRenderer.swift and DJOrb.metal.
//
//   dj-orb bake <Assets.xcassets>      the Reduce Motion / Low Power stills
//   dj-orb frames <dir>                frames 0.5 s apart, playing
//   dj-orb gpu                         GPU time per frame
//   dj-orb run live|calm|paused|still|flipbook   (a window; prints its CPU use)

import MetalKit
import SwiftUI
import UniformTypeIdentifiers

let arguments = Array(CommandLine.arguments.dropFirst())
let mode = arguments.first ?? ProcessInfo.processInfo.environment["ORB_MODE"] ?? "live"

#if os(macOS)
let library = try! DJOrbGPU.device().makeLibrary(
    URL: URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("orb.metallib"))
let gpu = DJOrbGPU(library: library)!
#else
let gpu = DJOrbGPU.shared!
#endif

extension DJOrbGPU {
    static func device() -> MTLDevice { MTLCreateSystemDefaultDevice()! }
}

/// One frame offscreen. Returns the image and the GPU seconds it took.
func render(_ palette: String, _ clock: DJOrbClock, side: Int) -> (CGImage, Double) {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let texture = gpu.device.makeTexture(descriptor: descriptor)!
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.colorAttachments[0].storeAction = .store
    let buffer = gpu.queue.makeCommandBuffer()!
    gpu.encode(clock.uniforms(.named(palette), side: Float(side)), into: pass, buffer: buffer)
    buffer.commit()
    buffer.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    texture.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                        shouldInterpolate: true, intent: .defaultIntent)!
    return (image, buffer.gpuEndTime - buffer.gpuStartTime)
}

func write(_ image: CGImage, to path: String) {
    let destination = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    precondition(CGImageDestinationFinalize(destination), path)
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return s(usage.ru_utime) + s(usage.ru_stime)
}

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return Double(info.phys_footprint) / 1_048_576
}

/// What shipped before: the still, rotating and breathing.
struct Still: View {
    let image: CGImage
    @State private var turn = false
    @State private var breathe = false
    var body: some View {
        Image(decorative: image, scale: 1).resizable()
            .rotationEffect(.degrees(turn ? 360 : 0))
            .scaleEffect(breathe ? 1.015 : 0.98)
            .onAppear {
                withAnimation(.linear(duration: 38).repeatForever(autoreverses: false)) { turn = true }
                withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) { breathe = true }
            }
    }
}

/// The alternative to a live shader: baked frames cycled by Core Animation.
/// Three seconds at 30 fps, without solving the loop seam.
struct Flipbook {
    static let frames: [CGImage] = {
        var clock = DJOrbClock()
        clock.rate = DJOrbClock.lively
        return (0..<90).map { i in
            clock.advance(to: Double(i) / 30, lively: true)
            return render("idle", clock, side: 528).0
        }
    }()

    static func animate(_ layer: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = frames
        animation.calculationMode = .discrete
        animation.duration = 3
        animation.repeatCount = .infinity
        layer.add(animation, forKey: "orb")
    }
}

#if os(macOS)
struct FlipbookView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        Flipbook.animate(view.layer!)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#else
struct FlipbookView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        Flipbook.animate(view.layer)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}
#endif

struct Probe: View {
    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.05, blue: 0.07).ignoresSafeArea()
            Group {
                switch mode {
                case "still": Still(image: render("idle", DJOrbClock(), side: 560).0)
                case "flipbook": FlipbookView()
                case "none": Color.clear
                default: DJOrbSurface(gpu: gpu, palette: "idle", lively: mode == "live", running: mode != "paused")
                }
            }
            .frame(width: 264, height: 264)
        }
        .task {
            // Settle, then average the process CPU over 20 s.
            try? await Task.sleep(for: .seconds(4))
            let (cpu, start, frames) = (cpuSeconds(), CACurrentMediaTime(), DJOrbRenderer.framesDrawn)
            try? await Task.sleep(for: .seconds(20))
            let percent = (cpuSeconds() - cpu) / (CACurrentMediaTime() - start) * 100
            let fps = Double(DJOrbRenderer.framesDrawn - frames) / (CACurrentMediaTime() - start)
            print(String(format: "RESULT %@ cpu=%.2f%% fps=%.1f footprint=%.0fMB", mode, percent, fps, footprintMB()))
            fflush(stdout)
        }
    }
}

switch mode {
#if os(macOS)
case "bake":
    for name in ["idle", "replay", "favourites", "discovery", "onDevice"] {
        write(render(name, DJOrbClock(), side: 560).0, to: "\(arguments[1])/DJOrb-\(name).imageset/orb.png")
    }
case "frames":
    // f: 528 px (the card), m: 112 px (the player bar), 0.5 s apart while playing.
    var clock = DJOrbClock()
    clock.rate = DJOrbClock.lively
    for i in 0...360 {
        clock.advance(to: Double(i) / 30, lively: true)
        guard i % 15 == 0 else { continue }
        for (prefix, side) in [("f", 528), ("m", 112)] {
            write(render("idle", clock, side: side).0, to: String(format: "%@/%@%03d.png", arguments[1], prefix, i))
        }
    }
    for name in ["idle", "replay", "favourites", "discovery", "onDevice"] {
        write(render(name, DJOrbClock(), side: 528).0, to: "\(arguments[1])/p-\(name).png")
        write(render(name, DJOrbClock(), side: 112).0, to: "\(arguments[1])/q-\(name).png")
    }
    // Across the 2π wrap of the flow angle, one 30 fps step each side.
    for (i, x) in [2 * Double.pi - 0.95 / 30, 0, 0.95 / 30].enumerated() {
        clock.angles.x = x
        write(render("idle", clock, side: 528).0, to: "\(arguments[1])/wrap\(i).png")
    }
case "gpu":
    for side in [112, 528] {
        var times: [Double] = []
        var clock = DJOrbClock()
        for i in 0..<300 {
            clock.advance(to: Double(i) / 30, lively: true)
            times.append(render("idle", clock, side: side).1)
        }
        let median = times.sorted()[150] * 1000
        print(String(format: "side %d: %.3f ms per frame, GPU busy %.2f%% at 30 fps, %.2f%% at 20 fps",
                     side, median, median * 3, median * 2))
    }
default:
    // Borderless, far off every display and never activated.
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 300, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: Probe())
    window.orderFrontRegardless()
    Task { try? await Task.sleep(for: .seconds(27)); exit(0) }
    app.run()
#else
default:
    struct ProbeApp: App { var body: some Scene { WindowGroup { Probe() } } }
    ProbeApp.main()
#endif
}
