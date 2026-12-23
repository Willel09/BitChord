import AVFoundation
import MetalKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Render only when the system requests video. The player never runs this loop.
actor SystemCoverMovie {
    static let shared = SystemCoverMovie()
    private var jobs: [String: Task<URL?, Never>] = [:]

    @MainActor static var strength: Float? {
        let prefs = UserDefaults.standard
        guard prefs.object(forKey: PlayerArtMotion.enabledKey) as? Bool != false,
              !prefs.bool(forKey: "reduce_animation"), CoverFXPower.allowsEvents else { return nil }
        #if os(iOS)
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        #else
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return nil }
        #endif
        let level = prefs.string(forKey: CoverFXLevel.key).flatMap(CoverFXLevel.init(rawValue:)) ?? .defaultLevel
        return level == .off ? nil : Float(level.intensity)
    }

    func video(data: Data, id: String, tall: Bool, intensity: Float) async -> URL? {
        guard await Self.strength == intensity, !Task.isCancelled else { return nil }
        let key = DiskCache.hashName("living-v1|\(id)|\(tall)|\(intensity)")
        let folder = DiskCache.cachesSubfolder("system-art")
        let url = folder.appendingPathComponent(key + ".mp4")
        if FileManager.default.fileExists(atPath: url.path) {
            DiskCache.touch(url)
            return url
        }
        if let job = jobs[key] { return await job.value }
        let job = Task(priority: .utility) { () -> URL? in
            let temp = folder.appendingPathComponent(".\(key).mp4")
            try? FileManager.default.removeItem(at: temp)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard let image = CanvasPreviewImage.centerCropped(from: data, aspectRatio: tall ? 0.75 : 1),
                  await Self.encode(image, tall: tall, intensity: intensity, to: temp) else { return nil }
            DiskCache.allowLockedPlayback(temp)
            do { try FileManager.default.moveItem(at: temp, to: url) } catch { return nil }
            DiskCache.trimFolder(folder, limitBytes: 32 * 1024 * 1024, keepingPrefix: key)
            return url
        }
        jobs[key] = job
        defer { jobs[key] = nil }
        return await job.value
    }

    static func encode(_ image: CGImage, tall: Bool, intensity: Float, to url: URL) async -> Bool {
        let w = 480, h = tall ? 640 : 480
        let size = CGSize(width: w, height: h)
        var cache: CVMetalTextureCache?
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let kernel = device.makeDefaultLibrary()?.makeFunction(name: "livingArtwork"),
              let pipeline = try? await device.makeComputePipelineState(function: kernel),
              let source = try? await MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: false]),
              CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache,
              let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return false }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h
        ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard let pool = adaptor.pixelBufferPool else { return false }
        let points = LivingArtLoop.highlights(image)
        let deadline = ContinuousClock.now + .seconds(8)
        for frame in 0..<LivingArtLoop.frames {
            if frame % 15 == 0, await strength != intensity { return false }
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline, !Task.isCancelled else { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            var surface: CVMetalTexture?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
                  CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, w, h, 0, &surface) == kCVReturnSuccess,
                  let surface, let target = CVMetalTextureGetTexture(surface),
                  let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { return false }
            var animation = SIMD2<Float>(2 * .pi * Float(frame) / Float(LivingArtLoop.frames), intensity)
            let glints = LivingArtLoop.glints(points, frame: frame, size: size, intensity: intensity)
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(target, index: 1)
            encoder.setBytes(&animation, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
            glints.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }
            encoder.dispatchThreads(.init(width: w, height: h, depth: 1), threadsPerThreadgroup: .init(width: 16, height: 16, depth: 1))
            encoder.endEncoding()
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                command.addCompletedHandler { _ in done.resume() }
                command.commit()
            }
            withExtendedLifetime(surface) {}
            guard command.status == .completed,
                  adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: LivingArtLoop.fps)) else { return false }
        }
        input.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }
}
