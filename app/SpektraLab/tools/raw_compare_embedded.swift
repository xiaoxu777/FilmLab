// Standalone entry point compiled with the same production decode sources as libraw_decode_check.
import CoreImage
import Foundation
import ImageIO
import Metal
import SwiftUI
import UniformTypeIdentifiers

extension Color { init(hexString: String) { self = .gray } }

private struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private struct Size: Encodable {
    let width: Int, height: Int
    var aspect: Double { Double(width) / Double(height) }
    init(_ w: Int, _ h: Int) { width = w; height = h }
    var bounded: Size {
        let scale = min(1, Double(edge)/Double(max(width,height)))
        return Size(max(1,Int((Double(width)*scale).rounded())), max(1,Int((Double(height)*scale).rounded())))
    }
    init(_ image: CIImage) { self.init(Int(image.extent.width.rounded()), Int(image.extent.height.rounded())) }
}

// Canon stills can carry a full-resolution JPEG track in addition to PRVW and THMB.
// Only follow bounded container boxes and single-sample offsets. Never search the
// entropy-coded sensor data for a JPEG signature (many raw tiles are themselves JPEG).
private struct JPEGPart {
    let offset: Int, length: Int, source: String
}

private func embeddedParts(_ data: Data, ext: String) -> [JPEGPart] {
    func uint(_ at: Int, _ bytes: Int) -> Int? {
        guard at >= 0, at <= data.count - bytes else { return nil }
        var value: UInt64 = 0
        for i in at..<at + bytes { value = value << 8 | UInt64(data[i]) }
        return Int(exactly: value)
    }
    if data.starts(with: "FUJIFILMCCD-RAW ".utf8), let o = uint(84, 4), let n = uint(88, 4) {
        return [JPEGPart(offset: o, length: n, source: "RAF header JPEG")]
    }
    if let tiff = LensProfileReader.TIFF(data: data) {
        var parts: [JPEGPart] = []
        for ifd in tiff.ifds {
            func field(_ tag: Int) -> Int? { ifd.entries[tag].flatMap(tiff.uint) }
            if let o = field(0x201), let n = field(0x202) {
                parts.append(JPEGPart(offset: o, length: n, source: "TIFF \(ifd.path) JPEGInterchangeFormat"))
            }
            // Canon CR2 IFD0 can omit PhotometricInterpretation but explicitly
            // declares three BitsPerSample entries. Never admit its single-plane raw strip.
            let colourStrip = [2, 6].contains(field(0x106)) || (field(0x106) == nil && ifd.entries[0x102]?.count == 3)
            if [6, 7].contains(field(0x103)), colourStrip,
               ifd.entries[0x111]?.count == 1, ifd.entries[0x117]?.count == 1,
               let o = field(0x111), let n = field(0x117) {
                parts.append(JPEGPart(offset: o, length: n, source: "TIFF \(ifd.path) JPEG strip"))
            }
        }
        return parts
    }
    guard ext == "cr3" else { return [] }
    var parts: [JPEGPart] = []
    func boxes(_ range: Range<Int>, depth: Int) {
        guard depth < 10 else { return }
        var pos = range.lowerBound
        var sampleSize: Int?, sampleOffset: Int?
        while pos <= range.upperBound - 8, let short = uint(pos, 4) {
            let kind = String(decoding: data[pos+4..<pos+8], as: UTF8.self)
            let header = short == 1 ? 16 : 8
            let size = short == 1 ? uint(pos+8, 8) : (short == 0 ? range.upperBound-pos : short)
            guard let size, size >= header, size <= range.upperBound-pos else { break }
            let start = pos+header, end = pos+size
            switch kind {
            case "moov", "trak", "mdia", "minf", "stbl":
                boxes(start..<end, depth: depth+1)
            case "uuid" where end-start >= 16:
                let id = data[start..<start+16].map { String(format: "%02x", $0) }.joined()
                if id == "85c0b687820f11e08111f4ce462b6a48" {
                    boxes(start+16..<end, depth: depth+1)
                } else if id == "eaf42b5e1c984b88b9fbb7dc406e4d16", end-start >= 24 {
                    boxes(start+24..<end, depth: depth+1)
                }
            case "PRVW" where end-start >= 16, "THMB" where end-start >= 16:
                parts.append(JPEGPart(offset: start+16, length: end-start-16, source: "CR3 \(kind)"))
            case "stsz" where end-start >= 12 && uint(start+8,4) == 1:
                let fixed = uint(start+4,4)
                sampleSize = fixed == 0 && end-start >= 16 ? uint(start+12,4) : fixed
            case "co64", "stco":
                let bytes = kind == "co64" ? 8 : 4
                if end-start >= 8+bytes, uint(start+4,4) == 1 { sampleOffset = uint(start+8,bytes) }
            default: break
            }
            pos = end
        }
        if let o = sampleOffset, let n = sampleSize {
            parts.append(JPEGPart(offset: o, length: n, source: "CR3 JPEG track sample"))
        }
    }
    boxes(0..<data.count, depth: 0)
    return parts
}

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
private let edge = 1024
private let ci: CIContext? = CIContext(options: [.cacheIntermediates: false,
                                      .useSoftwareRenderer: MTLCreateSystemDefaultDevice() == nil,
                                      .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
private func props(_ src: CGImageSource?) -> [CFString: Any] {
    guard let src else { return [:] }
    return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
}
private func dimensions(_ p: [CFString: Any]) -> Size? {
    guard let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
          w > 0, h > 0 else { return nil }
    return Size(w,h)
}
private struct Preview {
    let image: CGImage, original: Size, oriented: Size, source: String, orientation: Int
}

// A gain-map JPEG's first scan is the camera's SDR rendition. In a headless
// process ImageIO can silently draw it as solid black while interpreting MPF.
// Remove auxiliary descriptors before opening this rendition. Preserve the ICC
// profile and Adobe colour-transform marker, and take orientation from the
// unmodified metadata. No scan data is decoded, regenerated or synthesized here.
private func standaloneSDR(_ jpeg: Data) -> Data? {
    var pos = 2, segments: [Range<Int>] = []
    var hasMPF = false
    while pos+4 <= jpeg.count, jpeg[pos] == 255 {
        let marker = jpeg[pos+1]
        if marker == 0xda {
            guard hasMPF else { return nil }
            var primary = Data(jpeg.prefix(2))
            for segment in segments { primary.append(jpeg[segment]) }
            primary.append(jpeg[pos...])
            return primary
        }
        let length = Int(jpeg[pos+2])*256 + Int(jpeg[pos+3])
        guard length >= 2, length <= jpeg.count-pos-2 else { break }
        let end = pos+2+length
        let payload = jpeg[pos+4..<end]
        if marker == 0xe2 && payload.starts(with: [77,80,70,0]) { hasMPF = true }
        if !(0xe0...0xef).contains(marker) || marker == 0xee ||
            (marker == 0xe2 && payload.starts(with: "ICC_PROFILE\0".utf8)) {
            segments.append(pos..<end)
        }
        pos = end
    }
    return nil
}

private func embedded(_ url: URL, raw: CGImageSource?, orientation: Int) throws -> Preview? {
    let data = try Data(contentsOf: url, options: .alwaysMapped)
    var largest: (src: CGImageSource, bytes: Data, size: Size, name: String, orientation: Int)?
    for part in embeddedParts(data, ext: url.pathExtension.lowercased()) {
        guard part.offset >= 0, part.length >= 4, part.length <= data.count,
              part.offset <= data.count-part.length, data[part.offset] == 255, data[part.offset+1] == 216 else { continue }
        let bytes = data.subdata(in: part.offset..<part.offset+part.length)
        guard let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(src) as String? == UTType.jpeg.identifier else { continue }
        let p = props(src)
        guard let size = dimensions(p) else { continue }
        if let last = largest, last.size.width * last.size.height >= size.width * size.height { continue }
        largest = (src, bytes, size, part.source, p[kCGImagePropertyOrientation] as? Int ?? orientation)
    }
    let only: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: false,
                                 kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                                 kCGImageSourceCreateThumbnailWithTransform: false]
    let fallback = raw.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, only as CFDictionary) }
    let bitmap: CGImage, size: Size, name: String, turn: Int
    if let jpeg = largest, jpeg.size.width*jpeg.size.height >= (fallback.map { $0.width*$0.height } ?? 0) {
        let primary = standaloneSDR(jpeg.bytes)
        let src = primary.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) } ?? jpeg.src
        // This source contains only the extracted JPEG. Decode the JPEG itself, never a RAW or its Exif thumbnail.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                          kCGImageSourceThumbnailMaxPixelSize: edge]
        guard let im = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw Failure("ImageIO could not decode the embedded JPEG from \(jpeg.name)")
        }
        (bitmap, size, name, turn) = (im, jpeg.size, jpeg.name + (primary == nil ? "" : " (MPF primary SDR JPEG)"), jpeg.orientation)
    } else if let im = fallback {
        (bitmap, size, name, turn) = (im, Size(im.width, im.height), "ImageIO embedded-only thumbnail", orientation)
    } else { return nil }
    let reduced = try Raster(bitmap, target: Size(bitmap.width,bitmap.height).bounded)
    return Preview(image: try reduced.oriented(turn).cgImage(), original: size,
                   oriented: (5...8).contains(turn) ? Size(size.height,size.width) : size, source: name, orientation: turn)
}

