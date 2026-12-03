//  EdgeOnlyComposite.swift — lay the film around the upright digital picture, in whole pixels.

import CoreGraphics
import CoreImage
import ImageIO
import Foundation

struct EdgeOnlyComposite: Equatable, Sendable {
    let picture: PixelSize
    let geometry: FilmGeometry
    let rect: CGRect                         // shown canvas, top-left pixel edges
    let sourceCrop: CGRect                   // upright picture pixels exposed through the gate
    let gateRect: CGRect                     // the same crop on the shown canvas, 1:1
    var exactSourceRect: CGRect { rect.offsetBy(dx: sourceCrop.minX - gateRect.minX, dy: sourceCrop.minY - gateRect.minY) }
    var previewOriginal = false
    var standIn: PixelSize { geometry.request.frame }
    var sourceKey: String {
        let size = "\(standIn.width)x\(standIn.height)"
        guard geometry.request.edgeOnlyFit == .fill else { return "edge-only-blank|\(size)" }
        return "edge-only-fill|\(geometry.request.edgeOnlySource)|\(picture)|\(sourceCrop)|\(exposureToCrop)|\(size)"
    }
    static let textureLimit = 16_384

    /// A rectangle wholly inside the opening, in film millimetres. Treat every inward cut as a
    /// strip removed from its nearest side. A shoulder or a punched row can shift the centre.
    static func interior(_ g: FilmGeometry) -> CGRect {
        let gate = CGRect(x: g.gateS0, y: g.gateT0, width: g.gateAlong, height: g.gateAcross)
        let r = g.gateR.max() ?? 0
        var left = gate.minX + r, right = gate.maxX - r
        var top = gate.minY + r, bottom = gate.maxY - r
        for q in g.quads where q.sign < 0 {
            let p = q.pts
            let bounds: CGRect
            if q.sign < -1.5 {
                bounds = CGRect(x: p[0] - p[2], y: p[1] - p[3], width: 2*p[2], height: 2*p[3])
            } else {
                let xs = [p[0], p[2], p[4], p[6]], ys = [p[1], p[3], p[5], p[7]]
                bounds = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!,
                                height: ys.max()! - ys.min()!).insetBy(dx: -q.round, dy: -q.round)
            }
            // Choose the smallest removal that excludes the entire cut (also works for ellipses).
            let depths = [bounds.maxY - gate.minY, gate.maxX - bounds.minX,
                          gate.maxY - bounds.minY, bounds.maxX - gate.minX]
            switch depths.firstIndex(of: depths.min()!) {
            case 0: top = max(top, bounds.maxY)
            case 1: right = min(right, bounds.minX)
            case 2: bottom = min(bottom, bounds.minY)
            default: left = max(left, bounds.maxX)
            }
        }
        left = max(left, g.sLo); right = min(right, g.sHi)
        top = max(top, g.tLo, 0); bottom = min(bottom, g.tHi, g.filmW)
        if g.holed {
            // Includes punch tolerance and the softness of the hole's edge.
            if g.perfRows != 2 { top = max(top, g.perf.edge + g.perfDT + g.perf.across + 0.10) }
            if g.perfRows != 1 { bottom = min(bottom, g.filmW - g.perf.edge + g.perfDT - g.perf.across - 0.10) }
        }
        let soft = g.penumbra + g.roughness
        top += soft + g.wobble[0]; right -= soft + g.wobble[1]
        bottom -= soft + g.wobble[2]; left += soft + g.wobble[3]
        guard left < right, top < bottom else { return .null }
        return CGRect(x: left, y: top, width: right-left, height: bottom-top)
    }

    static func plan(_ request: FilmEdgeRequest, picture: PixelSize) -> Self? {
        guard picture.shortEdge > 0, picture.longEdge <= 1 << 26 else { return nil }
        let along = request.format.alongMM, across = request.format.acrossMM
        let turned = request.turn % 2 != 0
        let w = Double(picture.width), h = Double(picture.height)
        if request.edgeOnlyFit == .fill { return fill(request, picture: picture) }
        var density = max((turned ? h : w) / along, (turned ? w : h) / across, 32 / min(along, across))
        var r = request
        r.date = nil
        for _ in 0..<12 {
            guard density.isFinite, density * max(along, across) < Double(1 << 28) else { return nil }
            r.frame = PixelSize(width: Int((along * density).rounded()), height: Int((across * density).rounded()))
            guard var g = FilmLayout.layout(r, marks: false) else { return nil }
            let safe = interior(g)
            guard !safe.isNull else { return nil }
            let m = g.filmToCanvas, inv = m.inverted()
            let centre = CGPoint(x: safe.midX, y: safe.midY).applying(m)
            let rect = CGRect(x: (centre.x / g.px - w / 2).rounded(), y: (centre.y / g.px - h / 2).rounded(),
                              width: w, height: h)
            let corners = points(rect).map { CGPoint(x: $0.x * g.px, y: $0.y * g.px).applying(inv) }
            let clear = safe.insetBy(dx: g.px, dy: g.px)
            if clear.width > 0, clear.height > 0, corners.allSatisfy({ clear.contains($0) }),
               rect.minX >= 1, rect.minY >= 1, rect.maxX <= Double(g.out.width - 1), rect.maxY <= Double(g.out.height - 1) {
                g.digitalBox = rect
                return Self(picture: picture, geometry: g, rect: rect,
                            sourceCrop: CGRect(origin: .zero, size: rect.size), gateRect: rect)
            }
            let needS = abs(inv.a)*w + abs(inv.c)*h + 5
            let needT = abs(inv.b)*w + abs(inv.d)*h + 5
            density *= max(1.003, needS * g.px / safe.width, needT * g.px / safe.height)
        }
        return nil
    }

    /// Native source pixels determine the density. Zooming the framing takes a smaller crop
    /// and makes a smaller Full canvas; it never enlarges those pixels for the export.
    private static func fill(_ request: FilmEdgeRequest, picture: PixelSize) -> Self? {
        let w = CGFloat(picture.width), h = CGFloat(picture.height)
        let window = request.edgeOnlyWindow ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let aspect = request.format.gateSize(turn: request.turn)
        let ratio = aspect.width / aspect.height
        let cw = max(1, min(w, min(w * window.width, min(1, window.height) * h * ratio).rounded()))
        let ch = max(1, min(h, (cw / ratio).rounded()))
        let crop = CGRect(x: min(w - cw, max(0, (w * window.midX - cw / 2).rounded())),
                          y: min(h - ch, max(0, (h * window.midY - ch / 2).rounded())), width: cw, height: ch)
        var r = request
        r.date = nil
        let turned = !r.turn.isMultiple(of: 2)
        r.frame = PixelSize(width: Int(turned ? ch : cw), height: Int(turned ? cw : ch))
        guard var g = FilmLayout.layout(r, marks: false) else { return nil }
        let m = g.filmToCanvas
        let centre = CGPoint(x: g.gateS0 + g.gateAlong / 2, y: g.gateT0 + g.gateAcross / 2).applying(m)
        let gate = CGRect(x: (centre.x / g.px - cw / 2).rounded(), y: (centre.y / g.px - ch / 2).rounded(),
                          width: cw, height: ch)
        // Inscribe an upright rectangle in the actual tilted safe opening, rounding inwards.
        let safe = interior(g)
        guard safe.width > 2 * g.px, safe.height > 2 * g.px else { return nil }
        let clear = safe.insetBy(dx: g.px, dy: g.px)
        let c = CGPoint(x: clear.midX, y: clear.midY).applying(m)
        let sw = turned ? clear.height : clear.width, sh = turned ? clear.width : clear.height
        let inv = m.inverted()
        let k = min(clear.width / (abs(inv.a) * sw + abs(inv.c) * sh),
                    clear.height / (abs(inv.b) * sw + abs(inv.d) * sh)) / g.px
        let x = ceil(c.x / g.px - sw * k / 2), y = ceil(c.y / g.px - sh * k / 2)
        let box = CGRect(x: x, y: y, width: floor(c.x / g.px + sw * k / 2) - x,
                         height: floor(c.y / g.px + sh * k / 2) - y)
        let rect = box.intersection(gate).intersection(CGRect(x: 0, y: 0, width: g.out.width, height: g.out.height))
        guard !rect.isEmpty else { return nil }
        g.digitalBox = gate
        return Self(picture: picture, geometry: g, rect: rect, sourceCrop: crop, gateRect: gate)
    }

    var visibleSize: PixelSize { PixelSize(width: Int(sourceCrop.width), height: Int(sourceCrop.height)) }

    /// The digital crop in the photo's corrected axes. The placement guide and working render
    /// use this same cut, including its turns, straighten and flips.
    func framing(on photo: Geometry, original: CGSize) -> Geometry {
        guard geometry.request.edgeOnlyFit == .fill else { return photo }
        let w = CGFloat(picture.width), h = CGFloat(picture.height)
        let centre = photo.sourcePoint(forOutput: CGPoint(x: sourceCrop.midX / w, y: sourceCrop.midY / h), imageSize: original)
        let turned = !photo.quarterTurns.isMultiple(of: 2)
        let cw = photo.crop.width * (turned ? sourceCrop.height / h : sourceCrop.width / w)
        let ch = photo.crop.height * (turned ? sourceCrop.width / w : sourceCrop.height / h)
        var placed = photo
        placed.crop = CropRect(x: centre.x - cw / 2, y: centre.y - ch / 2, width: cw, height: ch)
        return placed
    }

    static func fitting(_ r: FilmEdgeRequest, picture: PixelSize, standInLimit: Int = .max,
                        budgetMP: Double = .greatestFiniteMagnitude) -> Self? {
        var size = picture
        for _ in 0..<8 {
            guard let made = plan(r, picture: size) else { return nil }
            let scale = min(Double(standInLimit) / Double(made.standIn.longEdge),
                            sqrt(budgetMP / made.geometry.out.megapixels))
            if scale >= 1 { return made }
            let next = Int((Double(size.longEdge) * scale).rounded(.down))
            guard next > 0, next < size.longEdge else { return nil }
            let reduced = picture.scaled(toLongEdge: next)
            size = PixelSize(width: max(1, reduced.width), height: max(1, reduced.height))
        }
        return nil
    }

    static func points(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }

    /// Normalised engine corners are reported before the host turn. Check all four, in order,
    /// before using our inset. One pixel was reserved all around for registration and rounding.
    func verifiedRect(_ json: String?) -> CGRect? {
        struct Report: Decodable {
            let valid: Bool, canvas_w: Int, canvas_h: Int, mm_per_px: Double, gates: [[Double]]
        }
        let g = geometry
        guard let json, let report = try? JSONDecoder().decode(Report.self, from: Data(json.utf8)),
              report.valid, report.canvas_w == g.canvas.width, report.canvas_h == g.canvas.height,
              abs(report.mm_per_px / g.px - 1) * Double(standIn.longEdge) < 0.1,
              report.gates.count == 1, let quad = report.gates.first, quad.count == 8 else { return nil }
        let gate = CGRect(x: g.gateS0, y: g.gateT0, width: g.gateAlong, height: g.gateAcross)
        let expected = Self.points(gate).map { $0.applying(g.filmToCanvas) }
        var reported: [CGPoint] = []
        for i in expected.indices {
            var x = quad[2*i] * Double(report.canvas_w), y = quad[2*i+1] * Double(report.canvas_h)
            var height = Double(report.canvas_h), width = Double(report.canvas_w)
            for _ in 0..<g.extraTurns { (x, y) = (height - y, x); swap(&height, &width) }
            let sx = x - expected[i].x / g.px, sy = y - expected[i].y / g.px
            guard abs(sx) < 0.5, abs(sy) < 0.5 else { return nil }
            reported.append(CGPoint(x: x, y: y))
        }
        // Use the measured axes for the final containment test. The integer box is shared by
        // thumbnails and export, even when a normalized corner rounds across a half-pixel.
        let origin = reported[0]
        let transform = CGAffineTransform(a: (reported[1].x - origin.x) / gate.width,
                                          b: (reported[1].y - origin.y) / gate.width,
                                          c: (reported[3].x - origin.x) / gate.height,
                                          d: (reported[3].y - origin.y) / gate.height,
                                          tx: origin.x, ty: origin.y)
        let inverse = transform.inverted()
        let safe = Self.interior(g).offsetBy(dx: -gate.minX, dy: -gate.minY)
        guard Self.points(rect).allSatisfy({ safe.contains($0.applying(inverse)) }) else { return nil }
        return rect
    }

    /// Engine input pixel edges → upright crop pixel edges. Undo the scan angle and the last
    /// fractional pixel of registration in the exposure so details meet their 1:1 digital copy.
    var exposureToCrop: CGAffineTransform {
        let g = geometry
        let film = g.vertical ? CGAffineTransform(a: 0, b: -g.px, c: g.px, d: 0,
                                                   tx: g.gateS0, ty: g.gateT0 + g.gateAcross)
                              : CGAffineTransform(a: g.px, b: 0, c: 0, d: g.px, tx: g.gateS0, ty: g.gateT0)
        return film.concatenating(g.filmToCanvas).concatenating(.init(scaleX: 1/g.px, y: 1/g.px))
            .concatenating(.init(translationX: -gateRect.minX, y: -gateRect.minY))
    }

    /// The engine exposed the actual crop through this opening. Keep its physical transition
    /// (soft edge, ears, punches and scan tilt); replace the clear emulsion with digital pixels.
    private func openingMask(transition: Bool) -> CGContext? {
        let g = geometry, gate = gateRect
        guard let mask = CGContext(data: nil, width: Int(gate.width), height: Int(gate.height), bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        mask.translateBy(x: -gate.minX, y: gate.height + gate.minY)
        mask.scaleBy(x: 1, y: -1)
        mask.saveGState()
        mask.scaleBy(x: 1 / g.px, y: 1 / g.px)
        mask.concatenate(g.filmToCanvas)
        let strip = CGRect(x: g.sLo, y: max(0, g.tLo), width: g.sHi - g.sLo, height: min(g.filmW, g.tHi) - max(0, g.tLo))
        let opening = g.gateOpening.cgPath.intersection(CGPath(rect: strip, transform: nil)).subtracting(g.holesPath.cgPath)
        mask.addPath(opening)
        mask.clip()
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(strip)
        // Leave the uncertain outer pixels to the engine and ease into the untouched photo.
        let margin = max(g.px, g.holed ? 0.10 : 0, g.roughness + g.penumbra + (g.wobble.max() ?? 0))
        mask.setLineJoin(.round)
        // The working render applies the transition once. The later ICC paste replaces only
        // its solid interior, leaving that already composited band in the converted canvas.
        for step in (1...8).reversed() where transition || step == 8 {
            mask.setStrokeColor(gray: transition ? CGFloat(step - 1) / 8 : 0, alpha: 1)
            mask.setLineWidth(2 * margin * (1 + CGFloat(step) / 8))
            mask.addPath(opening)
            mask.strokePath()
        }
        mask.restoreGState()
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(rect)
        return mask
    }

    /// Position on an engine row of an upright shown pixel, before the downstream clockwise turn.
    static func enginePixel(x: Int, y: Int, turns: Int, canvas: PixelSize) -> (Int, Int) {
        switch turns {
        case 1: (y, canvas.height - 1 - x)
        case 2: (canvas.width - 1 - x, canvas.height - 1 - y)
        case 3: (canvas.width - 1 - y, x)
        default: (x, y)
        }
    }
}

