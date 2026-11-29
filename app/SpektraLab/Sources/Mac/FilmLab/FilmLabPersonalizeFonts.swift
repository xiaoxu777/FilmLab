// CoreText owns enumeration and shaping: Catalyst's UIFont.familyNames misses some Mac user fonts.
// A recipe records a name; only an explicit edit bakes a new PNG. Missing fonts never replace saved pixels.
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin

enum FilmLabFonts {
    /// Catalyst's font database is iOS's: on this Mac its initial 504 faces omitted ~/Library/Fonts entirely.
    /// Register existing Mac font files for this process only. Nothing is copied, installed or redistributed.
    /// Static initialisation is thread-safe; callers enumerate/rasterise on a worker, never while scrolling.
    private static let macFonts: Void = {
        #if targetEnvironment(macCatalyst)
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        var roots = ["/System/Library/Fonts", "/Library/Fonts", home + "/Library/Fonts"]
        // Font Book's downloaded Apple faces (楷体 / 圆体 / 手札体) live in versioned font assets.
        for parent in ["/System/Library/AssetsV2", "/System/Library/Assets"] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
            roots += names.filter { $0.hasPrefix("com_apple_MobileAsset_Font") }.map { parent + "/" + $0 }
        }
        let extensions: Set<String> = ["ttf", "otf", "ttc", "otc", "dfont"]
        for root in roots {
            guard let files = FileManager.default.enumerator(at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in files where extensions.contains(url.pathExtension.lowercased()) {
                _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        #endif
    }()
    struct Face: Identifiable, Sendable {
        let id: String
        let family: String
        let label: String
        let style: String
        let rank: Double
    }
    struct Family: Identifiable, Sendable {
        let id: String
        let label: String
        let faces: [Face]
        var regular: Face { faces[0] }
    }
    static func installed() -> [Family] {
        _ = macFonts
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] ?? []
        var groups: [String: [Face]] = [:]
        var seen: Set<String> = []
        for descriptor in descriptors {
            let font = CTFontCreateWithFontDescriptor(descriptor, 24, nil)
            let name = CTFontCopyPostScriptName(font) as String
            let family = CTFontCopyFamilyName(font) as String
            guard !name.hasPrefix("."), !family.hasPrefix("."), seen.insert(name).inserted else { continue }
            let style = CTFontCopyName(font, kCTFontStyleNameKey) as String? ?? "Regular"
            let label = CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String? ?? family
            let traits = CTFontCopyTraits(font) as NSDictionary
            let weight = (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
            let italic = CTFontGetSymbolicTraits(font).contains(.traitItalic)
            let rank = abs(weight) + (italic ? 2 : 0) + (style == "Regular" || style == "Roman" ? -1 : 0)
            groups[family, default: []].append(Face(id: name, family: family, label: label, style: style, rank: rank))
        }
        return groups.map { family, faces in
            let sorted = faces.sorted { $0.rank == $1.rank ? $0.id < $1.id : $0.rank < $1.rank }
            return Family(id: family, label: sorted[0].label, faces: sorted)
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }
    /// Recommendations are real installed families, ordered by the script being previewed. A Latin font's
    /// fallback Chinese is not a Chinese sample: only promote faces covering the requested CJK scalars themselves.
    static func cjkScalars(_ words: String) -> [Unicode.Scalar] {
        words.unicodeScalars.filter {
            switch $0.value {
            case 0x2E80...0x2FFF, 0x3040...0x30FF, 0x3100...0x31FF, 0x3400...0x4DBF,
                 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
            default: return false
            }
        }
    }
    static func coversCJK(_ name: String, words: String) -> Bool {
        let scalars = cjkScalars(words)
        guard !scalars.isEmpty, exists(name) else { return false }
        let charset = CTFontCopyCharacterSet(CTFontCreateWithName(name as CFString, 24, nil))
        return scalars.allSatisfy { CFCharacterSetIsLongCharacterMember(charset, $0.value) }
    }
    static func recommended(_ all: [Family], words: String = "") -> [Family] {
        let latin = ["Baskerville", "Palatino", "Georgia", "Helvetica Neue", "Avenir Next", "Optima", "Menlo",
                     "Snell Roundhand", "Bradley Hand"].compactMap { name in all.first { $0.id == name } }
        let hasCJK = !cjkScalars(words).isEmpty
        let cjk = ["Songti SC", "Kaiti SC", "Yuanti SC", "HanziPen SC", "Hannotate SC", "Xingkai SC",
                   "PingFang SC", "Libian SC", "Baoli SC"].compactMap { name in all.first { $0.id == name } }
        if hasCJK {
            let native = cjk.filter { coversCJK($0.regular.id, words: words) }
            return native + latin + cjk.filter { family in !native.contains { $0.id == family.id } }
        }
        return latin + cjk
    }
    /// Faces the system already knows answer without registering anything. Registering the Mac's font files builds
    /// CoreText's local registry, and any font made on the main thread meanwhile waits for it (about a second), so
    /// it happens only for a face Catalyst cannot find by itself, or when the font menu opens.
    static func exists(_ name: String) -> Bool {
        if found(name) { return true }
        _ = macFonts
        return found(name)
    }
    private static func found(_ name: String) -> Bool {
        CTFontCopyPostScriptName(CTFontCreateWithName(name as CFString, 24, nil)) as String == name
    }
    static func label(_ name: String) -> String {
        let font = CTFontCreateWithName(name as CFString, 24, nil)
        guard CTFontCopyPostScriptName(font) as String == name else { return name }
        return CTFontCopyFullName(font) as String
    }

    /// CoreText's shaped runs supply fallback (including colour emoji). Union the actual glyph paths with the
    /// line's image bounds: typographic advances alone clip italic overhangs and long script swashes.
    static func image(_ words: String, postScriptName: String, points: CGFloat = 180,
                      maxWidth: CGFloat = 7000, maxHeight: CGFloat = 8000) -> CGImage? {
        guard exists(postScriptName) else { return nil }
        var points = points
        for _ in 0..<16 {
            let font = CTFontCreateWithName(postScriptName as CFString, points, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(words.prefix(80)), attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
            ]))
            var bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            bounds = bounds.union(CTLineGetImageBounds(line, nil))
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let n = CTRunGetGlyphCount(run)
                let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                var glyphs = [CGGlyph](repeating: 0, count: n), positions = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &positions)
                for i in 0..<n {
                    if let path = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
                        bounds = bounds.union(path.boundingBoxOfPath.offsetBy(dx: positions[i].x, dy: positions[i].y))
                    }
                }
            }
            guard !bounds.isNull, bounds.width > 0, bounds.height > 0 else { return nil }
            let pad = max(3, ceil(points * 0.025))
            let w = Int(ceil(bounds.width + pad * 2)), h = Int(ceil(bounds.height + pad * 2))
            if CGFloat(w) > maxWidth || CGFloat(h) > maxHeight { points *= 0.7; continue }
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                  let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            ctx.textPosition = CGPoint(x: pad - bounds.minX, y: pad - bounds.minY)
            CTLineDraw(line, ctx)
            // Emoji retain their full raster coverage; like other marks, their colour is supplied by the fill tools.
            for i in 0..<(w * h) { let a = bytes[i * 4 + 3]; bytes[i * 4] = a; bytes[i * 4 + 1] = a; bytes[i * 4 + 2] = a }
            return ctx.makeImage()
        }
        return nil
    }
    static func png(_ words: String, postScriptName: String) -> Data? {
        guard let image = image(words, postScriptName: postScriptName) else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