// Metrics are computed from the same top-down sRGB bytes written to the PNG.
// Render each full-size decoder outcome once, reduce in linear light, then register the two small views.
private func display(_ image: CIImage) throws -> CGImage {
    guard let ci else { throw Failure("CIContext(options:) returned nil") }
    let small = RawExposure.scaled(image, toLongEdge: edge)
    guard let cg = ci.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: sRGB,
                                    deferred: false) else { throw Failure("CIContext.createCGImage returned nil") }
    return cg
}

private struct Raster {
    let size: Size
    let bytes: [UInt8]
    init(_ cg: CGImage, target: Size) throws {
        size = target
        let w = target.width, h = target.height
        var data = [UInt8](repeating: 0, count: w*h*4)
        try data.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 4*w, space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw Failure("Could not create sRGB comparison bitmap") }
            let scale = max(CGFloat(w)/CGFloat(cg.width), CGFloat(h)/CGFloat(cg.height))
            let sw = CGFloat(cg.width)*scale, sh = CGFloat(cg.height)*scale
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: (CGFloat(w)-sw)/2, y: (CGFloat(h)-sh)/2, width: sw, height: sh))
        }
        bytes = data
    }

    private init(size: Size, bytes: [UInt8]) { self.size = size; self.bytes = bytes }
    func oriented(_ exif: Int) -> Raster {
        guard (2...8).contains(exif) else { return self }
        let w = size.width, h = size.height
        let output = exif >= 5 ? Size(h,w) : size
        var rotated = bytes
        for y in 0..<h { for x in 0..<w {
            let point: (Int,Int)
            switch exif {
            case 2: point = (w-1-x,y)
            case 3: point = (w-1-x,h-1-y)
            case 4: point = (x,h-1-y)
            case 5: point = (y,x)
            case 6: point = (h-1-y,x)
            case 7: point = (h-1-y,w-1-x)
            default: point = (y,w-1-x)
            }
            let src = 4*(y*w+x), dst = 4*(point.1*output.width+point.0)
            for c in 0..<4 { rotated[dst+c] = bytes[src+c] }
        } }
        return Raster(size: output, bytes: rotated)
    }

    func cgImage() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let im = CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: size.width*4, space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw Failure("Could not create sRGB image") }
        return im
    }

    func write(_ url: URL) throws {
        let im = try cgImage()
        let png = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure("Could not create PNG at \(url.path)") }
        CGImageDestinationAddImage(dest, im, nil)
        guard CGImageDestinationFinalize(dest) else { throw Failure("Could not finalize \(url.path)") }
        try (png as Data).write(to: url)
    }

    static let linear: [Double] = (0...255).map { i in
        let x = Double(i)/255
        return x <= 0.04045 ? x/12.92 : pow((x+0.055)/1.055, 2.4)
    }

    func measure() -> Metrics {
        var m = Metrics()
        var ySum = 0.0, redRatio = 0.0, blueRatio = 0.0, magenta = 0.0
        var white = 0, black = 0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let r = Self.linear[Int(bytes[i])], g = Self.linear[Int(bytes[i+1])], b = Self.linear[Int(bytes[i+2])]
            let y = 0.2126*r + 0.7152*g + 0.0722*b
            ySum += y
            if y > 0.1 && y < 0.8 && g > 0 {
                redRatio += r/g; blueRatio += b/g; m.midtoneCount += 1
            }
            if y > 0.9 { magenta += (r+b)/2-g; m.highlightCount += 1 }
            if max(r,g,b) == 1 { white += 1 }
            if min(r,g,b) == 0 { black += 1 }
        }
        let n = Double(size.width * size.height)
        m.meanY = ySum/n; m.highClipPercent = 100*Double(white)/n; m.lowClipPercent = 100*Double(black)/n
        if m.midtoneCount > 0 { m.meanRG = redRatio/Double(m.midtoneCount); m.meanBG = blueRatio/Double(m.midtoneCount) }
        if m.highlightCount > 0 { m.magentaHighlights = magenta/Double(m.highlightCount) }
        return m
    }

    // Area-average linear Y into a 64-square grid. Evaluate rotations before the
    // comparison crop so a quarter-turn is not penalized by the wrong crop.
    func grey() -> [Double] {
        var sums = [Double](repeating: 0, count: 4096), counts = [Int](repeating: 0, count: 4096)
        let w = size.width, h = size.height
        for y in 0..<max(64,h) { for x in 0..<max(64,w) {
            let slot = (y*64/max(64,h))*64 + x*64/max(64,w)
            let i = 4*((y*h/max(64,h))*w + x*w/max(64,w))
            sums[slot] += 0.2126*Self.linear[Int(bytes[i])] + 0.7152*Self.linear[Int(bytes[i+1])] + 0.0722*Self.linear[Int(bytes[i+2])]
            counts[slot] += 1
        } }
        return zip(sums,counts).map { $0/Double($1) }
    }
}