#if SPK_ENGINE
import Metal

extension EdgeOnlyComposite {
    /// Feed the real edge exposure with the selected part of the digital frame. Only Whole
    /// needs a blank. The engine supplies corner detail beyond the guaranteed exact rectangle.
    func exposure(source: URL, photo: Geometry, decode: DecodeSettings, device: MTLDevice,
                  cancelled: () -> Bool) throws -> DecodedFrame {
        guard geometry.request.edgeOnlyFit == .fill else { return try blank(device: device, cancelled: cancelled) }
        guard !cancelled() else { throw EngineError.cancelled }
        guard let original = DigitalDecode.image(source, isRAW: false, decode: decode),
              let linear = CGColorSpaceCreateLinearized(CGColorSpace(name: CGColorSpace.rommrgb)!) else {
            throw EngineError.failed("Could not decode the picture in the film gate")
        }
        let cut = photo.isIdentity ? original : HostCut.image(original, by: photo)
        let extent = cut.extent.integral
        let scaled = cut.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: .init(scaleX: CGFloat(picture.width) / extent.width, y: CGFloat(picture.height) / extent.height))
        let crop = CGRect(x: sourceCrop.minX, y: CGFloat(picture.height) - sourceCrop.maxY,
                          width: sourceCrop.width, height: sourceCrop.height)
        let upright = scaled.cropped(to: crop).transformed(by: .init(translationX: -crop.minX, y: -crop.minY))
        let w = standIn.width, h = standIn.height, bytes = w * h * 16
        // Core Image's y runs upward at both ends of the top-left placement map.
        let flipCrop = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: crop.height)
        let flipInput = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h))
        let toInput = flipCrop.concatenating(exposureToCrop.inverted()).concatenating(flipInput)
        let input = upright.clampedToExtent().transformed(by: toInput)
        guard standIn.longEdge <= Self.textureLimit, bytes <= device.maxBufferLength,
              let buffer = device.makeBuffer(length: bytes, options: .storageModeShared) else {
            throw EngineError.resource("No memory for the exposed gate")
        }
        let context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false, .highQualityDownsample: true])
        defer { context.clearCaches() }
        let bands = FrameDecoder.bands(width: w, height: h, sourcePixels: nil)
        for b in 0..<bands {
            guard !cancelled() else { throw EngineError.cancelled }
            let first = h * b / bands, end = h * (b + 1) / bands
            autoreleasepool {
                context.render(input, toBitmap: buffer.contents() + first * w * 16, rowBytes: w * 16,
                               bounds: CGRect(x: 0, y: h - end, width: w, height: end - first),
                               format: .RGBAf, colorSpace: linear)
            }
        }
        return DecodedFrame(buffer: buffer, size: standIn, channels: 4)
    }

    func blank(device: MTLDevice, cancelled: () -> Bool) throws -> DecodedFrame {
        let n = standIn.width * standIn.height * 3 * MemoryLayout<Float>.stride
        guard !cancelled() else { throw EngineError.cancelled }
        guard standIn.longEdge <= Self.textureLimit, n <= device.maxBufferLength,
              let buffer = device.makeBuffer(length: n, options: .storageModeShared) else {
            throw EngineError.resource("No memory for the film edge")
        }
        memset(buffer.contents(), 0, n)
        guard !cancelled() else { throw EngineError.cancelled }
        return DecodedFrame(buffer: buffer, size: standIn, channels: 3)
    }

    func insert(_ photo: RenderedPixels, into border: RenderedPixels, report: String?,
                cancelled: () -> Bool) throws -> RenderedPixels {
        defer { withExtendedLifetime((photo, border)) {} }
        guard !cancelled() else { throw EngineError.cancelled }
        guard verifiedRect(report) != nil, border.size == geometry.canvas, photo.size == visibleSize else {
            throw EngineError.failed("Film edge geometry disagrees with the render")
        }
        let device = border.texture.device, canvas = border.size
        let align = max(256, device.minimumLinearTextureAlignment(for: .rgba16Unorm))
        let stride = (canvas.width * 8 + align - 1) / align * align
        let n = stride * canvas.height
        guard n <= device.maxBufferLength, let buffer = device.makeBuffer(length: n, options: .storageModeShared) else {
            throw EngineError.resource("No memory for the finished film edge")
        }
        let dst = buffer.contents()
        for row in 0..<canvas.height {
            if row % 64 == 0, cancelled() { throw EngineError.cancelled }
            memcpy(dst + row * stride, border.rgba16 + row * border.rowStridePixels * 4, canvas.width * 8)
        }
        let fill = geometry.request.edgeOnlyFit == .fill
        let mask = fill ? openingMask(transition: true) : nil
        let coverage = mask?.data?.assumingMemoryBound(to: UInt8.self)
        guard !fill || coverage != nil else { throw EngineError.resource("No memory for the gate opening") }
        defer { withExtendedLifetime(mask) {} }
        let maskStride = mask?.bytesPerRow ?? 0
        let left = Int(gateRect.minX), top = Int(gateRect.minY), turns = geometry.extraTurns
        let pixels = dst.assumingMemoryBound(to: UInt16.self)
        let cw = Int(sourceCrop.width), ch = Int(sourceCrop.height)
        let start = max(0, -left), end = min(cw, geometry.out.width - left)
        let solid = Int(rect.minX) - left ..< Int(rect.maxX) - left
        for row in 0..<ch {
            if row % 32 == 0, cancelled() { throw EngineError.cancelled }
            let y = top + row
            guard y >= 0, y < geometry.out.height else { continue }
            let src = photo.rgba16 + row * photo.rowStridePixels * 4
            func overlay(_ range: Range<Int>) {
                for col in range {
                    let alpha = Int(coverage?[row * maskStride + col] ?? 255)
                    guard alpha > 0 else { continue }
                    let (x, ey) = Self.enginePixel(x: left + col, y: y, turns: turns, canvas: canvas)
                    let d = pixels + ey * (stride / 2) + x * 4, s = src + col * 4
                    if alpha == 255 {
                        memcpy(d, s, 8)
                    } else {
                        for channel in 0..<3 {
                            d[channel] = UInt16((Int(s[channel]) * alpha + Int(d[channel]) * (255 - alpha) + 127) / 255)
                        }
                    }
                }
            }
            if turns == 0, y >= Int(rect.minY), y < Int(rect.maxY) {
                overlay(start..<solid.lowerBound)
                memcpy(dst + y * stride + Int(rect.minX) * 8, src + solid.lowerBound * 4, solid.count * 8)
                overlay(solid.upperBound..<end)
            } else {
                overlay(start..<end)
            }
        }
        let made = try Self.result(buffer, size: canvas, stride: stride)
        guard !cancelled() else { throw EngineError.cancelled }
        return made
    }

    /// Publish the same RGBA16 bytes to CPU and GPU readers, including the simulator’s private texture.
    static func result(_ buffer: MTLBuffer, size canvas: PixelSize, stride: Int) throws -> RenderedPixels {
        let device = buffer.device
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: canvas.width,
                                                          height: canvas.height, mipmapped: false)
        d.usage = .shaderRead
        #if targetEnvironment(simulator)
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d), let queue = device.makeCommandQueue(),
              let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else {
            throw EngineError.resource("No texture for the finished film edge")
        }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: stride * canvas.height,
                  sourceSize: MTLSize(width: canvas.width, height: canvas.height, depth: 1), to: texture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
        guard cmd.status == .completed else { throw EngineError.failed("Film edge copy failed") }
        #else
        d.storageMode = .shared
        guard let texture = buffer.makeTexture(descriptor: d, offset: 0, bytesPerRow: stride) else {
            throw EngineError.resource("No texture for the finished film edge")
        }
        #endif
        return RenderedPixels(texture: texture, rgba16: UnsafePointer(buffer.contents().assumingMemoryBound(to: UInt16.self)),
                              size: canvas, rowStridePixels: stride/8, keep: buffer)
    }
}
#endif

