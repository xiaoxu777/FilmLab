//  ExportWriter.swift — a developed picture, as the file a recipe names.
//
//  The last step of an export, and the only one that touches a container:
//  ImageIO's encoder for JPEG, HEIF, PNG and TIFF. **It converts nothing.**
//  The picture it is handed is already in the file's colour space and at the
//  file's depth (`OutputTransformer`: the engine's own transform, 8 or 16 bits
//  written by its kernel), so the numbers that reach the file are the ones the
//  transform made, and the profile travels with them — the desktop's rule
//  (`Exporter.write` there, the maintainer's: "`write` does not convert
//  colour").
//
//  - **A format is never swapped for another.** Where this system has no
//    encoder for one, the export fails and says so; a JPEG under a `.heic`
//    name would be a file nobody asked for.
//  - **The original's metadata travels**: what the camera wrote of the
//    exposure, the lens, the date and the place. The picture is upright, so
//    the orientation is 1, and the software is named. A host's own maker
//    note does not travel: it describes the camera's processing of a picture
//    this one no longer is.
//  - **Written under another name and moved into place**, so a write that is
//    cut short leaves no half file under the name the user was told.
//  - **Read back before it is called written**: its container, its pixels and
//    its depth — and, with a gain map, every declaration of it. A file that is
//    not what was asked is a failure, said as one.
//  - **A gain map** (Enable HDR, HDR port 2026-11-06):
//    beside the unchanged picture, JPEG and HEIF only, as the layout stores and
//    declares it (`HDRProfile`: one map in Apple's coding, declared as ISO
//    21496-1's and Apple's), and in a JPEG as Adobe's `hdrgm` too (`HDRUltraHDR`,
//    D8), inserted into the file ImageIO finished. That step also gives the
//    primary the picture as it is encoded without a map (D3: ImageIO encodes a
//    JPEG that has one with another encoder, which moved a third of a picture's
//    samples; `HDRUltraHDR.write(base:)`), so the coded picture is the HDR-off
//    file's to the byte. It can only lose itself: where it cannot be made, or its
//    file does not read back as it should, ImageIO's own file is kept (its map,
//    the other encoder's base) and `Written.hdr` says why.
//
//  No engine and no Metal: `tools/selftest.sh` writes every format in every
//  colour space on the Mac and holds each file to what was asked; the map is
//  `tools/hdr_gainmap_selftest.sh`'s.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

#if canImport(UIKit)
struct ExportEncodingAdmission: Equatable, Sendable {
    var reserve: CostEstimate
    var frontend: FrontendState
    var tuning: BudgetTuning
}
#endif

/// What an export job makes of its develop, and where: captured when the job
/// is submitted, and acted on by the engine's host when the render lands
/// (`EngineHost.deliver`).
struct ExportOrder: Equatable, Sendable {
    #if canImport(UIKit)
    /// App scheduling stays out of the standalone macOS writer/self-test dependency graph.
    var encodingAdmission: ExportEncodingAdmission? = nil
    #endif
    var format: ExportRecipe.Format
    var colour: ExportRecipe.Colour
    var quality: Int
    /// The file to write, in a folder of the export's own.
    var url: URL
    /// The file whose camera metadata travels with it: the frame's original.
    var metadataFrom: URL?
    /// The signature captured when the batch started, shared by every encoder attempt.
    var credit: FilmLabExportCredit? = nil
    /// Edit's Light, Curve and Colour (Layer 2), baked into the file by the
    /// same pass the page draws with (`Layer2Export`). Nil, or a neutral
    /// layer: the file is the develop, exactly as before.
    var adjustments: Adjustments? = nil
    /// Edit's 成片 layers (PRD-E, RFC-052 §7), captured at submit with the rest of the order: baked into the file by
    /// the same local pass (`Layer2Export`, `Layer2Local`), their planes made on the engine's queue at delivery. Nil:
    /// none acts, and the file is as before.
    var layers: FinishedLayers? = nil
    /// Edit's crop, cut from the finished picture after everything else
    /// (`FinishedCut`, `ExportPlan.printCrop`). Nil: the file is the whole picture.
    var printCrop: Geometry? = nil
    /// The frame's Enable HDR, for a format that holds a map (`HDRGain.export`): the file's map is made from the
    /// curve of the session that renders it (`EngineHost.Request.hdrCurve`, asked with the render). False: no map.
    var gainMap: Bool = false
    /// A slide's Enable HDR (`HDRGain`): its map is the ratio of a second rendition of the
    /// frame at this headroom over its own; the session's curve when that rendition cannot be made. Nil: none.
    var slideHeadroom: Double? = nil
    var frame: ExportRecipe.FrameBorder? = nil
    var platformPad: ExportPlatformPad? = nil
    var borderLayout: ExportFrameLayout? = nil
    var sizeLimit: ExportRecipe.Size = .full
    /// 导出's FilmLab mark (`ExportCreditMark`): captured when the batch started, with this frame's photograph box.
    /// Laid by the encoder on the finished file, after the border's sheet. Nil: none.
    var creditMark: ExportCreditMark.Mark? = nil
    /// 导出's 相机信息 (`ExportCameraCaption`): this frame's words, laid with the mark. Nil: none.
    var cameraCaption: ExportCameraCaption.Caption? = nil
    /// How the file carries its map (RFC-046): the recipe's `hdrLayoutInEffect`. Nothing without a map.
    var hdrLayout: ExportRecipe.HDRLayout = .iso
}