private struct Metrics: Encodable {
    var meanY = 0.0, highClipPercent = 0.0, lowClipPercent = 0.0
    var midtoneCount = 0, highlightCount = 0
    var meanRG: Double?, meanBG: Double?, magentaHighlights: Double?
}

private struct OrientationCheck: Encodable {
    let correlations: [String: Double]
    let bestClockwiseDegrees: Int?
    init(_ develop: [Double], _ embedded: [Double]) {
        let developMean = develop.reduce(0,+)/4096
        let a = develop.map { $0-developMean }
        let mean = embedded.reduce(0,+)/4096
        let b = embedded.map { $0-mean }
        let norm = sqrt(a.reduce(0) { $0+$1*$1 } * b.reduce(0) { $0+$1*$1 })
        var scores: [String: Double] = [:], best: Int?
        if norm > 1e-12 {
            for turn in [0,90,180,270] {
                var dot = 0.0
                for y in 0..<64 { for x in 0..<64 {
                    let i: Int
                    switch turn {
                    case 90: i = (63-x)*64+y
                    case 180: i = (63-y)*64+63-x
                    case 270: i = x*64+63-y
                    default: i = y*64+x
                    }
                    dot += a[i]*b[y*64+x]
                } }
                let score = min(1,max(-1,dot/norm))
                scores[String(turn)] = score
                if best.map({ score > scores[String($0)]! }) ?? true { best = turn }
            }
        }
        correlations = scores; bestClockwiseDegrees = best
    }
}