// MARK: - the file: the source's own pixels (round 9, item 11)

extension EdgeOnlyComposite {
    enum PasteFailure: String, Error {
        case canvas = "canvas dimensions differ from the plan"
        case placement = "crop and gate rectangles disagree"
        case source = "cannot read the source image"
        case size = "oriented source dimensions differ from the native plan"
        case colour = "source has no RGB colour space"
        case depth = "unsupported canvas bit depth"
        case raster = "cannot create the native RGB bitmap"
        case mask = "cannot create the gate mask"
    }

    struct Source {
        let image: CGImageSource
        let orientation: Int
        let width, height: Int
        let profileName: String?
        let isRGB: Bool

        init?(_ url: URL) {
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(image, 0, [kCGImageSourceShouldCache: false] as CFDictionary) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0 else { return nil }
            self.image = image
            orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
            (width, height) = (5...8).contains(orientation) ? (h, w) : (w, h)
            isRGB = (props[kCGImagePropertyColorModel] as? String) == (kCGImagePropertyColorModelRGB as String)
            profileName = props[kCGImagePropertyProfileName] as? String
        }

        func matches(_ rect: CGRect) -> Bool { CGFloat(width) == rect.width && CGFloat(height) == rect.height }

        var rgb: CGColorSpace? {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            let space = CGImageSourceCreateImageAtIndex(image, 0, options)?.colorSpace
            return space?.model == .rgb ? space : nil
        }

