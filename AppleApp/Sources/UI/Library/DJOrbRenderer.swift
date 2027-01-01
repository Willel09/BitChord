// Draws DJOrb.metal into a 30 fps (20 when calm) Metal view. The orb's motion
// is three angles whose speeds ease between playing and resting.
//
// This file has no app dependencies, so scripts/dj-orb/run.sh can compile it
// alone to bake the stills and to measure it.

import MetalKit
import SwiftUI

struct DJOrbPalette: Equatable {
    var deep, main, accent, light: SIMD4<Float>

    private init(_ deep: UInt32, _ main: UInt32, _ accent: UInt32, _ light: UInt32) {
        func rgb(_ hex: UInt32) -> SIMD4<Float> {
            SIMD4(Float(hex >> 16 & 0xff), Float(hex >> 8 & 0xff), Float(hex & 0xff), 255) / 255
        }
        (self.deep, self.main, self.accent, self.light) = (rgb(deep), rgb(main), rgb(accent), rgb(light))
    }

    /// `name` is a `DJSet.Vibe` raw value, or "idle".
    static func named(_ name: String) -> DJOrbPalette {
        switch name {
        case "replay": DJOrbPalette(0x061c5c, 0x1470ff, 0x22dcf5, 0x9a78ff)
        case "favourites": DJOrbPalette(0x46062a, 0xf5186a, 0xff7d5c, 0xd45cff)
        case "discovery": DJOrbPalette(0x043a38, 0x10c98f, 0xb4ee52, 0x28b4ff)
        case "onDevice": DJOrbPalette(0x571303, 0xff7408, 0xffd028, 0xff3868)
        default: DJOrbPalette(0x220a63, 0x7c35fa, 0xf545c0, 0x3fd4ff)
        }
    }

    /// Moves a share of the way to `target`.
    mutating func blend(to target: DJOrbPalette, by share: Float) {
        deep += (target.deep - deep) * share
        main += (target.main - main) * share
        accent += (target.accent - accent) * share
        light += (target.light - light) * share
    }
}

// Matches DJOrbUniforms in DJOrb.metal.
struct DJOrbUniforms {
    var palette: DJOrbPalette
    var angles: SIMD4<Float>
    var side: Float
}

/// Where the orb is in its motion. One per process, so the mini orb and the
/// card agree and nothing jumps when a view is torn down and remade.
struct DJOrbClock {
    /// Radians per second: flow of the liquid, turn of the ball, swell.
    static let lively = SIMD3<Double>(0.95, 0.42, 0.66)
    static let calm = SIMD3<Double>(0.26, 0.11, 0.17)

    /// The start is the frame baked into the stills. Each angle stays below
    /// 2π, so it is as precise after days as it is at launch.
    var angles = SIMD3<Double>(3.17, 4.28, 1.86)
    var rate = calm
    private var last: CFTimeInterval?

    mutating func advance(to now: CFTimeInterval, lively: Bool) {
        // A pause (or another view drawing the same frame) must not jump.
        let step = min(max(now - (last ?? now), 0), 0.1)
        last = now
        rate += ((lively ? Self.lively : Self.calm) - rate) * (1 - exp(-step * 2.5))
        angles += rate * step
        for i in 0..<3 { angles[i] = angles[i].truncatingRemainder(dividingBy: 2 * .pi) }
    }

    func uniforms(_ palette: DJOrbPalette, side: Float) -> DJOrbUniforms {
        DJOrbUniforms(palette: palette,
                      angles: SIMD4(Float(angles.x), Float(angles.y), Float(angles.z), 0),
                      side: side)
    }
}

/// Device and pipeline, built once. Nil where Metal is unavailable.
struct DJOrbGPU {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    static let shared = DJOrbGPU()

    init?(library: MTLLibrary? = nil) {
        guard let device = library?.device ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = library ?? device.makeDefaultLibrary() else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "djOrbVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "djOrbFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
    }

    func encode(_ uniforms: DJOrbUniforms, into pass: MTLRenderPassDescriptor, buffer: MTLCommandBuffer) {
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DJOrbUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }
}

final class DJOrbRenderer: NSObject, MTKViewDelegate {
    private static var clock = DJOrbClock()
    /// Read by scripts/dj-orb to check the frame cap holds.
    private(set) static var framesDrawn = 0

    let gpu: DJOrbGPU
    var lively = false
    private var palette: DJOrbPalette
    private var target: DJOrbPalette

    init(gpu: DJOrbGPU, palette: DJOrbPalette) {
        self.gpu = gpu
        self.palette = palette
        target = palette
    }

    func update(_ view: MTKView, palette: DJOrbPalette, lively: Bool, running: Bool) {
        target = palette
        self.lively = lively
        view.preferredFramesPerSecond = lively ? 30 : 20
        view.isPaused = !running
        // Paused, the view draws only when asked: once to appear, and again
        // when the chapter changes.
        view.enableSetNeedsDisplay = !running
        if !running {
            self.palette = target
            #if os(macOS)
            view.needsDisplay = true
            #else
            view.setNeedsDisplay()
            #endif
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0,
              let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let buffer = gpu.queue.makeCommandBuffer() else { return }
        if !view.isPaused { Self.clock.advance(to: CACurrentMediaTime(), lively: lively) }
        // About 0.85 s to the next chapter's colours.
        palette.blend(to: target, by: view.isPaused ? 1 : 0.1)
        gpu.encode(Self.clock.uniforms(palette, side: Float(view.drawableSize.width)), into: pass, buffer: buffer)
        Self.framesDrawn += 1
        buffer.present(drawable)
        buffer.commit()
    }
}

/// The animated orb. `running: false` holds the current frame and costs nothing.
struct DJOrbSurface {
    let gpu: DJOrbGPU
    let palette: String
    let lively: Bool
    let running: Bool

    func makeCoordinator() -> DJOrbRenderer { DJOrbRenderer(gpu: gpu, palette: .named(palette)) }

    private func makeView(_ renderer: DJOrbRenderer) -> OrbView {
        let view = OrbView(frame: .zero, device: gpu.device)
        view.delegate = renderer
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.framebufferOnly = true
        renderer.update(view, palette: .named(palette), lively: lively, running: running)
        return view
    }

    private func update(_ view: OrbView, _ renderer: DJOrbRenderer) {
        renderer.update(view, palette: .named(palette), lively: lively, running: running)
    }

    /// Never larger than 2x: it looks the same and a 3x phone shades less than half the pixels.
    final class OrbView: MTKView {
        #if os(macOS)
        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            layer?.isOpaque = false
        }
        #else
        override func didMoveToWindow() {
            super.didMoveToWindow()
            isOpaque = false
            isUserInteractionEnabled = false
            if let screen = window?.screen { contentScaleFactor = min(screen.scale, 2) }
        }
        #endif
    }
}

#if os(macOS)
extension DJOrbSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> OrbView { makeView(context.coordinator) }
    func updateNSView(_ view: OrbView, context: Context) { update(view, context.coordinator) }
}
#else
extension DJOrbSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> OrbView { makeView(context.coordinator) }
    func updateUIView(_ view: OrbView, context: Context) { update(view, context.coordinator) }
}
#endif