// The full neutral graph at lens-off consists only of the helper RGBAf in its
// declared linear ProPhoto space and LibRawDecode's centred crop/edge extension.
// A headless CIContext can return nil for *all* images. Use a link to that exact
// helper reply and pixel buffer, without invoking a second decoder or applying EV twice.
private func cpuDisplay(_ file: URL, planned: Size) throws -> CGImage {
    let reply = try JSONSerialization.jsonObject(with: Data(contentsOf: file.appendingPathExtension("json"))) as? [String: Any]
    guard let w = reply?["width"] as? Int, let h = reply?["height"] as? Int,
          w > 0, h > 0, reply?["channels"] as? Int == 4, reply?["half"] as? Bool == false,
          abs(w-planned.width) <= 16, abs(h-planned.height) <= 16 else {
        throw Failure("Captured helper frame disagrees with full production extent")
    }
    let source = try Data(contentsOf: file, options: .alwaysMapped)
    guard source.count == w*h*16 else { throw Failure("Short captured helper RGBAf buffer") }
    let small = planned.bounded
    var values = [SIMD4<Float>](repeating: .zero, count: small.width*small.height)
    let left = max(0,w-planned.width)/2
    // Core Image's crop origin is bottom-left; the helper's rows are top-first.
    let top = h-planned.height-max(0,h-planned.height)/2
    source.withUnsafeBytes { buffer in
        let pixels = buffer.bindMemory(to: SIMD4<Float>.self)
        for y in 0..<small.height {
            let y0 = y*planned.height/small.height, y1 = (y+1)*planned.height/small.height
            for x in 0..<small.width {
                let x0 = x*planned.width/small.width, x1 = (x+1)*planned.width/small.width
                var sum = SIMD4<Float>.zero
                for sy in y0..<y1 {
                    let row = min(h-1,max(0,sy+top))*w
                    for sx in x0..<x1 { sum += pixels[row+min(w-1,sx+left)] }
                }
                values[y*small.width+x] = sum/Float((x1-x0)*(y1-y0))
            }
        }
    }
    let data = values.withUnsafeBytes { Data($0) }
    let flags: CGBitmapInfo = [.floatComponents, .byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)]
    guard let provider = CGDataProvider(data: data as CFData),
          let cg = CGImage(width: small.width, height: small.height, bitsPerComponent: 32, bitsPerPixel: 128,
                           bytesPerRow: small.width*16, space: LibRawDecode.linearProPhoto, bitmapInfo: flags,
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric)
    else { throw Failure("Could not create linear ProPhoto image from production helper buffer") }
    return try Raster(cg, target: small).cgImage()
}