        func thumbnail(_ longEdge: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(image, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longEdge] as CFDictionary)
        }
    }

    func originalInEdge(_ canvas: CGImage, source: URL, preview: Bool = false) throws -> CGImage {
        guard canvas.width == geometry.out.width, canvas.height == geometry.out.height else { throw PasteFailure.canvas }
        let original = try originalPicture(source: source, bits: canvas.bitsPerComponent, preview: preview)
        return try original.over(canvas)
    }

    func originalPicture(source: URL, bits: Int, preview: Bool) throws -> OriginalPicture {
        var mask: CGImage?
        if geometry.request.edgeOnlyFit == .fill {
            guard let opening = openingMask(transition: false)?.makeImage() else { throw PasteFailure.mask }
            mask = opening
        }
        return try Self.prepare(rect: gateRect, source: source, preview: preview, bits: bits,
                                whole: CGRect(x: 0, y: 0, width: picture.width, height: picture.height), crop: sourceCrop, mask: mask)
    }

    /// A cropped/clip-masked JPEG can take a different chroma decode from the full native draw.
    /// Finish the full draw into ordinary RGB memory before Quartz sees the crop or the gate.
    private static func jpegRaster(_ raw: CGImage, space: CGColorSpace, bits: Int, info: UInt32) throws -> CGImage {
        let stride = raw.width * 4 * (bits / 8)
        let (length, overflow) = stride.multipliedReportingOverflow(by: raw.height)
        guard !overflow, let bytes = NSMutableData(length: length),
              let ctx = CGContext(data: bytes.mutableBytes, width: raw.width, height: raw.height, bitsPerComponent: bits,
                                  bytesPerRow: stride, space: space, bitmapInfo: info) else { throw PasteFailure.raster }
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
        // The provider retains the finished bytes; subsequent crops cannot reopen the JPEG.
        guard let provider = CGDataProvider(data: bytes as CFData),
              let raster = CGImage(width: raw.width, height: raw.height, bitsPerComponent: bits, bitsPerPixel: bits * 4,
                                   bytesPerRow: stride, space: space, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                   decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw PasteFailure.raster }
        return raster
    }

    /// Export preserves samples and the source ICC. The page converts a bounded thumbnail into Display P3.
    static func originalInEdge(_ canvas: CGImage, rect: CGRect, source url: URL, preview: Bool = false,
                               pictureSize: CGSize? = nil, crop: CGRect? = nil, mask: CGImage? = nil) throws -> CGImage {
        let whole = CGRect(origin: .zero, size: pictureSize ?? rect.size)
        let original = try prepare(rect: rect, source: url, preview: preview, bits: canvas.bitsPerComponent,
                                   whole: whole, crop: crop ?? whole, mask: mask)
        return try original.over(canvas)
    }

    private static func prepare(rect: CGRect, source url: URL, preview: Bool, bits: Int,
                                whole: CGRect, crop: CGRect, mask: CGImage?) throws -> OriginalPicture {
        guard rect == rect.integral, rect.width > 0, rect.height > 0, crop == crop.integral,
              crop.size == rect.size, whole.contains(crop) else { throw PasteFailure.placement }
        guard let source = Source(url) else { throw PasteFailure.source }
        guard preview || source.matches(whole) else { throw PasteFailure.size }
        guard bits == 16 || (!preview && bits == 8) else { throw PasteFailure.depth }
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let space: CGColorSpace
        var photo: CGImage
        var orientation = 1
        if preview {
            // The planner and ImageIO can round the shorter edge one pixel apart.
            guard source.isRGB, let p3 = CGColorSpace(name: CGColorSpace.displayP3),
                  let thumb = source.thumbnail(Int(max(whole.width, whole.height))), thumb.colorSpace?.model == .rgb,
                  abs(CGFloat(thumb.width) - whole.width) <= 1, abs(CGFloat(thumb.height) - whole.height) <= 1 else {
                throw PasteFailure.source
            }
            space = p3
            photo = thumb
        } else {
            let jpeg = CGImageSourceGetType(source.image) as String? == "public.jpeg"
            let options = jpeg ? [kCGImageSourceShouldCache: false] as CFDictionary : nil
            guard let raw = CGImageSourceCreateImageAtIndex(source.image, 0, options) else { throw PasteFailure.source }
            guard let rgb = raw.colorSpace, rgb.model == .rgb else { throw PasteFailure.colour }
            space = rgb
            if jpeg {
                photo = try jpegRaster(raw, space: rgb, bits: bits, info: info)
                orientation = source.orientation
            } else if source.orientation == 1 {
                photo = raw
            } else {
                guard let upright = source.thumbnail(max(source.width, source.height)) else { throw PasteFailure.source }
                photo = upright
            }
            let swapped = (5...8).contains(orientation)
            guard (swapped ? photo.height : photo.width) == source.width,
                  (swapped ? photo.width : photo.height) == source.height else { throw PasteFailure.size }
        }
        if preview, photo.width != Int(whole.width) || photo.height != Int(whole.height) {
            guard let scaled = CGContext(data: nil, width: Int(whole.width), height: Int(whole.height), bitsPerComponent: bits,
                                         bytesPerRow: 0, space: space, bitmapInfo: info) else { throw PasteFailure.raster }
            scaled.interpolationQuality = .high
            scaled.setBlendMode(.copy)
            scaled.draw(photo, in: whole)
            guard let fitted = scaled.makeImage() else { throw PasteFailure.raster }
            photo = fitted
        }
        if orientation == 1, crop != whole {
            guard let visible = photo.cropping(to: crop) else { throw PasteFailure.placement }
            photo = visible
        }
        return OriginalPicture(photo: photo, mask: mask, rect: rect, whole: whole, crop: crop,
                               orientation: orientation, space: space, bits: bits, info: info)
    }

    /// A prepared gate can be drawn on a full page or into just its visible tile.
    struct OriginalPicture: Sendable {
        let photo: CGImage
        let mask: CGImage?
        let rect, whole, crop: CGRect
        let orientation: Int
        let space: CGColorSpace
        let bits: Int
        let info: UInt32

        func over(_ canvas: CGImage) throws -> CGImage {
            guard let ctx = CGContext(data: nil, width: canvas.width, height: canvas.height, bitsPerComponent: bits,
                                      bytesPerRow: 0, space: space, bitmapInfo: info) else { throw PasteFailure.raster }
            ctx.setBlendMode(.copy)
            ctx.draw(canvas, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
            draw(in: ctx)
            guard let result = ctx.makeImage() else { throw PasteFailure.raster }
            return result
        }

        // origin is in finished, top-left pixels, step is source pixels per output pixel.
        func draw(in ctx: CGContext, origin: CGPoint = .zero, step: CGFloat = 1) {
            let at = CGRect(x: (rect.minX - origin.x) / step, y: CGFloat(ctx.height) - (rect.maxY - origin.y) / step,
                            width: rect.width / step, height: rect.height / step)
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = step == 1 ? .none : .high
            if let mask { ctx.clip(to: at, mask: mask) }
            if orientation == 1 {
                ctx.draw(photo, in: at)
            } else {
                ctx.clip(to: at)
                ctx.translateBy(x: at.minX, y: at.minY)
                ctx.scaleBy(x: 1 / step, y: 1 / step)
                ctx.translateBy(x: -crop.minX, y: crop.maxY - whole.height)
                ctx.concatenate(CIImage(cgImage: photo).orientationTransform(forExifOrientation: Int32(orientation)))
                ctx.draw(photo, in: CGRect(x: 0, y: 0, width: photo.width, height: photo.height))
            }
        }
    }
}