/// What became of an export job's file.
enum ExportOutcome: Equatable, Sendable {
    case written(ExportWriter.Written)
    /// Why not, in the page's words. The details are in the log.
    case failed(String)
}

struct FilmLabExportCredit: Equatable, Sendable {
    static let enabledKey = "filmlab.export.credit.enabled"
    static let nameKey = "filmlab.export.credit.name"
    static let copyrightKey = "filmlab.export.credit.copyright"

    let name: String?
    let copyright: String

    static func suggestion(for name: String, on date: Date = Date()) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let year = Calendar(identifier: .gregorian).component(.year, from: date)
        return "© \(year) \(name)"
    }

    static func saved(in defaults: UserDefaults = .standard) -> Self? {
        guard defaults.bool(forKey: "filmlab.showAdvanced"), defaults.bool(forKey: enabledKey) else { return nil }
        let name = (defaults.string(forKey: nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = defaults.string(forKey: copyrightKey) ?? ""
        let rights = typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? suggestion(for: name) : typed
        guard let rights else { return nil }
        return Self(name: name.isEmpty ? nil : name, copyright: rights)
    }

    /// The closest short fraction (continued fractions), as XMP writes a lens's focal lengths and apertures.
    private static func fraction(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < 1_000_000 else { return "0/0" }
        var x = value, p = (0, 1), q = (1, 0)
        while true {
            let whole = Int(x.rounded(.down))
            let next = (p: whole * p.1 + p.0, q: whole * q.1 + q.0)
            if q.1 > 0, next.q > 1_000_000 { break }
            p = (p.1, next.p); q = (q.1, next.q)
            let rest = x - Double(whole)
            if rest < 1e-9 || abs(Double(next.p) / Double(next.q) - value) < 1e-9 { break }
            x = 1 / rest
        }
        return "\(p.1)/\(q.1)"
    }

    /// ImageIO can synthesize dc tags on read-back without writing an XMP packet. Hand it a parsed
    /// packet as well as the native properties so readers which only inspect embedded XMP see them too.
    static func add(_ image: CGImage, to destination: CGImageDestination, properties: [CFString: Any],
                    credit: Self?) throws {
        guard let credit else {
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            return
        }
        // A signature that cannot be built never costs the export: the picture is written without it.
        let unsigned = properties
        func writeUnsigned(_ what: String) {
            NSLog("[filmlab-credit] %@ failed; written without the signature", what)
            CGImageDestinationAddImage(destination, image, unsigned as CFDictionary)
        }
        var properties = properties
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        var iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        let tags = CGImageMetadataCreateMutable()
        if let name = credit.name {
            tiff[kCGImagePropertyTIFFArtist] = name
            iptc[kCGImagePropertyIPTCByline] = [name]
            guard CGImageMetadataSetValueMatchingImageProperty(tags, kCGImagePropertyIPTCDictionary,
                      kCGImagePropertyIPTCByline, [name] as CFArray) else { return writeUnsigned("XMP creator") }
        }
        tiff[kCGImagePropertyTIFFCopyright] = credit.copyright
        iptc[kCGImagePropertyIPTCCopyrightNotice] = credit.copyright
        properties[kCGImagePropertyTIFFDictionary] = tiff
        properties[kCGImagePropertyIPTCDictionary] = iptc
        // Handing ImageIO a packet of our own drops the camera's ExifAux tags (lens model, lens range)
        // unless the packet names them too.
        for (key, value) in properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:] {
            // The lens range is four numbers in the properties and one string of fractions in the packet.
            if key == kCGImagePropertyExifAuxLensInfo, let range = value as? [NSNumber] {
                CGImageMetadataRegisterNamespaceForPrefix(tags, kCGImageMetadataNamespaceExifAux,
                                                          kCGImageMetadataPrefixExifAux, nil)
                let text = range.map { fraction($0.doubleValue) }.joined(separator: " ")
                CGImageMetadataSetValueWithPath(tags, nil, "aux:LensInfo" as CFString, text as CFString)
            } else {
                CGImageMetadataSetValueMatchingImageProperty(tags, kCGImagePropertyExifAuxDictionary, key, value as CFTypeRef)
            }
        }
        guard CGImageMetadataSetValueMatchingImageProperty(tags, kCGImagePropertyIPTCDictionary,
                  kCGImagePropertyIPTCCopyrightNotice, credit.copyright as CFString),
              let packet = CGImageMetadataCreateXMPData(tags, nil),
              let metadata = CGImageMetadataCreateFromXMPData(packet) else { return writeUnsigned("XMP copyright") }
        CGImageDestinationAddImageAndMetadata(destination, image, metadata, properties as CFDictionary)
    }
}