private struct Comparison: Encodable {
    var decoder: String?, decodedSize: Size?, aspect: Double?, sampling: String?, appliedBaselineEV: Double?
    var registeredSize: Size?, metrics: Metrics?, referenceMetrics: Metrics?
    var aspectMismatchPercent: Double?, aspectMismatchOver2Percent: Bool?, deltaEV: Double?
    var orientationCheck: OrientationCheck?, error: String?, rasterizer: String?, coreImageError: String?
}

private struct Result: Encodable {
    let input: String, control: Bool
    var camera: String?, originalSize: Size?, originalSizeSource: String?, orientation: Int?, orientationSource: String?
    var imageIOStoredSize: Size?, sensorVisibleOriented: Size?, sensorRawSize: Size?, appleFrame: Size?
    var appleBaselineKnown = false, appleBaselineEV: Double?
    let treatment = DecodeSettings().rawExposureTreatment.rawValue
    let sourceOffsetEV = DecodeSettings().rawExposureTreatment.sourceOffsetEV
    let settings = "As-shot WB, lens correction off, full decode, no film, resize in linear light, sRGB transfer, no additional tone curve"
    var embeddedSource = "no_embedded_preview", embeddedStoredSize: Size?, embeddedOrientedSize: Size?, embeddedAspect: Double?, embeddedOrientation: Int?
    var fallbackReason: String?, probeError: String?, errors: [String] = []
    var develop = Comparison(), apple = Comparison()
}

