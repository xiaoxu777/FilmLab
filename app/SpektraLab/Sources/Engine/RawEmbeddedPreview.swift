// Embedded pictures only. The grid's off-main repair for a missing or monochrome preview lives in RawPreviewColour.tile.
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension RawFormats {
    static func recognizes(_ url: URL, imageType: String? = nil) -> Bool {
        if extensions.contains(url.pathExtension.lowercased()) { return true }
        if let type = imageType.flatMap({ UTType($0) }), type.conforms(to: .rawImage) { return true }
        if UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true { return true }
        // Finder can know the type of a file for which ImageIO has no source.
        return imageType == nil && (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .rawImage) == true
    }
}

enum RawEmbeddedPreview {
    typealias Thumbnail = (image: CGImage, source: String)

    static func thumbnail(_ url: URL, source: CGImageSource?, longEdge: Int, isRAW: Bool? = nil) -> Thumbnail? {
        let raw = isRAW ?? RawFormats.recognizes(url, imageType: source.flatMap { CGImageSourceGetType($0) as String? })
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: !raw, kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        // A preview of another shape than the picture is not the picture: a Panasonic GX85 shot at 16:9 carries its
        // 16:9 picture squeezed into a 4:3 JPEG (raw.pixls.us, 2026-12-02), and the grid showed it squeezed. Such a
        // preview is passed over; the callers then make one from the RAW (`RawPreviewColour.tile`, `previewCopy`).
        let expected = raw ? frameAspect(url, source: source) : nil
        let apple = source.flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
            .flatMap { fits($0, expected) ? $0 : nil }
        let old = apple.map { ($0, "ImageIO") }
        let oldEdge = apple.map { max($0.width, $0.height) } ?? 0
        guard raw, oldEdge < min(256, longEdge), let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return old }
        // Rank by image dimensions: a tightly compressed large preview can be
        // smaller in bytes than a low-resolution high-quality JPEG.
        var best = old
        var bestEdge = oldEdge, bestArea = 0
        for part in embeddedParts(data, ext: url.pathExtension.lowercased()) {
            guard part.length >= 4, part.offset >= 0, part.length <= data.count, part.offset <= data.count-part.length,
                  data[part.offset] == 255, data[part.offset+1] == 216 else { continue }
            let bytes = data.subdata(in: part.offset..<part.offset+part.length)
            guard let jpeg = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(jpeg) as String? == UTType.jpeg.identifier,
                  let props = CGImageSourceCopyPropertiesAtIndex(jpeg, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  w*h > bestArea, min(longEdge, max(w,h)) >= bestEdge else { continue }
            var jpegOptions = options
            jpegOptions[kCGImageSourceCreateThumbnailFromImageAlways] = true // the source is only the extracted JPEG
            jpegOptions[kCGImageSourceCreateThumbnailWithTransform] = false
            let primary = standaloneSDR(bytes).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) } ?? jpeg
            guard let image = CGImageSourceCreateThumbnailAtIndex(primary, 0, jpegOptions as CFDictionary) else { continue }
            let orientation = props[kCGImagePropertyOrientation] as? Int
                ?? source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyOrientation] as? Int
                ?? LibRawDecode.header(url)?.orientation ?? 1
            guard let upright = oriented(image, orientation), fits(upright, expected) else { continue }
            best = (upright, part.source)
            bestArea = w*h
            bestEdge = max(upright.width, upright.height)
        }
        return best
    }

    /// The shapes a preview of the RAW may have, long edge over short (orientation does not matter here): the whole
    /// picture's (ImageIO's size, else LibRaw's), and the camera's crop's where the file records one: a camera may
    /// write its preview already cut to it (`CameraCrop.previewIsCut`, `MacCameraCrops.cut`). Nil: unknown.
    static func frameAspect(_ url: URL, source: CGImageSource?) -> [Double]? {
        func ratio(_ a: Double, _ b: Double) -> Double { max(a, b) / min(a, b) }
        let props = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
        var w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        if w <= 0 || h <= 0, let size = LibRawDecode.header(url)?.size { w = size.width; h = size.height }
        guard w > 0, h > 0 else { return nil }
        var shapes = [ratio(Double(w), Double(h))]
        if let props {
            let reading = CameraCrop.reading(props)
            if let crop = reading.crop, let whole = reading.aspect, crop.width > 0, crop.height > 0 {
                shapes.append(ratio(whole * crop.width, crop.height))
            }
        }
        return shapes
    }

    /// Whether `image` has one of the picture's shapes, within 3% (none known: any shape).
    static func fits(_ image: CGImage, _ shapes: [Double]?) -> Bool {
        guard let shapes, image.width > 0, image.height > 0 else { return true }
        let own = Double(max(image.width, image.height)) / Double(min(image.width, image.height))
        return shapes.contains { abs(own / $0 - 1) <= 0.03 }
    }

    private static func oriented(_ image: CGImage, _ exif: Int) -> CGImage? {
        guard (2...8).contains(exif) else { return image }
        let turned = exif >= 5
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: turned ? image.height : image.width, height: turned ? image.width : image.height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.concatenate(CIImage(cgImage: image).orientationTransform(forExifOrientation: Int32(exif)))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }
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
        return tiff.jpegRanges.map { JPEGPart(offset: $0.lowerBound, length: $0.count, source: "TIFF embedded JPEG") }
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