enum ExportWriter {
    enum Failure: Error, Equatable {
        /// This system cannot write the container.
        case noEncoder(String)
        /// The picture handed over is not at the container's depth.
        case depth(asked: Int, given: Int)
        /// The encoder or the disk refused.
        case write(String)
        /// The file is there and is not what was asked.
        case notAsWritten(String)

        /// In the page's words.
        var text: String {
            switch self {
            case .noEncoder(let format): "This Mac cannot write \(format)"
            case .depth: "The picture was not made at the file's depth"
            case .write: "The file could not be written"
            case .notAsWritten: "The file did not come out as asked"
            }
        }
    }

    /// What was written: for the job's record, and for the page.
    struct Written: Equatable, Sendable {
        var url: URL
        var size: PixelSize
        var bytes: Int64
        var seconds: Double
        /// How its gain map is declared, for the log ("appleCamera + hdrgm"); or why hdrgm is not in it. Nil: no map.
        var hdr: String? = nil
        /// Where its seconds went, for the log: the encode, the read-back(s), hdrgm.
        var phases: [String: Double] = [:]
    }

    static func type(_ format: ExportRecipe.Format) -> UTType {
        switch format {
        case .jpeg: .jpeg
        case .heif: .heic
        case .png: .png
        case .tiff: .tiff
        }
    }