private func compare(_ image: CGImage, reference: CGImage?, measurement: inout Comparison,
                     writeTo folder: URL?) throws {
    let own = Size(image.width,image.height)
    var common = own
    if let ref = reference {
        let aspect = min(own.aspect, Double(ref.width)/Double(ref.height))
        let h = min(own.height,ref.height)
        common = Size(max(1,Int((aspect*Double(h)).rounded())),h)
        let a = try Raster(image, target: own).grey()
        let b = try Raster(ref, target: Size(ref.width,ref.height)).grey()
        measurement.orientationCheck = OrientationCheck(a,b)
        let embedded = try Raster(ref, target: common)
        measurement.referenceMetrics = embedded.measure()
        if let folder { try embedded.write(folder.appendingPathComponent("embedded.png")) }
    }
    let develop = try Raster(image, target: common)
    measurement.registeredSize = common
    measurement.metrics = develop.measure()
    if let folder { try develop.write(folder.appendingPathComponent("develop.png")) }
    if let y = measurement.metrics?.meanY, let ref = measurement.referenceMetrics?.meanY, y > 0, ref > 0 {
        measurement.deltaEV = log2(y/ref)
    }
}

private func runDecode(_ url: URL, choice: RawDecoderChoice, reference: CGImage?, referenceAspect: Double?,
                       writeTo folder: URL?) -> Comparison {
    var result = Comparison()
    RawDecoderChoice.current = choice
    let settings = DecodeSettings()
    guard let prepared = RawExposure.prepare(url, settings: settings, longEdge: nil, lens: .off(settings, isRAW: true)) else {
        if let filter = CIRAWFilter(imageURL: url) {
            if !filter.baselineExposure.isFinite { result.error = "CIRAWFilter.baselineExposure is nonfinite" }
            else if filter.outputImage == nil { result.error = "CIRAWFilter.outputImage returned nil" }
            else { result.error = "RawExposure.prepare returned nil" }
        } else { result.error = "CIRAWFilter(imageURL:) returned nil" }
        return result
    }
    result.decoder = prepared.facts.decoderVersion.hasPrefix("libraw") ? prepared.facts.decoderVersion : "Apple " + prepared.facts.decoderVersion
    result.sampling = prepared.sampling.isEmpty ? "full" : prepared.sampling
    result.appliedBaselineEV = prepared.facts.baselineExposureEV
    let size = Size(prepared.image)
    result.decodedSize = size; result.aspect = size.aspect
    if let ref = referenceAspect {
        let difference = 100*(max(size.aspect,ref)/min(size.aspect,ref)-1)
        result.aspectMismatchPercent = difference; result.aspectMismatchOver2Percent = difference > 2
    }
    do {
        let cg: CGImage
        do {
            cg = try display(prepared.image)
            result.rasterizer = "Core Image Lanczos, sRGB"
        } catch {
            result.coreImageError = error.localizedDescription
            guard prepared.calibration != nil, let path = ProcessInfo.processInfo.environment["RAW_COMPARE_FRAME"] else { throw error }
            cg = try cpuDisplay(URL(fileURLWithPath: path), planned: size)
            result.rasterizer = "Production helper RGBAf, linear box reduction, ColorSync sRGB"
        }
        try compare(cg, reference: reference, measurement: &result, writeTo: folder)
    }
    catch { result.error = error.localizedDescription }
    return result
}

