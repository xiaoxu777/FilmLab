//  ExportCameraCaption.swift — the camera, its settings and the film on an exported file: 导出's 相机信息.
//
//  The owner, 2026-12-21: "我还希望分享卡片还可以加相机参数和品牌还有 logo 这样的，还有用的哪一款胶片的". Round 1 (Futura's
//  tracked capitals, a hairline, the brand's colours) was "莫名土土的"; of the three quieter sheets that followed the owner
//  gave users all three ("123 的方案都给到用户"), and asked for the brands' own logos ("要用官方 logo 图").
//
//  - **Four layouts** (`Layout`): `bar` (1 一行: the logo at the left of the border's widened bottom edge, one grey line
//    at the right; the FilmLab code, bare, at the far right when the mark is on the paper too), `label` (2 居中: the
//    logo centred under the picture, a grey line under it, the film lighter under that), `gallery` (3 画廊标签: three
//    small lines at the left, as a gallery's label) and `photo` (照片上: two lines in the photograph's lower left).
//    The first three need 四周加边; without a border they fall to `photo`, as the mark's 白边上 falls to the photograph.
//  - **The brand is its own logo** (`Resources/CameraLogos`, `logo(brand:)`), in one ink with the words; a badge (Leica's
//    red dot) in its own colours. A brand FilmLab has no logo of is set in words, normalised from EXIF's Make
//    (`brand(make:)`: "NIKON CORPORATION" → NIKON). The model loses the brand it repeats ("LEICA Q3" → Q3) and Sony's
//    and Nikon's codes read as their names ("ILCE-7RM5" → α7R V, "Z 7_2" → Z 7II).
//  - **One quiet face**: Avenir Next (`font`), small and grey, no capitals forced, no hairlines; sizes are shares of
//    the picture's √(width × height) in the file (`ExportCaptionMetrics`), so a portrait and a landscape match.
//  - **What is missing is left out**: a frame whose file has no EXIF shows its film; a line with nothing on it is not
//    drawn; a caption with nothing at all is none.
//  - **The page agrees** (trap 33): the file and the page both lay the caption out here (`arrange`) and draw the very
//    image (`plate`); the band it needs is `ExportCaptionMetrics.band`, which `ExportFrameLayout.make` widens the
//    border's bottom edge for, so the page's sheet is the file's.
//
//  No UIKit, no engine: `tools/camera_caption_selftest.swift` formats, normalises, lays out and stamps on this Mac.

import CoreGraphics
import CoreText
import Foundation
import ImageIO

enum ExportCameraCaption {
    enum Layout: String, Codable, CaseIterable, Sendable {
        /// 1 一行: the logo and one line on the border's widened bottom edge.
        case bar
        /// 2 居中: centred under the picture.
        case label
        /// 3 画廊标签: three small lines at the left under the picture.
        case gallery
        /// 照片上: the photograph's lower left.
        case photo

        /// On the paper under the picture: needs 四周加边.
        var onPaper: Bool { self != .photo }
    }

    /// What the caption says. The camera is the brand and the model together.
    struct Items: Codable, Hashable, Sendable {
        var camera = true
        /// Off at first: the owner's sheets 1 and 2 are without it, and round 1's fault was too much said.
        var lens = false
        var exposure = true
        var film = true
        var date = false
    }

    // MARK: - the file's facts

    /// The photograph's EXIF as ImageIO reads it, raw.
    struct Facts: Hashable, Sendable {
        var make = "", model = "", lens = ""
        var focal: Double?
        var fNumber: Double?
        var seconds: Double?
        var iso: Int?
        /// "2026.10.03": DateTimeOriginal's day as the camera wrote it (no time zone moves it).
        var date: String?

        static func of(_ props: [CFString: Any]) -> Facts {
            let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
            func str(_ d: [CFString: Any], _ k: CFString) -> String { ((d[k] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            func num(_ k: CFString) -> Double? { (exif[k] as? NSNumber)?.doubleValue.nonZeroFinite }
            var f = Facts()
            f.make = str(tiff, kCGImagePropertyTIFFMake)
            f.model = str(tiff, kCGImagePropertyTIFFModel)
            f.lens = str(exif, kCGImagePropertyExifLensModel)
            if f.lens.isEmpty { f.lens = str(aux, kCGImagePropertyExifAuxLensModel) }
            f.focal = num(kCGImagePropertyExifFocalLength)
            f.fNumber = num(kCGImagePropertyExifFNumber)
            f.seconds = num(kCGImagePropertyExifExposureTime)
            f.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber])?.first?.intValue
            if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String ?? exif[kCGImagePropertyExifDateTimeDigitized] as? String {
                f.date = day(s)
            }
            return f
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var kept: [String: Facts] = [:]

        /// A file's facts, read once (the header only) and kept for the run.
        static func read(_ url: URL) -> Facts {
            let key = url.standardizedFileURL.path
            lock.lock()
            if let hit = kept[key] { lock.unlock(); return hit }
            lock.unlock()
            var f = Facts()
            if let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                f = of(props)
            }
            lock.lock(); kept[key] = f; lock.unlock()
            return f
        }
    }

    /// "2026:10:03 14:22:01" → "2026.10.03"; nil for anything else (an unset date is "0000:00:00").
    static func day(_ exif: String) -> String? {
        let parts = exif.prefix(10).split(separator: ":")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1800...2999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
        return String(format: "%04d.%02d.%02d", y, m, d)
    }

    // MARK: - the words

    /// "1/250s", "1/8000s", "0.5s", "1.3s", "30s".
    static func shutter(_ t: Double) -> String? {
        guard t.isFinite, t > 0 else { return nil }
        #if CAMERA_CAPTION_SELFTEST
        if broken == .shutterTruncates { return "1/\(Int(1 / t))s" }
        #endif
        if t < 0.4 { return "1/\(Int((1 / t).rounded()))s" }
        if t < 10 { return trimmed((t * 10).rounded() / 10) + "s" }
        return "\(Int(t.rounded()))s"
    }

