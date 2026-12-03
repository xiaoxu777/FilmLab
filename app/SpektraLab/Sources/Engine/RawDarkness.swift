// A new RAW frame that is very dark starts with a gentle 胶片曝光 (film exposure) lift (round 9, raw9; the owner chose
// "导入时自动提亮很暗的", 2026-12-03).
//
// Why: the film is exposed as the file was shot. A stage or night photograph whose film input sits 3–5 EV under 18 %
// grey lands on the film's toe and prints flat and grey (the owner's "索尼没有那么惊艳"). The decode is not wrong; a
// 3FR pushed down 2 EV goes exactly as flat (round9/raw9-report.md).
//
// What: `ImportService.frame` sets `params.exposureCompensationEV` to `lift` for a new RAW frame, nothing else. It is the
// ordinary 胶片曝光 value the person sees and can undo; a frame already made is never measured again, and every frame
// whose film input is not that dark is made exactly as before (lift 0).
//
// The rule: below `threshold`, lift it back toward `threshold`, by at most `cap`, to 0.1 EV. That is at most half of
// what the balanced meter would add for any frame (the meter aims at grey: −m; this is min(2, −2.5 − m) ≤ −m/2 for every
// m < −2.5), so a deliberately dark stage keeps its dark: DSC05445 (−3.5 EV) gets +1.0, a −4.5 EV stage +2.0.
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

enum RawDarkness {
    /// The film input's median, in EV against 18 % grey, under which a new frame is lifted.
    static let threshold = -2.5
    /// The most a new frame is lifted, in EV.
    static let cap = 2.0
    /// The embedded preview's median under which the film input is measured. A camera's preview is never more than
    /// ~0.6 EV brighter than the film input (65 files, Sony, Hasselblad, Canon, Nikon, Fuji, DJI), and often far darker
    /// (its own tone curve), so a preview above this is a frame that is not lifted, for ~20 ms instead of ~150.
    static let screen = -1.5

    /// The 胶片曝光 a new frame of `url` starts with: 0 for every frame that is not very dark. Off the main thread only
    /// (`ImportService.probe`): ~20 ms for the preview, plus ~150 ms for a frame whose preview is dark.
    static func lift(_ url: URL, source: CGImageSource?) -> Double {
        guard !Thread.isMainThread else { return 0 }
        if let preview = previewMedianEV(source), preview >= screen { return 0 }
        guard let median = inputMedianEV(url) else { return 0 }
        return lift(median: median)
    }

    /// The rule alone, for a measured film-input median.
    static func lift(median m: Double) -> Double {
        guard m.isFinite, m < threshold else { return 0 }
        let ev = (min(cap, threshold - m) * 10).rounded() / 10
        return ev >= 0.1 ? ev : 0
    }

    /// The camera's embedded preview (or ImageIO's own, where the file has none), 256 px: its luminance median in EV.
    static func previewMedianEV(_ source: CGImageSource?) -> Double? {
        guard let source, CGImageSourceGetCount(source) > 0 else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceThumbnailMaxPixelSize: 256,
                       kCGImageSourceShouldCache: false] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var px = [Float](repeating: 0, count: w * h * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let drawn: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                      space: space, bitmapInfo: info) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? medianEV(px, count: w * h) : nil
    }

    /// The film input's median as the app decodes a new frame (Core Image's RAW filter with the engine's recipe, or LibRaw's
    /// where Core Image cannot open the file:
    /// the file's baseline, the source offset, nothing boosted), from a 256 px draft. Within ±0.1 EV of LibRaw's
    /// half-size decode on 22 of 23 files (worst 0.32). A draft's scale factor is used: the extent fault it can give
    /// (`RawExposure.scaled`) does not move a median.
    static func inputMedianEV(_ url: URL) -> Double? {
        appleMedianEV(url) ?? libRawMedianEV(url)
    }

    private static func appleMedianEV(_ url: URL) -> Double? {
        autoreleasepool {
            guard let filter = CIRAWFilter(imageURL: url) else { return nil }
            RawExposure.recipe(filter, settings: DecodeSettings())
            let long = max(filter.nativeSize.width, filter.nativeSize.height)
            guard long > 0 else { return nil }
            filter.isDraftModeEnabled = true
            filter.scaleFactor = Float(min(1, 256 / long))
            guard let image = filter.outputImage, let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
            let e = image.extent.integral
            guard !e.isInfinite, !e.isEmpty, e.width * e.height <= 1_000_000 else { return nil }
            let w = Int(e.width), h = Int(e.height)
            var px = [Float](repeating: 0, count: w * h * 4)
            context.render(image, toBitmap: &px, rowBytes: w * 16, bounds: e, format: .RGBAf, colorSpace: space)
            return medianEV(px, count: w * h)
        }
    }

    /// A RAW Core Image cannot develop (a Phase One IIQ, some Fuji GFX files): the app's own LibRaw develop at half size,
    /// the same exposure as its film input (`LibRawDecode.decode`), reduced to 256 px. Only reached for a frame whose
    /// preview is already dark (`lift`): 0.3–1 s, off the main thread.
    private static func libRawMedianEV(_ url: URL) -> Double? {
        autoreleasepool {
            guard let decoded = LibRawDecode.decode(url, settings: DecodeSettings(), half: true),
                  let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else { return nil }
            let whole = decoded.image.extent.integral
            let long = max(whole.width, whole.height)
            guard !whole.isInfinite, long > 0 else { return nil }
            let k = min(1, 256 / long)
            let image = decoded.image.samplingLinear()
                .transformed(by: CGAffineTransform(translationX: -whole.origin.x, y: -whole.origin.y).scaledBy(x: k, y: k))
            let w = max(1, Int((whole.width * k).rounded(.down))), h = max(1, Int((whole.height * k).rounded(.down)))
            var px = [Float](repeating: 0, count: w * h * 4)
            context.render(image, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                           format: .RGBAf, colorSpace: space)
            return medianEV(px, count: w * h)
        }
    }

    private static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                                     .cacheIntermediates: false, .name: "RawDarkness"])

    /// Median Rec. 709 luminance of linear RGBA floats, in EV against 0.18.
    private static func medianEV(_ px: [Float], count: Int) -> Double? {
        guard count > 0 else { return nil }
        var y = [Float](repeating: 0, count: count)
        for i in 0..<count { y[i] = 0.2126 * px[i * 4] + 0.7152 * px[i * 4 + 1] + 0.0722 * px[i * 4 + 2] }
        y.sort()
        return log2(max(Double(y[count / 2]), 1e-7) / 0.18)
    }
}
