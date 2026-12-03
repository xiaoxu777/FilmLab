//  DigitalDecode.swift — a frame with Apply Film Emulation off: Apple's own decode, cut, and nothing else.
//
//  The owner, 2026-10-21: "just a on / off switch under film exposure called 'apply film emulation', and
//  if that's toggled off, we simply grey out any film-related features in both develop and edit and the
//  photos goes back to apple stock decode" — "we're already a very good photo editor".
//
//  - **Apple's stock decode**: a RAW through `CIRAWFilter` as Apple sets it (its boost, its tone map, its
//    gamut mapping), with only the frame's white balance and its lens correction asked of it (Core Image's, or where it has none the app's
//    profile of the file, `LensCorrection`); a
//    JPEG or HEIC as its file is, turned upright. Not the engine's linear decode (`RawExposure`), which
//    is made for the film and looks flat without one.
//  - **Cut by the frame's own geometry** (`HostCut`: crop, straighten, turns, flips, Vertical and
//    Horizontal), as the host cuts a film edge's frame, then scaled to the job's canvas.
//  - **Handed over as the engine hands its result**: ProPhoto RGB in its own curve (ROMM: 16× below
//    1/512, 1/1.8 above), 16 bits — what `OutputTransform` reads. So the canvas, Edit, the kept develop,
//    the zoom's full render and an export take it as they take a film's, and the engine never runs.

import CoreImage
import Foundation
import Metal

enum DigitalDecode {
    /// The decoder as a word, for a develop's stamp: Apple's decode changes with the system.
    static let word = "apple " + ProcessInfo.processInfo.operatingSystemVersionString

