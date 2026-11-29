// Signature extraction, independent of UIKit so synthetic images exercise the shipping function on macOS.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FilmLabSignaturePaper {
    struct Source: @unchecked Sendable {
        let image: CGImage
        let originalPNG: Data?
        let luminance: [Float]
        let paper: [Float]
        let transparent: Bool
    }
    struct Result: @unchecked Sendable {
        let image: CGImage
        let png: Data
        /// Bounds in the oriented, downsampled source, top-left origin; also used by the standalone regression.
        let crop: CGRect
    }

    static func load(_ data: Data) -> Source? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = properties?[kCGImagePropertyOrientation] as? Int ?? 1
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let preserve = CGImageSourceGetType(source) as String? == UTType.png.identifier &&
            max(width, height) <= 2400 && orientation == 1
        return prepare(image, originalPNG: preserve ? data : nil)
    }
    static func prepare(_ image: CGImage, originalPNG: Data? = nil) -> Source? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let ctx = context(w, h), let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var luma = [Float](repeating: 0, count: w * h), transparent = false, visible = 0
        for i in luma.indices {
            let a = Float(bytes[i * 4 + 3]) / 255
            if a < 0.98 { transparent = true }
            if a > 0.03 { visible += 1 }
            luma[i] = a > 0 ? (0.2126 * Float(bytes[i * 4]) + 0.7152 * Float(bytes[i * 4 + 1]) + 0.0722 * Float(bytes[i * 4 + 2])) / (255 * a) : 1
        }
        if transparent {
            guard visible >= 8 else { return nil }
            return Source(image: image, originalPNG: originalPNG, luminance: [], paper: [], transparent: true)
        }
        // The border is paper, also for a white-on-dark scan. Invert that scan before the same extraction.
        var border: [Float] = []
        let step = max(1, min(w, h) / 160)
        for x in stride(from: 0, to: w, by: step) { border.append(luma[x]); border.append(luma[(h - 1) * w + x]) }
        for y in stride(from: 0, to: h, by: step) { border.append(luma[y * w]); border.append(luma[y * w + w - 1]) }
        border.sort()
        if border[border.count / 2] < 0.5 { for i in luma.indices { luma[i] = 1 - luma[i] } }
        // Local upper percentile estimates paper without pulling dark strokes into the illumination field.
        // Bilinear interpolation between tile centres removes phone-photo gradients and soft shadows.
        let tile = max(24, max(w, h) / 18), nx = (w + tile - 1) / tile, ny = (h + tile - 1) / tile
        var grid = [Float](repeating: 1, count: nx * ny)
        for gy in 0..<ny { for gx in 0..<nx {
            var histogram = [Int](repeating: 0, count: 256), count = 0
            for y in (gy * tile)..<min(h, (gy + 1) * tile) {
                for x in (gx * tile)..<min(w, (gx + 1) * tile) {
                    histogram[min(255, max(0, Int(luma[y * w + x] * 255)))] += 1; count += 1
                }
            }
            var sum = 0
            for i in 0..<256 { sum += histogram[i]; if sum >= Int(Double(count) * 0.85) { grid[gy * nx + gx] = Float(i) / 255; break } }
        } }
        var paper = [Float](repeating: 1, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let fx = max(0, min(Float(nx - 1), Float(x) / Float(tile) - 0.5))
            let fy = max(0, min(Float(ny - 1), Float(y) / Float(tile) - 0.5))
            let x0 = Int(fx), y0 = Int(fy), x1 = min(nx - 1, x0 + 1), y1 = min(ny - 1, y0 + 1)
            let tx = fx - Float(x0), ty = fy - Float(y0)
            let a = grid[y0 * nx + x0] * (1 - tx) + grid[y0 * nx + x1] * tx
            let b = grid[y1 * nx + x0] * (1 - tx) + grid[y1 * nx + x1] * tx
            paper[y * w + x] = max(0.05, a * (1 - ty) + b * ty)
        } }
        return Source(image: image, originalPNG: nil, luminance: luma, paper: paper, transparent: false)
    }
    static func extract(_ source: Source, strength: Double) -> Result? {
        if source.transparent {
            guard let png = source.originalPNG ?? png(source.image) else { return nil }
            return Result(image: source.image, png: png, crop: CGRect(x: 0, y: 0, width: source.image.width, height: source.image.height))
        }
        let w = source.image.width, h = source.image.height
        guard let ctx = context(w, h), let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let strength = Float(min(1, max(0, strength))), low = 0.20 - strength * 0.16
        let high = low + 0.22 - strength * 0.08
        var alpha = [UInt8](repeating: 0, count: w * h)
        var darkness = [Float](repeating: 0, count: w * h)
        for i in alpha.indices {
            darkness[i] = max(0, 1 - source.luminance[i] / source.paper[i])
            let t = min(1, max(0, (darkness[i] - low) / (high - low)))
            alpha[i] = UInt8((t * t * (3 - 2 * t) * 255).rounded())
        }
        // A soft shadow can be wide and contain thousands of pixels above the crop threshold. Its peak local
        // contrast is still far below real ink. Label 8-connected regions before changing opacity, then require
        // comparable ink contrast and several supported pixels. This retains detached i-dots and one-pixel strokes;
        // neither the largest component alone nor a morphological opening can preserve both.
        let floor = max(low, 0.10)
        var labels = [Int32](repeating: 0, count: w * h)
        var peaks: [Float] = [0], sizes: [Int] = [0]
        var queue: [Int] = []
        for start in alpha.indices where labels[start] == 0 && darkness[start] > floor {
            let label = Int32(peaks.count)
            queue.removeAll(keepingCapacity: true); queue.append(start); labels[start] = label
            var head = 0, peak: Float = 0
            while head < queue.count {
                let i = queue[head]; head += 1
                peak = max(peak, darkness[i])
                let x = i % w, y = i / w
                for yy in max(0, y - 1)...min(h - 1, y + 1) {
                    for xx in max(0, x - 1)...min(w - 1, x + 1) {
                        let next = yy * w + xx
                        if labels[next] == 0, darkness[next] > floor {
                            labels[next] = label; queue.append(next)
                        }
                    }
                }
            }
            peaks.append(peak); sizes.append(queue.count)
        }
        // Ignore isolated hot pixels when determining the ink reference as well as when keeping regions.
        let support = max(3, Int((Double(w * h) * 0.000001).rounded()))
        let inkPeak = peaks.indices.filter { sizes[$0] >= support }.map { peaks[$0] }.max() ?? 0
        let cutoff = max(0.18, inkPeak * 0.55)
        var strong = [Int](repeating: 0, count: peaks.count)
        for i in labels.indices where darkness[i] >= cutoff { strong[Int(labels[i])] += 1 }
        let keep = peaks.indices.map { $0 > 0 && peaks[$0] >= cutoff && strong[$0] >= support }
        var minX = w, minY = h, maxX = -1, maxY = -1, count = 0
        for y in 0..<h { for x in 0..<w {
            let i = y * w + x
            // Keep the original soft alpha at the edge of a retained stroke, including its one-pixel fringe.
            var retained = keep[Int(labels[i])]
            if !retained, labels[i] == 0, alpha[i] > 0 {
                for yy in max(0, y - 1)...min(h - 1, y + 1) {
                    for xx in max(0, x - 1)...min(w - 1, x + 1) where keep[Int(labels[yy * w + xx])] { retained = true }
                }
            }
            let a = retained ? alpha[i] : 0
            bytes[i * 4] = a; bytes[i * 4 + 1] = a; bytes[i * 4 + 2] = a; bytes[i * 4 + 3] = a
            if a > 20 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); count += 1 }
        } }
        guard count >= 8, maxX > minX, maxY > minY, let full = ctx.makeImage() else { return nil }
        let pad = max(3, min(w, h) / 100)
        let bounds = CGRect(x: max(0, minX - pad), y: max(0, minY - pad),
                            width: min(w - 1, maxX + pad) - max(0, minX - pad) + 1,
                            height: min(h - 1, maxY + pad) - max(0, minY - pad) + 1)
        guard let image = full.cropping(to: bounds), let png = png(image) else { return nil }
        return Result(image: image, png: png, crop: bounds)
    }
    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }
    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