    /// Write `image` to `url` as `format`. `metadataFrom` is the file whose
    /// camera metadata the export carries; nil carries none. `gainMap` (a frame's
    /// Enable HDR: `HDRGainMap.exportAttachment`, or a slide's `HDRGain.ratioMap`)
    /// attaches a gain map beside the unchanged picture, JPEG and HEIF only, as
    /// `layout` stores and declares it (`HDRProfile`), a JPEG's also as hdrgm; nil
    /// writes exactly what was written before it existed.
    @discardableResult
    static func write(_ image: CGImage, format: ExportRecipe.Format, quality: Int, to url: URL,
                      metadataFrom source: URL? = nil, gainMap: HDRGainMap.Attachment? = nil,
                      layout: ExportRecipe.HDRLayout = .appleCamera, credit: FilmLabExportCredit? = nil) throws -> Written {
        let started = DispatchTime.now().uptimeNanoseconds
        guard image.bitsPerComponent == format.bitDepth else {
            throw Failure.depth(asked: format.bitDepth, given: image.bitsPerComponent)
        }
        let profile = HDRProfile.of(layout)
        if gainMap != nil, !profile.formats.contains(format) {
            throw Failure.write(layout == .iso ? HDRGainMap.Failure.format(format.rawValue).description
                                               : "the \(layout.rawValue) layout is not written in \(format.rawValue)")
        }
        if gainMap != nil, let depth = profile.depth, depth != format.bitDepth {
            throw Failure.write("the \(layout.rawValue) layout is \(depth)-bit, not \(format.bitDepth)")
        }
        let folder = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw Failure.write(error.localizedDescription)
        }
        let partial = folder.appendingPathComponent("." + url.lastPathComponent + ".partial-" + UUID().uuidString.prefix(8))
        defer { try? FileManager.default.removeItem(at: partial) }
        // A JPEG's hdrgm is written beside ImageIO's file, and takes its place only once it reads back; so is the
        // picture without its map, whose scan the hdrgm file's primary takes (D3, `HDRUltraHDR.write(base:)`).
        let adobe = folder.appendingPathComponent(partial.lastPathComponent + "-hdrgm")
        defer { try? FileManager.default.removeItem(at: adobe) }
        let unmapped = folder.appendingPathComponent(partial.lastPathComponent + "-base")
        defer { try? FileManager.default.removeItem(at: unmapped) }
        guard let destination = CGImageDestinationCreateWithURL(partial as CFURL, type(format).identifier as CFString, 1, nil) else {
            throw Failure.noEncoder(format.rawValue)
        }
        var properties = source.map(metadata(from:)) ?? [:]
        properties[kCGImagePropertyOrientation] = 1
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFSoftware] = "SpektraLab"
        tiff[kCGImagePropertyTIFFOrientation] = 1
        // LZW: lossless, and a 16-bit film scan is otherwise 6 bytes a pixel on disk.
        if format == .tiff { tiff[kCGImagePropertyTIFFCompression] = 5 }
        properties[kCGImagePropertyTIFFDictionary] = tiff
        if format.takesQuality {
            properties[kCGImageDestinationLossyCompressionQuality] = Double(quality.clamped(to: 1...100)) / 100
        }
        // The file without a map is encoded with exactly these (a JPEG's base, below).
        let plainProperties = properties
        // What an encoding says in the picture's own properties (Apple's map: MakerApple's headroom). The source's
        // maker note never travels (`metadata(from:)`), so this is the file's only one.
        let stored = gainMap.map(profile.stored)
        if let stored {
            for declaration in profile.declarations { properties.merge(declaration.imageProperties(for: stored)) { _, new in new } }
        }
        try FilmLabExportCredit.add(image, to: destination, properties: properties, credit: credit)
        if let stored {
            for declaration in profile.declarations {
                do { try declaration.attach(stored, to: destination) } catch { throw Failure.write("\(error)") }
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw Failure.write("the encoder did not finish") }
        var phases: [String: Double] = [:]
        var mark = DispatchTime.now().uptimeNanoseconds
        func phase(_ name: String) {
            let now = DispatchTime.now().uptimeNanoseconds
            phases[name, default: 0] += Double(now - mark) / 1e9
            mark = now
        }
        phases["encode"] = Double(mark - started) / 1e9

        // What is on disk, before it is given its name: the container, the size, the depth, every declaration.
        func readBack(_ file: URL) throws -> (width: Int, height: Int) {
            guard let written = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let found = CGImageSourceCopyPropertiesAtIndex(written, 0, nil) as? [CFString: Any] else {
                throw Failure.notAsWritten("it cannot be read back")
            }
            let kind = CGImageSourceGetType(written).flatMap { UTType($0 as String) }
            guard kind?.conforms(to: type(format)) == true || (format == .heif && kind?.conforms(to: .heif) == true) else {
                throw Failure.notAsWritten("it is \(kind?.identifier ?? "of no known kind"), not \(type(format).identifier)")
            }
            let w = (found[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let h = (found[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let depth = (found[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? 0
            guard w == image.width, h == image.height else {
                throw Failure.notAsWritten("it is \(w) x \(h), not \(image.width) x \(image.height)")
            }
            guard depth == format.bitDepth else { throw Failure.notAsWritten("it holds \(depth) bits a channel, not \(format.bitDepth)") }
            if let stored {
                if let missing = profile.declarations.first(where: { !$0.isPresent(in: written) }) {
                    throw Failure.notAsWritten("its \(missing.name) is not in it")
                }
                guard let size = HDRGainMap.size(in: written), size.width == stored.width, size.height == stored.height else {
                    throw Failure.notAsWritten("its gain map is not \(stored.width) x \(stored.height)")
                }
            }
            return (w, h)
        }
        var file = partial, said: String? = stored.map { _ in layout.rawValue }
        var made: (width: Int, height: Int)?
        if let stored, profile.ultraHDR(format) {
            // Adobe's hdrgm, of the same stored map (D8): taken only when it, and ImageIO's reading of it, check;
            // else ImageIO's own file is read back and kept (one read-back either way: each reads the map twice).
            let d = HDRUltraHDR.Declaration.of(stored)
            do {
                // The picture as it is written with Enable HDR off (D3): ImageIO's other encoder for a JPEG with a
                // map moved 34 % of a grained picture's samples (the 2026-11-06 review). Its scan is the primary's.
                guard let plain = CGImageDestinationCreateWithURL(unmapped as CFURL, type(format).identifier as CFString, 1, nil) else {
                    throw HDRUltraHDR.Failure.write("no encoder for the picture without its map")
                }
                try FilmLabExportCredit.add(image, to: plain, properties: plainProperties, credit: credit)
                guard CGImageDestinationFinalize(plain) else { throw HDRUltraHDR.Failure.write("the picture without its map was not encoded") }
                phase("base")
                try HDRUltraHDR.write(from: partial, to: adobe, declaration: d, base: unmapped)
                guard try HDRUltraHDR.says(adobe, d) else { throw HDRUltraHDR.Failure.write("its file does not read back as written") }
                phase("hdrgm")
                made = try readBack(adobe)
                phase("read back")
                file = adobe
                said = layout.rawValue + " + hdrgm"
            } catch {
                phase("hdrgm")
                said = layout.rawValue + "; no hdrgm: " + ((error as? HDRUltraHDR.Failure)?.description ?? "\(error)")
            }
        }
        if made == nil {
            made = try readBack(partial)
            phase("read back")
        }
        guard let made else { throw Failure.notAsWritten("it cannot be read back") }

        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: file)
            } else {
                try FileManager.default.moveItem(at: file, to: url)
            }
        } catch {
            throw Failure.write(error.localizedDescription)
        }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        return Written(url: url, size: PixelSize(width: made.width, height: made.height), bytes: bytes,
                       seconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9, hdr: said,
                       phases: phases.mapValues { ($0 * 1000).rounded() / 1000 })
    }

    /// What of a file's metadata an export of it carries: the exposure and the
    /// lens (Exif, and the documented half of its auxiliary block), the camera
    /// and the date (TIFF), the place (GPS) and any caption (IPTC). Not the
    /// pixel size, the orientation or the colour space, which are the new
    /// file's own; not a maker's note; **not how the source stored its pixels**
    /// (a HEIC's tiles are true of that file and of no JPEG); and not a
    /// private key in the auxiliary block — an reference device's face `Regions` had
    /// ImageIO write a 4 KB XMP packet into the export (the owner's host,
    /// 2026-10-15: the one export ChatGPT would not read).
    static func metadata(from source: URL) -> [CFString: Any] {
        guard let file = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let all = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any] else { return [:] }
        var out: [CFString: Any] = [:]
        if var exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace,
                        kCGImagePropertyExifMakerNote, kCGImagePropertyExifUserComment] { exif[key] = nil }
            out[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            for key in [kCGImagePropertyTIFFOrientation, kCGImagePropertyTIFFXResolution, kCGImagePropertyTIFFYResolution,
                        kCGImagePropertyTIFFResolutionUnit, kCGImagePropertyTIFFCompression, kCGImagePropertyTIFFPhotometricInterpretation,
                        kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFTileWidth, kCGImagePropertyTIFFTileLength] { tiff[key] = nil }
            out[kCGImagePropertyTIFFDictionary] = tiff
        }
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let block = all[key] { out[key] = block }
        }
        // The auxiliary block by the keys ImageIO documents, which is the lens's own. Copied
        // whole, whatever a camera app put there rides along: the keys with no constant have
        // no contract, and ImageIO serializes at least one of them beyond EXIF (`Regions`).
        if let aux = all[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] {
            let carried: [CFString] = [kCGImagePropertyExifAuxLensInfo, kCGImagePropertyExifAuxLensModel,
                                       kCGImagePropertyExifAuxLensID, kCGImagePropertyExifAuxLensSerialNumber,
                                       kCGImagePropertyExifAuxFirmware, kCGImagePropertyExifAuxFlashCompensation,
                                       kCGImagePropertyExifAuxImageNumber, kCGImagePropertyExifAuxOwnerName,
                                       kCGImagePropertyExifAuxSerialNumber]
            var kept: [CFString: Any] = [:]
            for key in carried { if let value = aux[key] { kept[key] = value } }
            if !kept.isEmpty { out[kCGImagePropertyExifAuxDictionary] = kept }
        }
        return out
    }
}