private func measure(_ url: URL, folder: URL, control: Bool) -> Result {
    var r = Result(input: url.path, control: control)
    let raw = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
    let header = props(raw)
    r.imageIOStoredSize = dimensions(header)
    r.orientation = header[kCGImagePropertyOrientation] as? Int
    if r.orientation != nil { r.orientationSource = "ImageIO EXIF" }
    do {
        let p = try LibRawDecode.run(["probe",url.path])
        if p["ok"] as? Bool == true {
            if let w = p["width"] as? Int, let h = p["height"] as? Int { r.sensorVisibleOriented = Size(w,h) }
            let sizes = p["sizes"] as? [String: Any]
            if let rawSize = sizes?["raw"] as? [Int], rawSize.count == 2 { r.sensorRawSize = Size(rawSize[0],rawSize[1]) }
            if let camera = p["camera"] as? [String: Any] {
                r.camera = camera["model"] as? String
                if r.orientation == nil { r.orientation = camera["orientation"] as? Int; r.orientationSource = "LibRaw probe" }
            }
        } else { r.probeError = p["message"] as? String ?? "probe returned ok=false" }
    } catch { r.probeError = String(describing: error) }
    if let f = CIRAWFilter(imageURL: url), let extent = f.outputImage?.extent.integral, extent.width > 0, extent.height > 0 {
        r.appleFrame = Size(Int(extent.width),Int(extent.height))
        if f.baselineExposure.isFinite { r.appleBaselineKnown = true; r.appleBaselineEV = Double(f.baselineExposure) }
    }
    r.originalSize = r.appleFrame ?? r.sensorVisibleOriented
    if r.originalSize != nil { r.originalSizeSource = r.appleFrame != nil ? "Apple output extent" : "LibRaw visible area before camera crop" }

    var reference: CGImage?
    do {
        if let p = try embedded(url, raw: raw, orientation: r.orientation ?? 1) {
            r.embeddedSource = p.source; r.embeddedStoredSize = p.original; r.embeddedOrientedSize = p.oriented
            r.embeddedOrientation = p.orientation; r.embeddedAspect = p.oriented.aspect
            reference = p.image
        }
    } catch { r.errors.append("Embedded preview: " + error.localizedDescription) }
    let capture = FileManager.default.temporaryDirectory.appendingPathComponent("capture-" + UUID().uuidString)
    setenv("RAW_COMPARE_FRAME", capture.path, 1)
    defer {
        unsetenv("RAW_COMPARE_FRAME")
        try? FileManager.default.removeItem(at: capture)
        try? FileManager.default.removeItem(at: capture.appendingPathExtension("json"))
    }
    var messages: [String] = []
    LibRawDecode.report = { message, fields in messages.append([message,fields["why"]].compactMap { $0 }.joined(separator: ": ")) }
    defer { LibRawDecode.report = { _,_ in } }
    r.develop = autoreleasepool {
        runDecode(url, choice: .libraw, reference: reference, referenceAspect: r.embeddedAspect, writeTo: folder)
    }
    r.fallbackReason = messages.isEmpty ? "none" : messages.joined(separator: " | ")
    if r.develop.error != nil, let ref = reference, !FileManager.default.fileExists(atPath: folder.appendingPathComponent("embedded.png").path) {
        do { try Raster(ref, target: Size(ref.width,ref.height)).write(folder.appendingPathComponent("embedded.png")) }
        catch { r.errors.append("Embedded PNG: " + error.localizedDescription) }
    }
    r.apple = autoreleasepool {
        runDecode(url, choice: .system, reference: reference, referenceAspect: r.embeddedAspect, writeTo: nil)
    }
    return r
}

private func number(_ x: Double?, _ places: Int = 3) -> String {
    x.map { String(format: "%.*f", places, $0) } ?? "—"
}
private func tableRow(_ r: Result) -> String {
    let d = r.develop, m = d.metrics, ref = d.referenceMetrics
    let turn = d.orientationCheck?.bestClockwiseDegrees
    let note = ([r.fallbackReason == "none" ? nil : r.fallbackReason, d.error, r.apple.error.map { "Apple: " + $0 }, r.embeddedSource == "no_embedded_preview" ? r.embeddedSource : nil]
        .compactMap { $0 } + r.errors).joined(separator: " / ")
    let fields = [URL(fileURLWithPath: r.input).lastPathComponent, d.decoder ?? "failed", number(r.appleBaselineEV), number(m?.meanY), number(ref?.meanY),
                  number(d.deltaEV), number(r.apple.deltaEV), number(m?.meanRG), number(m?.meanBG), number(m?.highClipPercent,2),
                  number(m?.magentaHighlights,4), turn.map { String($0) } ?? "—",
                  number(turn.flatMap { d.orientationCheck?.correlations[String($0)] }), number(d.aspectMismatchPercent,2), note]
    return "| " + fields.map { $0.replacingOccurrences(of: "|",with: "\\|").replacingOccurrences(of:"\n",with:" ") }.joined(separator: " | ") + " |"
}