    /// "f/2.8", "f/8", "f/11"; under f/1 to the hundredth ("f/0.95").
    static func aperture(_ f: Double) -> String? {
        guard f.isFinite, f > 0 else { return nil }
        if f < 1 { return "f/" + String(format: "%g", (f * 100).rounded() / 100) }
        return "f/" + trimmed((f * 10).rounded() / 10)
    }

    /// "35mm", "4.3mm".
    static func focal(_ mm: Double) -> String? {
        guard mm.isFinite, mm > 0 else { return nil }
        return (mm < 10 ? trimmed((mm * 10).rounded() / 10) : "\(Int(mm.rounded()))") + "mm"
    }

    static func iso(_ n: Int) -> String? { n > 0 ? "ISO \(n)" : nil }

    /// "23mm   f/2.8   1/250s   ISO 400": what is known, in that order.
    static func exposure(_ f: Facts) -> String? {
        let parts = [f.focal.flatMap(focal), f.fNumber.flatMap(aperture), f.seconds.flatMap(shutter), f.iso.flatMap(iso)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "   ")
    }

    private static func trimmed(_ x: Double) -> String {
        x == x.rounded() ? "\(Int(x))" : String(format: "%.1f", x)
    }

    /// The brand as the caption sets it, from EXIF's Make: "NIKON CORPORATION" → NIKON, "LEICA CAMERA AG" → LEICA,
    /// "RICOH IMAGING COMPANY, LTD." → RICOH, "OM Digital Solutions" → OM SYSTEM. Nil for none.
    static func brand(make raw: String) -> String? {
        let up = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(with: Locale(identifier: "en_US_POSIX"))
        guard !up.isEmpty else { return nil }
        #if CAMERA_CAPTION_SELFTEST
        if broken == .brandRaw { return up }
        #endif
        let known: [(String, String)] = [
            ("OM DIGITAL", "OM SYSTEM"), ("EASTMAN KODAK", "KODAK"), ("KONICA MINOLTA", "KONICA MINOLTA"),
            ("FUJI PHOTO FILM", "FUJIFILM"), ("FUJIFILM", "FUJIFILM"), ("NIKON", "NIKON"), ("LEICA", "LEICA"),
            ("HASSELBLAD", "HASSELBLAD"), ("OLYMPUS", "OLYMPUS"), ("RICOH", "RICOH"), ("PENTAX", "PENTAX"),
            ("PHASE ONE", "PHASE ONE"), ("CANON", "CANON"), ("SONY", "SONY"), ("PANASONIC", "PANASONIC"),
            ("CARL ZEISS", "ZEISS"), ("ZEISS", "ZEISS"), ("MAMIYA", "MAMIYA"), ("DJI", "DJI"), ("GOPRO", "GOPRO"),
            ("APPLE", "APPLE"), ("XIAOMI", "XIAOMI"), ("SAMSUNG", "SAMSUNG"),
        ]
        for (prefix, name) in known where up.hasPrefix(prefix) { return name }
        // Otherwise the words before the company's own: CORPORATION, CO., LTD., INC., AG, GMBH, IMAGING, CAMERA…
        let tail: Set<String> = ["CORPORATION", "CORP", "CO", "COMPANY", "LTD", "LIMITED", "INC", "AG", "GMBH", "A/S",
                                 "IMAGING", "CAMERA", "CAMERAS", "OPTICAL", "ELECTRONICS", "DIGITAL", "SOLUTIONS", "S.A.", "SA"]
        var words = up.replacingOccurrences(of: ",", with: " ").split(separator: " ").map {
            $0.hasSuffix(".") && $0 != "S.A." ? String($0.dropLast()) : String($0)
        }
        while words.count > 1, let last = words.last, tail.contains(last) { words.removeLast() }
        let name = words.joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// The model as the caption sets it: without the brand it repeats ("LEICA Q3" → Q3, "Canon EOS R5" → EOS R5), Sony's
    /// codes as their names ("ILCE-7RM5" → α7R V, "DSC-RX100M7" → RX100 VII), Nikon's marks as written on the camera
    /// ("Z 7_2" → Z 7II). Nil for none.
    static func model(_ raw: String, make: String) -> String? {
        var m = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return nil }
        #if CAMERA_CAPTION_SELFTEST
        if broken == .brandRaw { return m }
        #endif
        var names: [String] = []
        if let b = brand(make: make) { names.append(b) }
        if let first = make.split(separator: " ").first { names.append(String(first).uppercased()) }
        for name in names {
            let up = m.uppercased(with: Locale(identifier: "en_US_POSIX"))
            if up.hasPrefix(name + " ") || up.hasPrefix(name + "-") {
                m = String(m.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        if let sony = sonyName(m) { m = sony }
        if brand(make: make) == "NIKON", let r = m.range(of: #"_([2-9])$"#, options: .regularExpression),
           let n = Int(m[r].dropFirst()) {
            m = m.replacingCharacters(in: r, with: roman(n))
        }
        return m.isEmpty ? nil : m
    }

    /// "ILCE-7RM5" → "α7R V", "ILCE-6700" → "α6700", "ILCE-1" → "α1", "DSC-RX100M7" → "RX100 VII", "DSC-RX1RM2" → "RX1R II".
    /// α as Sony writes it: the caption's face (Avenir Next) has the letter (Futura, round 1's, had not: "alpha 都不知道是个
    /// 什么字体").
    private static func sonyName(_ m: String) -> String? {
        for (pattern, lead) in [(#"^ILCE-(\d+[A-Z]*?)(?:M(\d+))?$"#, "α"), (#"^DSC-(RX\d+[A-Z]*?)(?:M(\d+))?$"#, "")] {
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let hit = re.firstMatch(in: m, range: NSRange(m.startIndex..., in: m)),
                  let base = Range(hit.range(at: 1), in: m) else { continue }
            var name = lead + m[base]
            if let mark = Range(hit.range(at: 2), in: m), let n = Int(m[mark]) { name += " " + roman(n) }
            return name
        }
        return nil
    }

    private static func roman(_ n: Int) -> String {
        ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"][max(0, min(10, n))]
    }

    /// A lens name worth writing: not empty, not "----", not a placeholder of zeros.
    static func lens(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.contains(where: { $0.isLetter }), !t.hasPrefix("0.0 mm") else { return nil }
        return t
    }

    // MARK: - one frame's caption

    /// What a frame's file says, laid out one way: the batch's order carries it, the page draws it.
    struct Caption: Hashable, Sendable {
        var layout: Layout
        var brand: String?
        var model: String?
        var lens: String?
        var exposure: String?
        /// "Kodak Portra 400 · Supra Endura", set in capitals when drawn.
        var film: String?
        var date: String?
        /// The language the words are set in: picks the CJK face (a film's name is Latin; a lens may not be).
        var language: String? = nil
        /// The photograph on the finished picture (unit, y down), as `ExportCreditMark.Mark.box`.
        var box = CGRect(x: 0, y: 0, width: 1, height: 1)
        /// On the photograph, the ink the page decided from the frame's picture; nil, the file's corner decides.
        var tone: ExportCreditMark.Tone? = nil

        var isEmpty: Bool { [brand, model, lens, exposure, film, date].allSatisfy { $0 == nil } }
    }

    static func caption(_ facts: Facts, items: Items, film: String?, layout: Layout, language: String?) -> Caption? {
        var c = Caption(layout: layout, language: language)
        if items.camera {
            c.brand = brand(make: facts.make)
            c.model = model(facts.model, make: facts.make)
        }
        if items.lens { c.lens = lens(facts.lens) }
        if items.exposure { c.exposure = exposure(facts) }
        if items.film { c.film = film.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        if items.date { c.date = facts.date }
        return c.isEmpty ? nil : c
    }

    // MARK: - the brand's logo

    /// A brand's own logo (the owner, 2026-12-21: "要用官方 logo 图"): `Resources/CameraLogos/<key>.pdf`, each the SVG
    /// Wikimedia Commons publishes, drawn to a vector PDF cut to its ink (`SOURCES.txt` there; `tools/camera_logos`).
    struct Logo: Hashable, Sendable {
        var key: String
        /// The ink's width over its height.
        var aspect: Double
        /// It carries its own ground (Leica's red dot, Nikon's yellow square, Xiaomi's tile): always its own colours,
        /// never one ink, which would leave a blot.
        var badge: Bool
    }

    /// The brand (as `brand(make:)` sets it) → its logo's file.
    static let logoKeys: [String: String] = [
        "SONY": "sony", "CANON": "canon", "NIKON": "nikon", "FUJIFILM": "fujifilm", "LEICA": "leica", "HASSELBLAD": "hasselblad",
        // Panasonic's cameras carry LUMIX on their face.
        "PANASONIC": "lumix", "RICOH": "ricoh", "PENTAX": "pentax", "OLYMPUS": "olympus", "PHASE ONE": "phaseone",
        "MAMIYA": "mamiya", "KODAK": "kodak", "ZEISS": "zeiss", "DJI": "dji", "GOPRO": "gopro", "APPLE": "apple",
        "XIAOMI": "xiaomi", "SAMSUNG": "samsung",
    ]
    static let badges: Set<String> = ["leica", "nikon", "xiaomi", "zeiss", "gopro"]

    /// Where the PDFs are: the app's `CameraLogos` folder; a self-test sets the tree's.
    nonisolated(unsafe) static var logoFolder: URL? = Bundle.main.url(forResource: "CameraLogos", withExtension: nil)
    private static let logoLock = NSLock()
    nonisolated(unsafe) private static var logoDocs: [String: CGPDFDocument?] = [:]

    private static func document(_ key: String) -> CGPDFDocument? {
        logoLock.lock(); defer { logoLock.unlock() }
        if let hit = logoDocs[key] { return hit }
        let doc = logoFolder.flatMap { CGPDFDocument($0.appending(path: key + ".pdf") as CFURL) }
        logoDocs[key] = doc
        return doc
    }

    /// The brand's logo, nil where FilmLab has none (the brand is then set in words).
    static func logo(brand: String?) -> Logo? {
        #if CAMERA_CAPTION_SELFTEST
        if broken == .noLogo { return nil }
        #endif
        guard let brand, let key = logoKeys[brand], let page = document(key)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        return Logo(key: key, aspect: Double(box.width / box.height), badge: badges.contains(key))
    }

    /// The logo's height beside words of capitals `cap` high: a wordmark's ink a little over the words', at most `widest`
    /// capitals wide (HASSELBLAD is twelve times as wide as it is high); a badge `badge` high.
    static func logoHeight(_ logo: Logo, cap: Double, badge: Double, widest: Double = 8.5) -> Double {
        if logo.badge { return badge.rounded() }
        // What reaches past the capitals: Olympus's swoosh, Mamiya's "y", DJI's and Apple's shapes.
        let lift = ["olympus": 1.3, "mamiya": 1.3, "dji": 1.7, "apple": 1.55, "kodak": 1.1, "canon": 1.12][logo.key] ?? 1.0
        return min(cap * lift, cap * widest / logo.aspect).rounded()
    }

    // MARK: - the layout

    /// One line of words, placed: `at` is its baseline's start, y down, in the plan's pixels.
    struct Run: Hashable, Sendable {
        var text: String
        var size: Double
        var tracking: Double
        var role: Role
        /// Avenir Next Medium (the model beside the logo), else Regular.
        var strong = false
        var at: CGPoint
    }

    /// The words' ink, darkest first: the model; the lens and the settings; the film and the day.
    enum Role: Int, Hashable, Sendable { case primary, secondary, tertiary }

    /// A logo placed: `rect` in the plan's pixels, y down.
    struct LogoRun: Hashable, Sendable {
        var key: String
        var rect: CGRect
        var badge: Bool
    }

    /// The caption drawn: its words and logo in its own pixels (y down), its image `bleed` larger on every side.
    struct Plan: Hashable, Sendable {
        var layout: Layout
        var runs: [Run]
        var logos: [LogoRun] = []
        var size: PixelSize
        var language: String?
        var tone: ExportCreditMark.Tone
        var shadow: Bool
        var bleed: Int
        /// The font size the layout's main words are set at (the self-test reads it; the shadow and the probe of the
        /// photograph's light scale with it).
        var cap: Double
    }

    struct Placed: Equatable, Sendable {
        var plan: Plan
        /// On the file, y down, whole pixels; the image covers `plateRect`.
        var rect: CGRect
        var onBand: Bool
        var plateRect: CGRect { rect.insetBy(dx: -CGFloat(plan.bleed), dy: -CGFloat(plan.bleed)) }
    }

    // MARK: - the type

    /// The caption's face (the owner's second round, 2026-12-21: of Futura's tracked capitals "莫名土土的"; the three
    /// quieter sheets, all given to users: "123 的方案都给到用户"): Avenir Next Regular, Medium for the model beside the
    /// logo. It has α, so Sony's names are written as Sony writes them. The CJK falls back to the light face of the words'
    /// language, as the FilmLab mark's does.
    static func font(size: Double, strong: Bool, language: String?) -> CTFont {
        let base = CTFontCreateWithName((strong ? "AvenirNext-Medium" : "AvenirNext-Regular") as CFString, size, nil)
        let cjk: String
        switch language {
        case "ja"?: cjk = "HiraginoSans-W3"
        case let l? where l.hasPrefix("zh-Hant"): cjk = "PingFangTC-Light"
        default: cjk = "PingFangSC-Light"
        }
        let cascade = CTFontDescriptorCreateWithAttributes(
            [kCTFontCascadeListAttribute: [CTFontDescriptorCreateWithNameAndSize(cjk as CFString, size)]] as CFDictionary)
        return CTFontCreateCopyWithAttributes(base, size, nil, cascade)
    }

    static func line(_ s: String, size: Double, strong: Bool, tracking: Double, language: String?, colour: CGColor) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size: size, strong: strong, language: language),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
        ]
        if tracking != 0 { attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = tracking * size }
        if let language { attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
    }

    /// The words' ink about their baseline's start, y up.
    static func inkBounds(_ s: String, size: Double, strong: Bool, tracking: Double, language: String?) -> CGRect {
        guard !s.isEmpty, let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return .zero }
        return CTLineGetImageBounds(line(s, size: size, strong: strong, tracking: tracking, language: language,
                                         colour: CGColor(gray: 0, alpha: 1)), ctx)
    }

    /// The capitals' height at `size`.
    static func capHeight(_ size: Double) -> Double { size * capPerSize }
    private static let capPerSize: Double = Double(CTFontGetCapHeight(font(size: 100, strong: false, language: nil))) / 100

    /// No words' capitals smaller than this many pixels: below it the words are a smudge, and the caption is left out.
    static let leastCap = 6.0

    /// The words a little apart, as the sheets set them.
    private static let tracking = 0.03

    /// A run (or a logo) laid in file pixels (y down) and its ink there.
    private struct Laid {
        var run: Run?
        var logo: LogoRun? = nil
        var ink: CGRect
        func moved(_ dx: Double, _ dy: Double) -> Laid {
            var l = self
            l.run?.at.x += dx; l.run?.at.y += dy
            l.logo?.rect.origin.x += dx; l.logo?.rect.origin.y += dy
            l.ink.origin.x += dx; l.ink.origin.y += dy
            return l
        }
    }
    private enum Align { case left, centre, right }

    /// Words whose capitals' middle is on `midY`.
    private static func lay(_ text: String, size: Double, strong: Bool = false, role: Role, language: String?,
                            x: Double, midY: Double, align: Align = .left) -> Laid {
        let ink = inkBounds(text, size: size, strong: strong, tracking: tracking, language: language)
        let baseline = midY + capHeight(size) / 2
        // The ink's left edge from `x` itself, the run's start from it (not back again: x − a + a is not always x).
        let left: Double
        switch align {
        case .left: left = x
        case .centre: left = x - Double(ink.width) / 2
        case .right: left = x - Double(ink.width)
        }
        let inkDown = CGRect(x: left, y: baseline - Double(ink.maxY), width: Double(ink.width), height: Double(ink.height))
        return Laid(run: Run(text: text, size: size, tracking: tracking, role: role, strong: strong,
                             at: CGPoint(x: left - Double(ink.minX), y: baseline)), ink: inkDown)
    }

    private static func layLogo(_ logo: Logo, height: Double, x: Double, midY: Double, align: Align = .left) -> Laid {
        let w = (height * logo.aspect).rounded()
        let left: Double
        switch align {
        case .left: left = x
        case .centre: left = (x - w / 2).rounded()
        case .right: left = x - w
        }
        let r = CGRect(x: left, y: (midY - height / 2).rounded(), width: w, height: height)
        return Laid(run: nil, logo: LogoRun(key: logo.key, rect: r, badge: logo.badge), ink: r)
    }

    /// The brand: its logo `height` high (a badge `badge` high), else its name in Medium at `size` — at `x`, on `midY`.
    private static func brand(_ c: Caption, logo: Logo?, height: Double, badge: Double, size: Double, x: Double, midY: Double,
                              align: Align = .left) -> Laid? {
        if let logo { return layLogo(logo, height: logoHeight(logo, cap: height, badge: badge), x: x, midY: midY, align: align) }
        if let b = c.brand { return lay(b, size: size, strong: true, role: .primary, language: c.language, x: x, midY: midY, align: align) }
        return nil
    }

    private static func span(_ laid: [Laid]) -> (minX: Double, maxX: Double, minY: Double, maxY: Double) {
        (laid.map { Double($0.ink.minX) }.min() ?? 0, laid.map { Double($0.ink.maxX) }.max() ?? 0,
         laid.map { Double($0.ink.minY) }.min() ?? 0, laid.map { Double($0.ink.maxY) }.max() ?? 0)
    }

    private static func joined(_ parts: [String?], _ separator: String) -> String? {
        let s = parts.compactMap { $0 }.joined(separator: separator)
        return s.isEmpty ? nil : s
    }

    /// The scales a caption is tried at before it gives up.
    private static let scales = [1.0, 0.9, 0.8, 0.7, 0.6]

    /// 1 一行: on `band` under `picture` (file pixels, y down): the logo at the picture's left, one grey line ending at
    /// `right` — the model, the lens, the settings, the film, the day; the lens and the day go before the words shrink.
    private static func bar(_ c: Caption, picture: CGRect, band: CGRect, right: Double) -> (laid: [Laid], cap: Double)? {
        let U = ExportCaptionMetrics.unit(Double(picture.width), Double(picture.height))
        let mid = Double(band.midY)
        let logo = logo(brand: c.brand)
        let gap = "     "
        // The film alone, without the paper it is printed on: one line, as the sheet has it.
        let film = c.film?.components(separatedBy: " · ").first
        let full = joined([c.model, c.lens, c.exposure, film, c.date], gap)
        let shorter = [full, joined([c.model, c.exposure, film, c.date], gap), joined([c.model, c.exposure, film], gap)]
        let shortest = [joined([c.model, c.exposure], gap), joined([c.model, film], gap), c.model]
        var attempts: [(Double, String?)] = scales.flatMap { k in shorter.map { (k, $0) } }
        attempts += scales.flatMap { k in shortest.map { (k, $0) } }
        var tried = Set<String>()
        for (k, text) in attempts {
            guard tried.insert("\(k) \(text ?? "")").inserted else { continue }
            let size = ExportCaptionMetrics.lineText * U * k, h = (ExportCaptionMetrics.lineLogo * U * k).rounded()
            guard capHeight(size) >= leastCap else { continue }
            var laid: [Laid] = []
            var leftEnd = Double(picture.minX)
            if let b = brand(c, logo: logo, height: h, badge: (h * 1.9).rounded(), size: size, x: leftEnd, midY: mid) {
                laid.append(b); leftEnd = Double(b.ink.maxX)
            }
            var rightStart = right
            if let text {
                let l = lay(text, size: size, role: .secondary, language: c.language, x: right, midY: mid, align: .right)
                laid.append(l); rightStart = Double(l.ink.minX)
            }
            guard !laid.isEmpty else { return nil }
            let s = span(laid)
            let clear = laid.count < 2 || leftEnd + 0.03 * U <= rightStart
            if clear, rightStart >= Double(picture.minX), s.minY >= Double(band.minY), s.maxY <= Double(band.maxY) {
                return (laid, size)
            }
        }
        return nil
    }

    /// 2 居中: centred under `picture` on `band`: the logo, under it the model, the lens and the settings, under that the
    /// film and the day, lighter. Moved left, clear of `avoid` (the FilmLab mark on the same paper).
    private static func label(_ c: Caption, picture: CGRect, band: CGRect, avoid: Double?) -> (laid: [Laid], cap: Double)? {
        let U = ExportCaptionMetrics.unit(Double(picture.width), Double(picture.height))
        let logo = logo(brand: c.brand)
        let first = joined([c.model, c.lens, c.exposure], "   ·   ")
        let second = joined([c.film, c.date], "   ·   ")
        for k in scales {
            let h = (ExportCaptionMetrics.centreLogo * U * k).rounded()
            let s1 = ExportCaptionMetrics.centreText * U * k, s2 = ExportCaptionMetrics.centreSmall * U * k
            guard capHeight(s2) >= leastCap else { return nil }
            let g1 = (ExportCaptionMetrics.centreGap * U * k).rounded(), g2 = (ExportCaptionMetrics.centreGap2 * U * k).rounded()
            // Each row laid about x = 0 and its own middle, then stacked.
            var rows: [(laid: Laid, gap: Double)] = []
            if let b = brand(c, logo: logo, height: h, badge: (h * 1.8).rounded(), size: s1, x: 0, midY: 0, align: .centre) {
                rows.append((b, g1))
            }
            if let first { rows.append((lay(first, size: s1, role: .secondary, language: c.language, x: 0, midY: 0, align: .centre), g2)) }
            if let second { rows.append((lay(second, size: s2, role: .tertiary, language: c.language, x: 0, midY: 0, align: .centre), 0)) }
            guard !rows.isEmpty else { return nil }
            // A text row's height is its capitals' (its ink's middle sits on them), a logo's its own.
            func height(_ l: Laid) -> Double { l.logo != nil ? Double(l.ink.height) : capHeight(l.run!.size) }
            var block = 0.0
            for (i, r) in rows.enumerated() { block += height(r.laid) + (i < rows.count - 1 ? r.gap : 0) }
            var y = (Double(band.midY) - block / 2).rounded()
            var laid: [Laid] = []
            for r in rows {
                let hh = height(r.laid)
                laid.append(r.laid.moved(0, y + hh / 2))
                y += hh + r.gap
            }
            let half = laid.map { Double($0.ink.width) / 2 }.max() ?? 0
            var cx = Double(picture.midX)
            if let avoid, cx + half + U * 0.025 > avoid { cx = avoid - U * 0.025 - half }
            cx = cx.rounded()
            laid = laid.map { $0.moved(cx, 0) }
            let s = span(laid)
            if s.minX >= Double(picture.minX), s.minY >= Double(band.minY), s.maxY <= Double(band.maxY) { return (laid, s1) }
        }
        return nil
    }

    /// 3 画廊标签: three small lines at the picture's left on `band`, as a gallery's label: the logo and the model; the
    /// lens and the settings; the film and the day. Clear of `avoid` (the FilmLab mark at the paper's right).
    private static func gallery(_ c: Caption, picture: CGRect, band: CGRect, avoid: Double?) -> (laid: [Laid], cap: Double)? {
        let U = ExportCaptionMetrics.unit(Double(picture.width), Double(picture.height))
        let logo = logo(brand: c.brand)
        let settings = joined([c.lens, c.exposure], "    ")
        let film = joined([c.film, c.date], "    ")
        let x = Double(picture.minX)
        let limit = avoid.map { $0 - U * 0.025 } ?? Double(picture.maxX)
        for k in scales {
            let h = (ExportCaptionMetrics.galleryLogo * U * k).rounded()
            let s0 = ExportCaptionMetrics.galleryModel * U * k, s1 = ExportCaptionMetrics.galleryText * U * k
            guard capHeight(s1) >= leastCap else { return nil }
            let g = (ExportCaptionMetrics.galleryGap * U * k).rounded()
            var laid: [Laid] = []
            // The first row about y = 0: a wordmark's foot on the model's baseline; a badge with the model on its middle.
            var rowFoot = 0.0
            var at = x
            if let b = brand(c, logo: logo, height: h, badge: (h * 1.8).rounded(), size: s0, x: at, midY: 0) {
                let b2 = b.logo.map { $0.badge } == false ? b.moved(0, -Double(b.ink.maxY) + capHeight(s0) / 2) : b
                laid.append(b2); at = Double(b2.ink.maxX) + (U * 0.0098 * k).rounded()
            }
            if let m = c.model { laid.append(lay(m, size: s0, strong: true, role: .primary, language: c.language, x: at, midY: 0)) }
            if !laid.isEmpty { rowFoot = span(laid).maxY }
            var rowsBelow: [(String, Role)] = []
            if let settings { rowsBelow.append((settings, .secondary)) }
            if let film { rowsBelow.append((film, .tertiary)) }
            var y = laid.isEmpty ? -g : max(rowFoot, capHeight(s0) / 2)
            for (i, r) in rowsBelow.enumerated() {
                y += (i == 0 ? g : (g * 0.8).rounded())
                laid.append(lay(r.0, size: s1, role: r.1, language: c.language, x: x, midY: y + capHeight(s1) / 2))
                y += capHeight(s1)
            }
            guard !laid.isEmpty else { return nil }
            let s = span(laid)
            let dy = (Double(band.midY) - (s.minY + s.maxY) / 2).rounded()
            laid = laid.map { $0.moved(0, dy) }
            let t = span(laid)
            if t.maxX <= limit, t.minY >= Double(band.minY), t.maxY <= Double(band.maxY) { return (laid, s0) }
        }
        return nil
    }

    /// 照片上: the lower left of `box` (the photograph), clear of `avoid` (the FilmLab mark on the photograph): the logo and
    /// the model, under them one line, shortened until it fits.
    private static func photo(_ c: Caption, box: CGRect, avoid: CGRect?) -> (laid: [Laid], cap: Double)? {
        let U = ExportCaptionMetrics.unit(Double(box.width), Double(box.height))
        let S = Double(min(box.width, box.height))
        let inset = max(2, (ExportCreditMetrics.margin * S).rounded())
        let x = Double(box.minX) + inset, bottom = Double(box.maxY) - inset
        let limit = avoid.map { Double($0.minX) - 0.02 * U } ?? Double(box.maxX) - inset
        let logo = logo(brand: c.brand)
        let seconds: [[String?]] = [[c.lens, c.exposure, c.film, c.date], [c.exposure, c.film, c.date], [c.exposure, c.film],
                                    [c.exposure], [c.film], []]
        var tried = Set<String>()
        for parts in seconds {
            let second = joined(parts, "    ")
            guard tried.insert(second ?? "").inserted else { continue }
            let hasFirst = c.brand != nil || c.model != nil
            guard hasFirst || second != nil else { continue }
            for k in scales {
                let h = (ExportCaptionMetrics.photoLogo * U * k).rounded()
                let s0 = ExportCaptionMetrics.photoModel * U * k, s1 = ExportCaptionMetrics.photoText * U * k
                guard capHeight(s1) >= leastCap else { break }
                let g = (ExportCaptionMetrics.photoGap * U * k).rounded()
                var laid: [Laid] = []
                var first: [Laid] = []
                var at = x
                if let b = brand(c, logo: logo, height: h, badge: (h * 1.8).rounded(), size: s0, x: at, midY: 0) {
                    let b2 = b.logo.map { $0.badge } == false ? b.moved(0, -Double(b.ink.maxY) + capHeight(s0) / 2) : b
                    first.append(b2); at = Double(b2.ink.maxX) + (U * 0.0098 * k).rounded()
                }
                if let m = c.model { first.append(lay(m, size: s0, strong: true, role: .primary, language: c.language, x: at, midY: 0)) }
                var foot = bottom
                if let second {
                    let l = lay(second, size: s1, role: .secondary, language: c.language, x: x, midY: bottom - capHeight(s1) / 2)
                    laid.append(l); foot = bottom - capHeight(s1) - g
                }
                if !first.isEmpty {
                    let f = span(first)
                    laid += first.map { $0.moved(0, foot - max(f.maxY, capHeight(s0) / 2)) }
                }
                // A descender ("/", "y") is lifted inside the margin with the rest.
                let lift = span(laid).maxY - bottom
                if lift > 0 { laid = laid.map { $0.moved(0, -lift) } }
                let s = span(laid)
                if s.maxX <= limit, s.minY >= Double(box.minY) + inset { return (laid, s1) }
            }
        }
        return nil
    }

    /// Where the caption goes and how it is drawn. `picture`: the finished picture on the file (y down); `band` the paper
    /// under it (nil without a border holding one); `mark` the FilmLab mark already placed there, kept clear of.
    static func place(_ c: Caption, picture file: CGRect, band fileBand: CGRect?, mark fileMark: ExportCreditMark.Placed?,
                      tone: ExportCreditMark.Tone?) -> Placed? {
        guard !c.isEmpty, file.width > 0, file.height > 0 else { return nil }
        // Laid out on the picture's own pixels (origin 0), then moved to the picture's place on the file in whole pixels:
        // the page, which knows only the picture, makes the same plan, and the file's sheet moves it by the same amount.
        let origin = CGPoint(x: file.minX.rounded(), y: file.minY.rounded())
        let picture = CGRect(origin: .zero, size: file.size)
        // The band starts at the picture's foot (`ExportFrameLayout.bandOutput`): placed from the picture's height, so a
        // picture at a fraction of a pixel on the file lays out as it does on the page.
        let band = fileBand.map { b in
            abs(b.minY - file.maxY) < 1 ? CGRect(x: b.minX - origin.x, y: file.height, width: b.width, height: b.height)
                                        : b.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        var mark = fileMark
        if let m = fileMark { mark?.rect = m.rect.offsetBy(dx: -origin.x, dy: -origin.y) }
        let layout: Layout = c.layout.onPaper && band == nil ? .photo : c.layout
        // The mark on the paper has its code's right edge on the picture's (`ExportCreditMark.place`): its left edge from
        // that, not from its rect on the file, which is rounded where the file has the picture (the page has it at 0).
        let markOnBandLeft = mark.flatMap { m in
            m.onBand ? Double(picture.maxX) + Double(ExportCreditMark.quiet * m.plan.module) - Double(m.plan.size.width) : nil
        }
        #if CAMERA_CAPTION_SELFTEST
        let avoid = broken == .overlapsMark ? nil : markOnBandLeft
        let avoidOnPhoto = broken == .overlapsMark ? nil : mark.flatMap { $0.onBand ? nil : $0.rect }
        #else
        let avoid = markOnBandLeft
        let avoidOnPhoto = mark.flatMap { $0.onBand ? nil : $0.rect }
        #endif
        var made: (laid: [Laid], cap: Double)?
        var onBand = false
        switch layout {
        case .bar:
            guard let band else { return nil }
            var right = Double(picture.maxX)
            // The code bare at the band's right: its tile's left edge less a gap.
            if let left = avoid { right = left - (ExportCaptionMetrics.unit(Double(picture.width), Double(picture.height)) * 0.025).rounded() }
            made = bar(c, picture: picture, band: band, right: right)
            onBand = true
        case .label:
            guard let band else { return nil }
            made = label(c, picture: picture, band: band, avoid: avoid)
            onBand = true
        case .gallery:
            guard let band else { return nil }
            made = gallery(c, picture: picture, band: band, avoid: avoid)
            onBand = true
        case .photo:
            let unit = c.box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !unit.isNull, unit.width > 0, unit.height > 0 else { return nil }
            let box = CGRect(x: picture.minX + unit.minX * picture.width, y: picture.minY + unit.minY * picture.height,
                             width: unit.width * picture.width, height: unit.height * picture.height)
            made = photo(c, box: box, avoid: avoidOnPhoto)
        }
        guard let made, !made.laid.isEmpty else { return nil }
        // The caption's rect: its ink, whole pixels; the runs and logos moved into its own pixels.
        let r = made.laid.dropFirst().reduce(made.laid[0].ink) { $0.union($1.ink) }.integral
        let shadow = layout == .photo
        let bleed = shadow ? Int((made.cap * 0.5).rounded(.up)) + 2 : 1
        let runs = made.laid.compactMap { l -> Run? in
            guard var run = l.run else { return nil }
            run.at = CGPoint(x: run.at.x - r.minX, y: run.at.y - r.minY)
            return run
        }
        let logos = made.laid.compactMap { l -> LogoRun? in
            guard var logo = l.logo else { return nil }
            logo.rect = logo.rect.offsetBy(dx: -r.minX, dy: -r.minY)
            return logo
        }
        let plan = Plan(layout: layout, runs: runs, logos: logos, size: PixelSize(width: Int(r.width), height: Int(r.height)),
                        language: c.language, tone: tone ?? c.tone ?? (onBand ? .dark : .light), shadow: shadow, bleed: bleed,
                        cap: made.cap)
        return Placed(plan: plan, rect: r.offsetBy(dx: origin.x, dy: origin.y), onBand: onBand)
    }

    /// The FilmLab mark and the caption on one file, the mark first: on 一行 the mark on the paper is its bare code.
    /// The page and the file both lay them out here. `markTone`/`captionTone`: the ink where known (the paper's, the page's).
    static func arrange(mark: ExportCreditMark.Mark?, caption: Caption?, picture: CGRect, band: CGRect?, fileLong: Double,
                        markTone: ExportCreditMark.Tone? = nil, captionTone: ExportCreditMark.Tone? = nil)
        -> (mark: ExportCreditMark.Placed?, caption: Placed?) {
        var placedMark: ExportCreditMark.Placed?
        if var m = mark {
            m.bareCode = caption?.layout == .bar && band != nil && m.placement == .border
            placedMark = ExportCreditMark.place(m, picture: picture, band: band, tone: markTone, fileLong: fileLong)
        }
        let placedCaption = caption.flatMap { place($0, picture: picture, band: band, mark: placedMark, tone: captionTone) }
        return (placedMark, placedCaption)
    }

    // MARK: - the image

    private final class Kept { let plan: Plan; let image: CGImage; init(_ p: Plan, _ i: CGImage) { plan = p; image = i } }
    private static let kept: NSCache<NSNumber, Kept> = {
        let c = NSCache<NSNumber, Kept>(); c.countLimit = 24; return c
    }()

    /// The words' ink: on white paper near-black, grey, light grey (the sheets'); on black paper white at 94, 66, 46 %;
    /// on the photograph white (or, on a light one, the ink), the lines a little lighter in turn.
    static func colour(_ role: Role, tone: ExportCreditMark.Tone, onPhoto: Bool) -> CGColor {
        let i = role.rawValue
        switch (onPhoto, tone) {
        case (false, .dark):
            let g = [0.11, 0.45, 0.62][i]
            return CGColor(srgbRed: g, green: g, blue: g + 0.015, alpha: 1)
        case (false, .light): return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: [0.94, 0.66, 0.46][i])
        case (true, .light): return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: [0.96, 0.88, 0.78][i])
        case (true, .dark):
            let ink = ExportCreditMark.ink
            return CGColor(srgbRed: ink.r, green: ink.g, blue: ink.b, alpha: [0.92, 0.8, 0.68][i])
        }
    }

    /// The caption's image, sRGB, 8 bits, premultiplied: `plan.size` plus `plan.bleed` on every side, transparent but for
    /// the words, the logo and (on the photograph) their shadow. The same pixels for the file and the page.
    static func plate(_ p: Plan) -> CGImage? {
        let key = NSNumber(value: p.hashValue)
        if let hit = kept.object(forKey: key), hit.plan == p { return hit.image }
        let b = p.bleed
        let w = p.size.width + 2 * b, h = p.size.height + 2 * b
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.saveGState()
        if p.shadow {
            let shadow = p.tone == .light ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.4) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.3)
            ctx.setShadow(offset: CGSize(width: 0, height: -max(1, p.cap * 0.04)), blur: CGFloat(p.cap * 0.35), color: shadow)
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        for run in p.runs {
            let l = line(run.text, size: run.size, strong: run.strong, tracking: run.tracking, language: p.language,
                         colour: colour(run.role, tone: p.tone, onPhoto: p.shadow))
            ctx.textPosition = CGPoint(x: Double(run.at.x) + Double(b), y: Double(h - b) - Double(run.at.y))
            CTLineDraw(l, ctx)
        }
        // The logos in one ink, the model's (the sheets: "logo 一律单色"); a badge, which carries its own ground (Leica's
        // red dot), in its own colours, which one ink would make a blot.
        for logo in p.logos {
            guard let page = document(logo.key)?.page(at: 1) else { continue }
            let box = page.getBoxRect(.mediaBox)
            let at = CGRect(x: logo.rect.minX + CGFloat(b), y: CGFloat(h - b) - logo.rect.maxY, width: logo.rect.width, height: logo.rect.height)
            ctx.saveGState()
            if !logo.badge { ctx.beginTransparencyLayer(in: at, auxiliaryInfo: nil) }
            ctx.saveGState()
            ctx.translateBy(x: at.minX, y: at.minY)
            ctx.scaleBy(x: at.width / box.width, y: at.height / box.height)
            ctx.translateBy(x: -box.minX, y: -box.minY)
            logoLock.lock(); ctx.drawPDFPage(page); logoLock.unlock()
            ctx.restoreGState()
            if !logo.badge {
                ctx.setBlendMode(.sourceIn)
                ctx.setFillColor(colour(.primary, tone: p.tone, onPhoto: p.shadow))
                ctx.fill(at)
                ctx.endTransparencyLayer()
            }
            ctx.restoreGState()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        guard let made = ctx.makeImage() else { return nil }
        kept.setObject(Kept(p, made), forKey: key)
        return made
    }

    // MARK: - onto the file

    /// `image` with the FilmLab mark and the caption laid on it (a copy, at its own depth and colour space), and where
    /// they went. The mark's ink as `ExportCreditMark.stamp` decides it; the caption's from the paper on a band, else the
    /// page's tone, else this file's own corner.
    static func stamp(_ image: CGImage, mark: ExportCreditMark.Mark?, caption: Caption?, picture: CGRect? = nil,
                      band: CGRect? = nil) throws -> (image: CGImage, mark: ExportCreditMark.Placed?, caption: Placed?) {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var (placedMark, placedCaption) = arrange(mark: mark, caption: caption, picture: picture ?? whole, band: band,
                                                  fileLong: Double(max(image.width, image.height)))
        if var pm = placedMark, let mark, pm.onBand || mark.tone == nil {
            pm.plan.tone = ExportCreditMark.Tone(light: ExportCreditMark.light(of: image, in: pm.rect.insetBy(dx: -CGFloat(pm.plan.module),
                                                                                                             dy: -CGFloat(pm.plan.module))))
            placedMark = pm
        }
        if var pc = placedCaption, pc.onBand || caption?.tone == nil {
            pc.plan.tone = ExportCreditMark.Tone(light: ExportCreditMark.light(of: image, in: pc.rect.insetBy(dx: -CGFloat(pc.plan.cap),
                                                                                                             dy: -CGFloat(pc.plan.cap) / 2)))
            placedCaption = pc
        }
        let plates: [(CGImage, CGRect)] = [
            placedMark.flatMap { pm in ExportCreditMark.plate(pm.plan).map { ($0, pm.plateRect) } },
            placedCaption.flatMap { pc in plate(pc.plan).map { ($0, pc.plateRect) } },
        ].compactMap { $0 }
        guard !plates.isEmpty else { return (image, nil, nil) }
        guard let ctx = ExportCreditMark.context(like: image) else { throw ExportCreditMark.StampFailure.noRoom }
        let h = CGFloat(image.height)
        ExportCreditMark.copy(image, into: ctx)
        ctx.setBlendMode(.normal)
        ctx.interpolationQuality = .none
        for (plate, r) in plates { ctx.draw(plate, in: CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)) }
        guard let made = ctx.makeImage() else { throw ExportCreditMark.StampFailure.noRoom }
        return (made, placedMark, placedCaption)
    }

    /// A gain map held to none under the caption, as under the mark (`ExportCreditMark.hold`).
    static func hold(_ codes: inout Data, width: Int, height: Int, subsample: Int, under placed: Placed) {
        guard let plate = plate(placed.plan) else { return }
        ExportCreditMark.hold(&codes, width: width, height: height, subsample: subsample, plate: plate, rect: placed.plateRect)
    }

    // MARK: - the self-test's broken rules

    #if CAMERA_CAPTION_SELFTEST
    enum Broken: String, CaseIterable { case shutterTruncates, brandRaw, overlapsMark, noLogo }
    nonisolated(unsafe) static var broken: Broken?
    #endif
}

private extension Double {
    var nonZeroFinite: Double? { isFinite && self > 0 ? self : nil }
}