#if canImport(UIKit)
/// The base and its gain map use the same sheet and fit. At full size the picture lands on integer pixels.
private struct ExportFrameSheet {
    let layout: ExportFrameLayout
    let frameLevel: CGFloat
    let barLevel: CGFloat

    init(layout: ExportFrameLayout, order: ExportOrder) {
        self.layout = layout
        frameLevel = order.frame?.colour == .black ? 0 : 1
        let hasBars = layout.frame.minX > 0 || layout.frame.minY > 0
        barLevel = hasBars ? (order.platformPad?.colour == .black ? 0 : 1) : frameLevel
    }

    func image(_ image: CGImage) throws -> CGImage {
        try compose(image, frame: frameLevel, bars: barLevel)
    }

    private func compose(_ image: CGImage, frame: CGFloat, bars: CGFloat) throws -> CGImage {
        func context(_ size: PixelSize) throws -> CGContext {
            guard let ctx = FinishedCut.context(like: image, width: size.width, height: size.height, keepsDepth: true) else {
                throw ExportWriter.Failure.write("no room for the export border")
            }
            ctx.setBlendMode(.copy)
            return ctx
        }

        func fill(_ rect: CGRect, with level: CGFloat, in ctx: CGContext) throws {
            guard let space = ctx.colorSpace,
                  let ink = CGColor(colorSpace: space, components: Array(repeating: level, count: space.numberOfComponents) + [1]) else {
                throw ExportWriter.Failure.write("invalid border colour")
            }
            ctx.setFillColor(ink)
            ctx.fill(rect)
        }

        let picture = layout.picture
        let sheet = CGRect(x: 0, y: 0, width: layout.sheet.width, height: layout.sheet.height)
        let wholePicture = picture.width == CGFloat(image.width) && picture.height == CGFloat(image.height)
        let ctx: CGContext
        if wholePicture {
            ctx = try context(layout.sheet)
            try fill(sheet, with: bars, in: ctx)
            if frame != bars { try fill(layout.frame, with: frame, in: ctx) }

            // Preserve the picture's exact samples. A cropped provider can keep its parent's stride
            // and have no padding after the last row. The layout is y down, as the rows are (a footer for the
            // FilmLab mark makes the bottom inset the larger).
            let pixelBytes = image.bitsPerPixel / 8
            let row = image.width * pixelBytes
            if ctx.bitmapInfo == image.bitmapInfo, ctx.bitsPerPixel == image.bitsPerPixel,
               image.bitsPerPixel % 8 == 0, image.decode == nil, let target = ctx.data,
               let source = image.dataProvider?.data,
               CFDataGetLength(source) >= (image.height - 1) * image.bytesPerRow + row,
               let sourceBytes = CFDataGetBytePtr(source) {
                let origin = target + Int(picture.minY) * ctx.bytesPerRow + Int(picture.minX) * pixelBytes
                for y in 0..<image.height {
                    memcpy(origin + y * ctx.bytesPerRow, sourceBytes + y * image.bytesPerRow, row)
                }
            } else {
                ctx.interpolationQuality = .none
                ctx.draw(image, in: Self.upward(picture, in: CGFloat(layout.sheet.height)))
            }
            if layout.output != layout.sheet {
                guard let padded = ctx.makeImage() else { throw ExportWriter.Failure.write("could not make the export border") }
                let fitted = try context(layout.output)
                try fill(CGRect(x: 0, y: 0, width: layout.output.width, height: layout.output.height), with: bars, in: fitted)
                fitted.interpolationQuality = .high
                fitted.draw(padded, in: sheet.applying(layout.fitTransform))
                guard let result = fitted.makeImage() else { throw ExportWriter.Failure.write("could not fit the bordered picture") }
                return result
            }
        } else {
            // A device-limited edge-only render can arrive smaller. Place it directly in the
            // same final rectangle instead of enlarging it to the planning size and shrinking it again.
            ctx = try context(layout.output)
            try fill(CGRect(x: 0, y: 0, width: layout.output.width, height: layout.output.height), with: bars, in: ctx)
            if frame != bars { try fill(layout.frame.applying(layout.fitTransform), with: frame, in: ctx) }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: Self.upward(layout.pictureOutput, in: CGFloat(layout.output.height)))
        }
        guard let result = ctx.makeImage() else { throw ExportWriter.Failure.write("could not make the export border") }
        return result
    }

    /// A y-down rect of the layout's in Core Graphics' y-up space. The frame and the sheet are centred and need none.
    private static func upward(_ r: CGRect, in height: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
    }

    func gainMap(_ attachment: HDRGainMap.Attachment, matching image: CGImage) throws -> HDRGainMap.Attachment {
        let map = attachment.map
        // Export gain maps are full-resolution, with one code for each base pixel.
        guard map.subsample == 1, map.width == image.width, map.height == image.height,
              map.codes.count == map.width * map.height,
              let provider = CGDataProvider(data: map.codes as CFData),
              let gray = CGImage(width: map.width, height: map.height, bitsPerComponent: 8, bitsPerPixel: 8,
                                 bytesPerRow: map.width, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                                 decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw ExportWriter.Failure.write("gain map does not match the delivered picture")
        }
        let neutral = CGFloat(HDRGainMap.code(0, headroom: attachment.headroom)) / 255
        let padded = try compose(gray, frame: neutral, bars: neutral)
        guard let codes = HDRGain.map(of: padded) else { throw ExportWriter.Failure.write("could not read the bordered gain map") }
        return .init(map: codes, headroom: attachment.headroom)
    }
}