@main
private struct RawCompare {
    static func main() {
        do { try run() }
        catch { FileHandle.standardError.write(Data(("raw comparison: " + error.localizedDescription + "\n").utf8)); exit(1) }
    }
    static func run() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.first == "--compare-embedded", let end = args.firstIndex(of: "--out"), end > 1, end+2 == args.count else {
            throw Failure("usage: libraw_decode_check.sh --compare-embedded INPUT... --out OUTDIR")
        }
        let fm = FileManager.default, out = URL(fileURLWithPath: args[end+1], isDirectory: true).standardizedFileURL
        var inputs = [URL]()
        for path in args[1..<end] {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if !inputs.contains(url) { inputs.append(url) }
        }
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let repo = app.deletingLastPathComponent().deletingLastPathComponent()
        var control = inputs.first { $0.pathExtension.lowercased() == "3fr" }
        for root in [app,repo.appendingPathComponent("tests/fixtures"),repo.appendingPathComponent("engine/tests/fixtures")] where control == nil {
            if let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) {
                for case let u as URL in walk where u.pathExtension.lowercased() == "3fr" {
                    if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { control = u.standardizedFileURL; break }
                }
            }
        }
        if let control, !inputs.contains(control) { inputs.append(control) }
        let controlNote = control.map { "3FR control: " + $0.path } ?? "No 3FR control found in app/SpektraLab, tests/fixtures or engine/tests/fixtures."
        print(controlNote)
        // Do not mix measurements from different runs or overwrite existing artifacts.
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        guard try fm.contentsOfDirectory(atPath: out.path).isEmpty else { throw Failure("Choose an empty output directory: " + out.path) }
        var names = Set<String>()
        var summary = ["# RAW embedded-preview comparison", "", controlNote, "",
                       "Full-size as-shot RAW, source-reference.2 (+1 EV), lens off. Linear-light resize, sRGB transfer, no film or extra tone curve. JPEG with its embedded colour profile, assumed sRGB when untagged. Each registered pair is centre-cropped to the narrower aspect. Values are from the displayed 8-bit sRGB pixels, inverse-transferred to linear sRGB.",
                       "", "Y is the mean Rec.709 luminance. ΔEV is log2(mean Y / embedded mean Y). R/G and B/G are mean per-pixel ratios with 0.1 < Y < 0.8 and G > 0. Clip is the percentage with any channel at 255. Magenta is mean (R+B)/2−G for Y > 0.9. Rotation is clockwise on develop to match the reference, selected by Pearson correlation on 64×64 linear-Y thumbnails. Aspect Δ is 100 × (larger aspect / smaller aspect − 1), before registration. Missing values are shown as —.", "",
                       "| File | Actual decoder | Apple baseline EV | Y dev | Y emb | ΔEV | Apple ΔEV | R/G | B/G | Clip % | Magenta | Rotation ° | Corr | Aspect Δ % | Notes |",
                       "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        var failed = false
        for url in inputs {
            let stem = url.deletingPathExtension().lastPathComponent
            var name = stem, suffix = 1
            while !names.insert(name.lowercased()).inserted { suffix += 1; name = "\(stem)-\(suffix)" }
            let folder = out.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            let result = autoreleasepool { measure(url, folder: folder, control: url == control) }
            let row = tableRow(result)
            summary.append(row); print(row)
            try encoder.encode(result).write(to: folder.appendingPathComponent("result.json"))
            failed = failed || result.develop.error != nil || !result.errors.isEmpty
            ci?.clearCaches()
        }
        try (summary.joined(separator: "\n")+"\n").write(to: out.appendingPathComponent("summary.md"), atomically: false, encoding: .utf8)
        if failed { throw Failure("One or more files failed; see result.json and summary.md") }
    }
}
