//  FilmEdgeScanFinish.swift — one scan finish over the engine's encoded ProPhoto pixels.
//
//  Run before the destination transform, Edit's pass and the finished watermarks, including before
//  a full render is kept. The image is deliberately untagged inside CI: the toe's 0.12 and the
//  glow source's 0.55…0.85 are encoded working-space values, not scene-linear exposures. CI
//  must not silently linearise one destination differently from another. No film data is changed.

import CoreGraphics
import CoreImage
import Foundation
#if SPK_ENGINE
import Metal
#endif

final class FilmEdgeScanFinish {
    enum Failure: Error { case kernelUnavailable, imageUnavailable, allocationFailed }

    /// One context for the host's serial render queue; never one per frame or per filter.
    static let shared = FilmEdgeScanFinish()
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(),
                                              .cacheIntermediates: false])

    /// The single implementation for every size and destination. Both blurs and both noise scales
    /// are fractions of the actual canvas, so their relative size stays fixed across render tiers.
    func apply(to image: CIImage, settings: FilmEdgeScan, seed: Int) throws -> CIImage {
        guard settings != .clean else { return image }
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        guard longEdge > 0, !extent.isInfinite, !extent.isNull else { return image }
        guard let highlights = Self.highlights, let finish = Self.finish else { throw Failure.kernelUnavailable }
        guard let bright = highlights.apply(extent: extent, arguments: [image]) else { throw Failure.imageUnavailable }
        let bloom = bright.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: longEdge / 320])
            .cropped(to: extent)
        let look = settings.look
        let softened = look.softnessDivisor > 0
            ? image.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: longEdge / look.softnessDivisor])
                .cropped(to: extent)
            : image
        guard let result = finish.apply(extent: extent, arguments: [image, softened, bloom,
            CIVector(x: extent.minX, y: extent.minY), longEdge / 2600, longEdge / 6,
            Self.offset(seed, 0), Self.offset(seed, 1), look.lift, look.noise, look.glow]) else {
            throw Failure.imageUnavailable
        }
        return result
    }

    /// Where one of the finish's two noises starts for `seed` (`use` 0 the grain, 1 the broad lift): three fractions
    /// from an integer mixer (SplitMix64's), so every bit of the 32-bit seed moves all of them. Twenty bits each: held
    /// exactly in CI's float, with room for the cells' own fractions.
    private static func offset(_ seed: Int, _ use: UInt64) -> CIVector {
        func part(_ i: UInt64) -> CGFloat {
            var z = (UInt64(UInt32(truncatingIfNeeded: seed)) &* 8 &+ use &* 4 &+ i) &+ 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return CGFloat((z ^ (z >> 31)) >> 44) / CGFloat(1 << 20)
        }
        return CIVector(x: part(0), y: part(1), z: part(2))
    }

    private static let highlights = CIColorKernel(source: """
    kernel vec4 scanHighlights(__sample p) {
        float y = dot(p.rgb, vec3(0.28804, 0.71187, 0.00009));
        // Pink edge print lies below white perforations: both must be glow sources.
        return vec4(p.rgb * smoothstep(0.55, 0.85, y), p.a);
    }
    """)

    /// `cellNoise`: one number in 0…1 for a whole-numbered cell, no two cells' alike. Products of small numbers, two
    /// rounds (after D. Hoskins' "hash without sine"), because it runs in 32-bit floats: the usual
    /// `fract(sin(dot(q, …)) * 43758.5453)`, here until 2026-12-26, keeps only the sine's last few bits there, and
    /// its grain ran together into near-vertical streaks over every dark part of the picture, the film and its holes
    /// (the owner, of 明显: 「这个条纹是为什么」): one frequency of its spectrum stood 1,028 times over the mean
    /// where white noise's highest is 17, and a line of it varied 4.9 times as much as white noise's. This one, over
    /// the same 6 sizes and 49 seeds: 17.5 and 1.2, white noise's own (`tools/scan_finish_selftest.swift`).
    private static let cellNoise = """
    float cellNoise(vec2 q, vec3 start) {
        vec3 a = fract(vec3(q.x, q.y, q.x) * vec3(0.1031, 0.1030, 0.0973) + start);
        a += dot(a, a.yzx + 33.33);
        a = fract((a.xxy + a.yzz) * a.zyx);
        a += dot(a, a.yzx + 33.33);
        return fract((a.x + a.y) * a.z);
    }

    """

    #if SCAN_FINISH_SELFTEST
    /// The self-test's broken rule: the noise as it was, which must turn it red.
    nonisolated(unsafe) static var streaks = false
    private static let streaky = CIColorKernel(source: """
    float cellNoise(vec2 q, vec3 start) { return fract(sin(dot(q, vec2(12.9898, 78.233)) + start.x * 850.0) * 43758.5453); }

    """ + scanFinish)
    private static var finish: CIColorKernel? { streaks ? streaky : sound }
    private static let sound = CIColorKernel(source: cellNoise + scanFinish)
    #else
    private static let finish = CIColorKernel(source: cellNoise + scanFinish)
    #endif

    private static let scanFinish = """
    kernel vec4 scanFinish(__sample p, __sample soft, __sample bloom, vec2 origin, float cell, float broadCell,
                          vec3 grainStart, vec3 broadStart, float lift, float noise, float glow) {
        float y = dot(p.rgb, vec3(0.28804, 0.71187, 0.00009));
        float softY = dot(soft.rgb, vec3(0.28804, 0.71187, 0.00009));
        float soften = 1.0 - smoothstep(0.25, 0.55, softY);
        // Include the bright side of a hole's edge, but not its flat white interior.
        soften = max(soften, step(0.9, y) * (1.0 - step(0.85, softY)));
        vec3 rgb = mix(p.rgb, soft.rgb, soften);

        float dark = 1.0 - smoothstep(0.0, 0.12, y);
        vec2 at = destCoord() - origin;
        vec2 q = floor(at / max(cell, 0.0001));
        float n = cellNoise(q, grainStart) - 0.5;

        // Smooth value noise from four corners: very broad variation, without another image/filter.
        vec2 uv = at / max(broadCell, 0.0001);
        vec2 i = floor(uv), f = fract(uv);
        f = f * f * (3.0 - 2.0 * f);
        vec4 corners = vec4(cellNoise(i, broadStart), cellNoise(i + vec2(1.0, 0.0), broadStart),
                            cellNoise(i + vec2(0.0, 1.0), broadStart), cellNoise(i + vec2(1.0, 1.0), broadStart));
        float broad = mix(mix(corners.x, corners.y, f.x), mix(corners.z, corners.w, f.x), f.y);
        float variedLift = lift * (1.0 + 0.3 * (2.0 * broad - 1.0));
        rgb += variedLift * dark * vec3(1.0, 0.99, 0.97) + vec3(noise * dark * n);
        rgb += bloom.rgb * vec3(1.0, 0.93, 0.82) * glow * (1.0 - smoothstep(0.0, 0.5, y));
        return vec4(clamp(rgb, 0.0, 1.0), p.a);
    }
    """

    #if SPK_ENGINE
    /// A new working-space result, before any destination, watermark or full-render cache. The
    /// engine's shared result is never mutated: its negative/checkpoint and a second destination
    /// cannot accidentally acquire the finish. The shared buffer also backs the returned texture.
    func apply(to pixels: RenderedPixels, settings: FilmEdgeScan, seed: Int) throws -> RenderedPixels {
        guard settings != .clean else { return pixels }
        let w = pixels.size.width, h = pixels.size.height, device = pixels.texture.device
        guard w > 0, h > 0 else { return pixels }
        // Read and write the same bitmap convention, including the padded row pitch. A texture →
        // bitmap bridge otherwise risks changing the image's vertical origin. No copy of the input;
        // the incoming result owns its memory until this synchronous render task has completed.
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: pixels.rgba16),
                        count: pixels.rowStridePixels * h * 8, deallocator: .none)
        let image = CIImage(bitmapData: data, bytesPerRow: pixels.rowStridePixels * 8,
                            size: CGSize(width: w, height: h), format: .RGBA16, colorSpace: nil)
        let result = try apply(to: image, settings: settings, seed: seed)
        let alignment = max(256, device.minimumLinearTextureAlignment(for: .rgba16Unorm))
        let rowBytes = (w * 8 + alignment - 1) / alignment * alignment
        guard rowBytes * h <= device.maxBufferLength,
              let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared) else {
            throw Failure.allocationFailed
        }
        let destination = CIRenderDestination(bitmapData: buffer.contents(), width: w, height: h,
                                               bytesPerRow: rowBytes, format: .RGBA16)
        destination.colorSpace = nil
        // A task reports a GPU/render failure: a failed finish must fail this job, not quietly
        // write a black export from an untouched output buffer.
        let task = try context.startTask(toRender: result, to: destination)
        _ = try task.waitUntilCompleted()
        var made = try EdgeOnlyComposite.result(buffer, size: pixels.size, stride: rowBytes)
        made.filmGeometry = pixels.filmGeometry
        made.hdrCurve = pixels.hdrCurve
        return made
    }
    #endif
}