protocol ImageEncodingWork: AnyObject, Sendable {
    var reservedBytes: UInt64 { get }
    func perform()
}
/// The image's provider owns an independent output MTLBuffer (OutputTransform.image), or owned
/// turned/cropped storage. It never borrows the engine result. Only the worker reads/releases image;
/// cancellation and the result are lock protected. ImageIO itself cannot be interrupted mid-finalize.
final class ExportEncodingWork: ImageEncodingWork, @unchecked Sendable {
    private var image: CGImage?
    private let order: ExportOrder
    private let map: HDRGainMap.Attachment?
    private let borderSheet: ExportFrameSheet?
    let reservedBytes: UInt64
    private let lock = NSLock()
    private let done = DispatchGroup()
    private var cancelled = false
    private var started = false
    private var outcome: ExportOutcome?
    private var detail: String?
    private var retryable = false
    init(image: CGImage, order: ExportOrder, map: HDRGainMap.Attachment?) {
        self.image = image; self.order = order; self.map = map
        let sourceBytes = UInt64(image.bytesPerRow * image.height)
        var bytes = sourceBytes * 3 + UInt64(map?.map.codes.count ?? 0) * 2 + (64 << 20)
        borderSheet = order.borderLayout.map { ExportFrameSheet(layout: $0, order: order) }
        if let layout = order.borderLayout {
            let fullPicture = layout.picture.width == CGFloat(image.width) && layout.picture.height == CGFloat(image.height)
            let size = fullPicture ? layout.sheet : layout.output
            let pixels = UInt64(size.width * size.height)
            bytes += pixels * UInt64(image.bitsPerPixel / 8) * 3 + (map == nil ? 0 : 2 * pixels)
        }
        // The FilmLab mark is laid on a copy of the file's picture (`ExportCreditMark.stamp`).
        if order.creditMark != nil || order.cameraCaption != nil {
            let output = order.borderLayout?.output ?? PixelSize(width: image.width, height: image.height)
            bytes += UInt64(output.width * output.height) * UInt64(image.bitsPerPixel / 8)
        }
        reservedBytes = bytes
        done.enter()
    }
    func cancel() {
        lock.lock(); cancelled = true
        let result = outcome
        if result != nil { outcome = .failed("Stopped") }
        lock.unlock()
        if case .written(let w)? = result { try? FileManager.default.removeItem(at: w.url) }
    }
    var result: ExportOutcome? { lock.lock(); defer { lock.unlock() }; return outcome }
    var failureDetail: String? { lock.lock(); defer { lock.unlock() }; return detail }
    var needsSerialRetry: Bool { lock.lock(); defer { lock.unlock() }; return retryable && !cancelled }
    func value() async -> ExportOutcome {
        await withCheckedContinuation { c in
            done.notify(queue: .global(qos: .userInitiated)) { [self] in c.resume(returning: result ?? .failed("The file was not written")) }
        }
    }
    @discardableResult func run() -> ExportOutcome {
        // Admission failure and worker completion share one ticket: only one initial encode may run.
        lock.lock(); let alreadyStarted = started; started = true; lock.unlock()
        if alreadyStarted { done.wait(); return result ?? .failed("The file was not written") }
        let made = encode()
        // A failed write keeps its owned pixels for one serial retry, bounded by the batch's
        // three flights. Live memory admission sees these retained pixels while it drains.
        lock.lock(); let retry = retryable && !cancelled; lock.unlock()
        if !retry { image = nil }
        let final = accept(made)
        done.leave(); return final
    }
    /// Only after value() completed and other encoders drained, on the serial engine lane.
    func retrySerial() -> ExportOutcome {
        lock.lock(); let retry = retryable && !cancelled; retryable = false; lock.unlock()
        guard retry else { return result ?? .failed("Stopped") }
        let made = encode()
        image = nil
        lock.lock(); retryable = false; lock.unlock()
        return accept(made)
    }
    private func encode() -> ExportOutcome {
        autoreleasepool {
            lock.lock(); let stopped = cancelled; lock.unlock()
            guard !stopped, let image else { return .failed("Stopped") }
            do {
                var base = image
                var attachment = map
                if let borderSheet {
                    base = try borderSheet.image(image)
                    if let map { attachment = try borderSheet.gainMap(map, matching: image) }
                }
                // 导出's FilmLab mark, last on the pixels: in the photograph's lower right, or on the paper under it,
                // its gain held to none.
                // 相机信息 beside it (`ExportCameraCaption.arrange`), held the same way.
                if order.creditMark != nil || order.cameraCaption != nil {
                    let stamped = try ExportCameraCaption.stamp(base, mark: order.creditMark, caption: order.cameraCaption,
                                                                picture: order.borderLayout?.pictureOutput,
                                                                band: order.borderLayout?.bandOutput)
                    base = stamped.image
                    if var held = attachment {
                        if let placed = stamped.mark {
                            ExportCreditMark.hold(&held.map.codes, width: held.map.width, height: held.map.height,
                                                  subsample: held.map.subsample, under: placed)
                        }
                        if let placed = stamped.caption {
                            ExportCameraCaption.hold(&held.map.codes, width: held.map.width, height: held.map.height,
                                                     subsample: held.map.subsample, under: placed)
                        }
                        attachment = held
                    }
                    if order.creditMark != nil {
                        Log.note(.export, "credit mark", ["style": stamped.mark?.plan.style.rawValue ?? "none: no room",
                                                         "module": stamped.mark?.plan.module ?? 0,
                                                         "on": stamped.mark.map { $0.onBand ? "border" : "photo" } ?? "-"])
                    }
                    if let c = order.cameraCaption {
                        Log.note(.export, "camera caption", ["layout": stamped.caption?.plan.layout.rawValue ?? "none: no room",
                                                            "asked": c.layout.rawValue])
                    }
                }
                let written: ExportWriter.Written
                do {
                    written = try ExportWriter.write(base, format: order.format, quality: order.quality, to: order.url,
                                                     metadataFrom: order.metadataFrom, gainMap: attachment, layout: order.hdrLayout, credit: order.credit)
                } catch where attachment != nil && borderSheet == nil {
                    written = try ExportWriter.write(base, format: order.format, quality: order.quality, to: order.url,
                                                     metadataFrom: order.metadataFrom, credit: order.credit)
                }
                #if DEBUG
                if let attachment, written.hdr != nil { HDRGainMap.exportWitness?(written.url, attachment) }
                #endif
                Log.note(.export, "file encoded", ["write_s": written.seconds, "phases": written.phases, "hdr": written.hdr ?? "none"])
                Logger(subsystem: "com.spektralab.mac", category: "export").info("encoded \(self.order.url.lastPathComponent, privacy: .public) in \(written.seconds) s")
                return .written(written)
            } catch {
                let message = String(describing: error)
                lock.lock(); detail = message
                if let failure = error as? ExportWriter.Failure, case .write = failure { retryable = true }
                lock.unlock()
                Log.error(.export, "file encoding failed", ["file": order.url.lastPathComponent, "why": message])
                Logger(subsystem: "com.spektralab.mac", category: "export").error("encoding \(self.order.url.lastPathComponent, privacy: .public) failed: \(message, privacy: .public)")
                return .failed((error as? ExportWriter.Failure)?.text ?? "The file could not be written")
            }
        }
    }
    private func accept(_ made: ExportOutcome) -> ExportOutcome {
        lock.lock()
        if cancelled {
            if case .written(let w) = made { try? FileManager.default.removeItem(at: w.url) }
            outcome = .failed("Stopped")
        } else {
            outcome = made
            if case .written = made { detail = nil }
        }
        let final = outcome!
        lock.unlock()
        return final
    }
    func perform() { _ = run() }
}