    /// The file as Apple decodes it, upright: nil where it cannot be read.
    /// `lens`: the frame's lens correction as resolved; nil asks the resolver (`LensResolver.current`).
    static func image(_ url: URL, isRAW: Bool, decode: DecodeSettings, lens: LensResolution? = nil, longEdge: Int? = nil,
                      usedDecoder: ((String) -> Void)? = nil) -> CIImage? {
        guard isRAW else { return CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) }
        if let filter = CIRAWFilter(imageURL: url) {
            LensCorrection.prepare(filter, url: url, decode: decode, coreImageAlways: false, resolution: lens)
            RawExposure.whiteBalance(filter, settings: decode)
            if let image = filter.outputImage, !image.extent.isEmpty, !image.extent.isInfinite {
                usedDecoder?(filter.decoderVersion.rawValue)
                return image
            }
        }
        guard !LibRawDecode.isCancelled,
              let raw = LibRawDecode.prepare(url, settings: decode, longEdge: longEdge, lens: lens) else { return nil }
        usedDecoder?(raw.facts.decoderVersion)
        // Film-off only: a mild contrast curve in CIToneCurve's perceptual space.
        // The helper already applied WB and source exposure; render owns the output transfer.
        return raw.image.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.23),
            "inputPoint2": CIVector(x: 0.5, y: 0.52), "inputPoint3": CIVector(x: 0.75, y: 0.78),
            "inputPoint4": CIVector(x: 1, y: 1),
        ])
    }

    /// The long edge a LibRaw decode of `url` needs for `canvas` after the cut (`geometry`): the picture's whole frame at
    /// the canvas's scale, a little over. Nil (a full decode) where the frame is unknown or the canvas needs all of it.
    /// A 3FR's film-off preview at full size took 2.3 s and 2.27 GB; at half size 0.3–0.4 s.
    static func decodeLongEdge(_ url: URL, geometry: Geometry, canvas: PixelSize) -> Int? {
        let frame = LibRawDecode.appleSize(url) ?? LibRawDecode.header(url).map { ($0.size.width, $0.size.height) }
        guard let frame, frame.0 > 0, frame.1 > 0, canvas.width > 0, canvas.height > 0 else { return nil }
        let size = CGSize(width: frame.0, height: frame.1)
        let out = geometry.isIdentity ? size : HostCut.map(geometry, imageSize: size).size
        guard out.width >= 1, out.height >= 1 else { return nil }
        // Long edge to long edge and short to short: the helper's size may be the sensor's way round.
        let scale = max(CGFloat(max(canvas.width, canvas.height)) / max(out.width, out.height),
                        CGFloat(min(canvas.width, canvas.height)) / min(out.width, out.height))
        let long = max(frame.0, frame.1)
        let need = Int((CGFloat(long) * scale * 1.02).rounded(.up))
        return need >= long ? nil : max(need, 64)
    }

    #if SPK_ENGINE
    /// The frame's 场景 layers, applied in place to the cut frame: RGBA float, linear ProPhoto (ROMM's primaries), rows
    /// tight, `width × height` (`SceneLayerHost.apply`).
    typealias Layers = (_ pixels: MTLBuffer, _ width: Int, _ height: Int) throws -> Void

    /// The frame, cut by `geometry` and scaled to `canvas`, in the engine's result's encoding. With `layers` the cut
    /// frame is made linear first, the layers applied to it, and then encoded as without them.
    static func render(_ url: URL, isRAW: Bool, decode: DecodeSettings, geometry: Geometry, canvas: PixelSize,
                       device: MTLDevice, layers: Layers? = nil, lens: LensResolution? = nil,
                       usedDecoder: ((String) -> Void)? = nil) throws -> RenderedPixels {
        guard let decoded = image(url, isRAW: isRAW, decode: decode, lens: lens,
                                  longEdge: isRAW ? decodeLongEdge(url, geometry: geometry, canvas: canvas) : nil,
                                  usedDecoder: usedDecoder) else {
            if LibRawDecode.isCancelled { throw EngineError.cancelled }
            throw EngineError.failed("The decoder could not read \(url.lastPathComponent)")
        }
        let whole = decoded.extent.integral
        let upright = decoded.transformed(by: .init(translationX: -whole.origin.x, y: -whole.origin.y))
        var cut = geometry.isIdentity ? upright : HostCut.image(upright, by: geometry)
        let box = cut.extent.integral
        cut = cut.transformed(by: .init(translationX: -box.origin.x, y: -box.origin.y))
        let w = max(1, canvas.width), h = max(1, canvas.height)
        // To the canvas exactly: one Lanczos pass, its aspect set so both edges land.
        if box.width > 0, box.height > 0, (Int(box.width) != w || Int(box.height) != h),
           let scale = CIFilter(name: "CILanczosScaleTransform") {
            let sy = CGFloat(h) / box.height, sx = CGFloat(w) / box.width
            scale.setValue(cut.clampedToExtent(), forKey: kCIInputImageKey)
            scale.setValue(sy, forKey: kCIInputScaleKey)
            scale.setValue(sx / sy, forKey: kCIInputAspectRatioKey)
            if let out = scale.outputImage { cut = out }
        }
        cut = cut.cropped(to: CGRect(x: 0, y: 0, width: w, height: h))

        let align = max(device.minimumLinearTextureAlignment(for: .rgba16Unorm), 8)
        let rowBytes = (w * 8 + align - 1) / align * align
        guard let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared) else {
            throw EngineError.resource("no \((rowBytes * h) >> 20) MB for Apple's decode")
        }
        let context = CIContext(mtlDevice: device, options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .highQualityDownsample: true])
        // First row the picture's top, as the engine's result is; about four megapixels a band, each in its
        // own pool (`FrameDecoder.render`): Core Image's y runs upward, so band b (rows r0..<r1) is the
        // image's rows h-r1..<h-r0.
        let romm = CGColorSpace(name: CGColorSpace.rommrgb)!
        // The layers' linear frame, held until the encode below has read it (the picture is made over its bytes).
        var linearFrame: MTLBuffer?
        if let layers {
            // Linear ProPhoto in float, the layers on it, and that picture encoded below as the frame itself would be.
            // 16 B a pixel of the canvas for the while (a 45 MP export: 720 MB), only where a 场景 layer acts.
            guard let linear = CGColorSpaceCreateLinearized(romm),
                  let floats = device.makeBuffer(length: w * h * 16, options: .storageModeShared) else {
                throw EngineError.resource("no \((w * h * 16) >> 20) MB for the scene layers on Apple's decode")
            }
            context.render(cut, toBitmap: floats.contents(), rowBytes: w * 16,
                           bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: linear)
            try layers(floats, w, h)
            let data = Data(bytesNoCopy: floats.contents(), count: w * h * 16, deallocator: .none)
            cut = CIImage(bitmapData: data, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: linear)
            linearFrame = floats
        }
        let bands = max(1, Int((Double(w) * Double(h) / 4_000_000).rounded(.up)))
        for b in 0..<bands {
            autoreleasepool {
                let r0 = h * b / bands, r1 = h * (b + 1) / bands
                context.render(cut, toBitmap: buffer.contents() + r0 * rowBytes, rowBytes: rowBytes,
                               bounds: CGRect(x: 0, y: h - r1, width: w, height: r1 - r0), format: .RGBA16, colorSpace: romm)
            }
        }
        context.clearCaches()
        withExtendedLifetime(linearFrame) {}
        let base = buffer.contents().assumingMemoryBound(to: UInt16.self)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead]
        #if targetEnvironment(simulator)
        d.storageMode = .private
        guard let texture = device.makeTexture(descriptor: d), let queue = device.makeCommandQueue(),
              let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else {
            throw EngineError.resource("no texture for Apple's decode")
        }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: rowBytes, sourceBytesPerImage: rowBytes * h,
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #else
        d.storageMode = .shared
        guard let texture = buffer.makeTexture(descriptor: d, offset: 0, bytesPerRow: rowBytes) else {
            throw EngineError.resource("no texture for Apple's decode")
        }
        #endif
        return RenderedPixels(texture: texture, rgba16: UnsafePointer(base), size: PixelSize(width: w, height: h),
                              rowStridePixels: rowBytes / 8, keep: buffer)
    }
    #endif
}
