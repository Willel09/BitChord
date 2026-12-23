import CoreGraphics
import Foundation

enum LivingArtLoop {
    static let frames = 120
    static let fps: Int32 = 15

    // Two well-separated highlights, never a flare over a flat cover.
    static func highlights(_ image: CGImage) -> [CGPoint] {
        let n = 64
        var pixels = [UInt8](repeating: 0, count: n * n)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                    bytesPerRow: n, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        var candidates: [(CGPoint, Int)] = []
        for y in 6..<58 {
            for x in 6..<58 {
                let i = y * n + x
                let value = Int(pixels[i])
                guard value > 150 else { continue }
                let neighbours = [i-2, i+2, i-2*n, i+2*n].map { Int(pixels[$0]) }
                let contrast = value - neighbours.reduce(0, +) / 4
                if contrast > 42, value >= neighbours.max()! {
                    candidates.append((CGPoint(x: (Double(x)+0.5)/64, y: (Double(y)+0.5)/64), contrast))
                }
            }
        }
        var points: [CGPoint] = []
        for (p, _) in candidates.sorted(by: { $0.1 > $1.1 }) {
            if points.allSatisfy({ hypot(p.x-$0.x, p.y-$0.y) > 0.25 }) { points.append(p) }
            if points.count == 2 { break }
        }
        return points
    }

    static func glints(_ points: [CGPoint], frame: Int, size: CGSize, intensity: Float) -> [Float] {
        var result = [Float](repeating: 0, count: 8)
        for (i, p) in points.prefix(2).enumerated() {
            let distance = abs(frame - (i == 0 ? 32 : 85))
            guard distance < 10 else { continue }
            result[i*4] = Float(p.x * size.width)
            result[i*4+1] = Float(p.y * size.height)
            result[i*4+2] = Float(size.width) * 0.025
            result[i*4+3] = 0.14 * intensity * (1 + cos(.pi * Float(distance) / 10))
        }
        return result
    }
}