/// Separate pools still account for each other's retained pixels and codec scratch.
final class ImageEncodingReservations: @unchecked Sendable {
    private let lock = NSLock()
    private let workers = DispatchGroup()
    private var bytes: UInt64 = 0
    func reserve(_ count: UInt64, admission: ExportEncodingAdmission) -> Bool {
        let budget = MemoryBudget.compute(MemoryProbe.read(), frontend: admission.frontend, tuning: admission.tuning, asked: true)
        lock.lock(); defer { lock.unlock() }
        var price = admission.reserve
        price.peakBytes += bytes + count; price.phoneBytes += bytes + count
        guard budget.fits(price) else { return false }
        bytes += count; workers.enter(); return true
    }
    func release(_ count: UInt64) {
        lock.lock(); bytes -= count; lock.unlock(); workers.leave()
    }
    func waitUntilIdle() { workers.wait() }
}

/// Two slots per purpose. A full pool refuses admission, never the item: the caller drains and
/// performs the same ticket on the serial engine lane, preserving the old low-memory path.
final class ExportEncodingQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private let reservations: ImageEncodingReservations
    private let queue: OperationQueue
    init(name: String, reservations: ImageEncodingReservations) {
        self.reservations = reservations
        queue = OperationQueue(); queue.name = name; queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
    }
    func submit<Work: ImageEncodingWork>(_ work: Work, admission: ExportEncodingAdmission) -> Bool {
        lock.lock()
        guard active < 2, reservations.reserve(work.reservedBytes, admission: admission) else { lock.unlock(); return false }
        active += 1; lock.unlock()
        queue.addOperation { [self, work] in
            work.perform()
            lock.lock(); active -= 1; lock.unlock()
            reservations.release(work.reservedBytes)
        }
        return true
    }
    func serial(_ work: ExportEncodingWork) -> ExportOutcome {
        // A rejected third encoder must not run beside two workers, nor evade the memory check.
        // Delivery is serial on the engine lane, so no new worker can be admitted during this wait.
        reservations.waitUntilIdle()
        return work.run()
    }
    func waitUntilIdle() { reservations.waitUntilIdle() }
}

#endif
