//  ExportCreditMark.swift — "made with FilmLab" on an exported file: a line-drawn FilmLab mark, words, and a QR code.
//
//  The owner, 2026-12-20: "我想导出照片的时候，可以添加一个比方说，使用 filmlab 制作之类的水印，附上一个二维码导航到 filmlab 的
//  介绍页面（包括下载）… 最好有纯图标的还有那种简约风格的。" The first version, a white plate with the app icon on it, was
//  turned down the same day ("那么大个方块，也没有排版"); of the redrawn sheet the owner kept two signatures and an icon
//  ("A 和 B 我都要，但是我需要二维码和字通大 … 我还需要可以让这个字加到延展的白边上 … 再加一个纯图标的吧"):
//
//  - **Three styles**, all without a card: `signature` (A: the line mark, 「使用 FilmLab 制作」, the code), `edgePrint`
//    (B: the line mark, FILMLAB in condensed capitals spaced like a film's edge print, a hairline, the code) and
//    `icon` (纯图标: the line mark and the code). Of the type sheet that followed ("这个字还是小一点吧，和二维码同高的话
//    看起来太大也太丑了。字体我觉得也可以改一改。") the owner took option 3: the words in Futura's condensed capitals,
//    tracked out like a film's edge print, PingFang Light (Hiragino for Japanese) for the CJK, their ink 38 % of the
//    code's side and centred on it, the line mark the words' size. The code keeps its size: it must scan.
//  - **One tone**: the mark and its words are white with a soft shadow on a dark corner, near-black on a bright one
//    (`Tone`, from the corner's light). The code is always dark modules on an opaque white tile of its full 4-module
//    quiet zone (`ExportCreditMetrics`); its modules are whole pixels, never smoothed.
//  - **Where**: on the photograph, its lower right inside the watermark's safe margin (`FilmLabMarkPlace`): in the
//    photograph's own box — the gate under a film edge, the picture inside a border, never the rebate or the border.
//    Or, chosen (`Placement.border`) with 四周加边 on, on the paper under the picture: the border's bottom edge is
//    widened as far as the mark needs (`ExportFrameLayout.make`, `bandOutput`), the code's right edge on the
//    picture's, the row centred in the band. A narrow picture falls back to 纯图标, then to none.
//  - **How large**: sized from the whole file's long side so that a module is still 4 px once WeChat Moments has
//    re-encoded the post to a 1080 px long side (`ExportCreditMetrics.module`). 2.8.3 sized it at 5 % of the
//    photograph's short side with a 2-module quiet zone: 1.1-2 px a module after WeChat, and Moments could not read
//    it ("你这个二维码朋友圈不识别啊"). Its self-test re-encodes every case as WeChat does and reads it back.
//  - **The code's address is one constant** (`address`).
//  - **HDR**: the mark is SDR. A gain map is held to none under it (`hold`), as a 成片 watermark's is.
//  - **The page agrees**: 导出's canvas and 预览效果 draw the very image the file gets (`plate`), at the place `place`
//    gives, from the file's own pixel size (`FilmLabCreditMarkOverlay`), in the tone the batch's order carries.
//
//  No UIKit, no engine: `tools/export_credit_mark_selftest.swift` stamps, writes JPEGs through `ExportWriter` and reads
//  the code back with Vision on this Mac.

import CoreGraphics
import CoreImage
import CoreText
import Foundation

enum ExportCreditMark {
    /// FilmLab's introduction and download page. The one place the address is written.
    static let address = "https://laminate.one/filmlab"

    enum Style: String, Codable, CaseIterable, Sendable {
        /// A: the line mark, one line of words ("Made with FilmLab"), the code.
        case signature
        /// B: the line mark, FILMLAB as a film's edge print, a hairline, the code.
        case edgePrint = "edge"
        /// 纯图标: the line mark and the code.
        case icon

        /// A kept choice: the first version's 简约 is the signature now.
        init(kept: String?) {
            self = kept.flatMap(Style.init(rawValue:)) ?? .signature
        }
    }

    enum Placement: String, Codable, CaseIterable, Sendable {
        /// The photograph's lower right.
        case photo
        /// The paper under the picture, the border widened for it; on the photograph where there is no border.
        case border
    }

    /// The mark's ink: white on a dark corner, near-black on a bright one.
    enum Tone: String, Codable, Sendable {
        case light, dark

        /// A corner's mean light (sRGB-coded, 0…1) over `threshold` takes the dark ink.
        static let threshold = 0.6
        init(light: Double) { self = light > Self.threshold ? .dark : .light }
    }

    /// What a batch carries (captured when it starts) and, per frame, where its photograph is.
    struct Mark: Equatable, Hashable, Sendable {
        var style: Style
        /// The line `signature` writes, in the app's language at the batch's start.
        var words: String
        /// The language the words are set in ("zh-Hans"): picks the CJK face Core Text falls back to.
        var language: String? = nil
        /// The photograph on the finished picture (after Edit's crop), unit, y down: under a film edge the gate's box,
        /// else the whole picture.
        var box = CGRect(x: 0, y: 0, width: 1, height: 1)
        var placement: Placement = .photo
        /// On the photograph, the tone the page decided from the frame's picture (`AppServices.creditMarkTone`), so the
        /// file and the page agree; nil: the file's own corner decides. On the paper the paper decides.
        var tone: Tone? = nil
        /// The code alone, no line mark or words: on the paper beside 相机信息's bar (`ExportCameraCaption.arrange`),
        /// whose words take the mark's place. Never a choice of its own.
        var bareCode = false
    }

    // MARK: - the code

    /// The code's modules, row by row, true for a dark one, without Core Image's quiet zone.
    static func modules(_ text: String) -> [[Bool]]? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue(ExportCreditMetrics.correction, forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage else { return nil }
        let w = Int(out.extent.width), h = Int(out.extent.height)
        guard w > 0, h > 0 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h)
        CIContext(options: [.useSoftwareRenderer: true]).render(out, toBitmap: &px, rowBytes: w, bounds: out.extent, format: .L8,
                                                                colorSpace: nil)
        let rows = (0..<h).filter { y in (0..<w).contains { px[y * w + $0] < 128 } }
        let cols = (0..<w).filter { x in (0..<h).contains { px[$0 * w + x] < 128 } }
        guard let y0 = rows.first, let y1 = rows.last, let x0 = cols.first, let x1 = cols.last else { return nil }
        return (y0...y1).map { y in (x0...x1).map { x in px[y * w + x] < 128 } }
    }

    /// The address's code, made once.
    static let code: [[Bool]] = modules(address) ?? []

    static var quiet: Int { ExportCreditMetrics.quiet }
    static var margin: Double { ExportCreditMetrics.margin }
    static let ink = (r: 0x1A / 255.0, g: 0x1A / 255.0, b: 0x1C / 255.0)
    static let codeInk = (r: 0x12 / 255.0, g: 0x12 / 255.0, b: 0x14 / 255.0)
    static let paper = 1.0
    /// The words' ink height, a share of the code's side (the owner's pick 3 from the type sheet, 2026-12-20), for a
    /// plan asked for at a module alone; a placed mark takes its words from the photograph instead
    /// (`ExportCreditMetrics.wordsInk`), so they keep option 3's size while the code grows for WeChat.
    static let wordsFraction = 0.38

    /// Pixels a module in a file whose long side is `long` (WeChat scales the whole file, border and all).
    static func module(forFileLong long: Double) -> Int { ExportCreditMetrics.module(fileLong: long) }

    // MARK: - the layout

    /// The mark at `module` pixels a module: its size and its parts, in its own pixels, y down. `size` is what is
    /// placed; the image (`plate`) is `bleed` larger on every side for the shadow.
    struct Plan: Equatable, Hashable, Sendable {
        var style: Style
        var words: String
        var language: String?
        var module: Int
        var tone: Tone
        /// A soft shadow under the ink (on a photograph; none on the paper).
        var shadow: Bool
        var size: PixelSize
        /// The code's white tile (the code and its quiet zone).
        var tile: CGRect
        /// The line mark's square.
        var glyph: CGRect
        var stroke: Double
        /// The words' baseline's start and their font size; nil for 纯图标.
        var wordsAt: CGPoint?
        var fontSize: Double
        var tracking: Double
        /// B's hairline: x and width; nil elsewhere.
        var rule: CGRect?
        var bleed: Int

        var code: CGRect { tile.insetBy(dx: CGFloat(ExportCreditMetrics.quiet * module), dy: CGFloat(ExportCreditMetrics.quiet * module)) }
    }

    /// `wordsInk`: the words' ink height in pixels; nil, `wordsFraction` of the code's side.
    static func plan(_ mark: Mark, module m: Int, wordsInk: Double? = nil, tone: Tone = .light, shadow: Bool = true) -> Plan {
        let n = code.count, qz = quiet * m, q = n * m, side = q + 2 * qz
        let qf = Double(q)
        let bleed = shadow ? Int((blur(module: m, side: q) * 1.6).rounded(.up)) + 1 : 0
        func made(width: Int, glyph: CGRect, stroke: Double, wordsAt: CGPoint?, fontSize: Double, tracking: Double,
                  rule: CGRect?, style: Style, words: String) -> Plan {
            Plan(style: style, words: words, language: mark.language, module: m, tone: tone, shadow: shadow,
                 size: PixelSize(width: width + side, height: side),
                 tile: CGRect(x: width, y: 0, width: side, height: side), glyph: glyph, stroke: stroke,
                 wordsAt: wordsAt, fontSize: fontSize, tracking: tracking, rule: rule, bleed: bleed)
        }
        let glyph = CGRect(x: 0, y: qz, width: q, height: q)
        if mark.bareCode {
            return made(width: 0, glyph: .zero, stroke: 0, wordsAt: nil, fontSize: 0, tracking: 0, rule: nil, style: .icon, words: "")
        }
        switch mark.style {
        case .icon:
            // The owner, 2026-12-21, of the line mark beside the code: "两个方块，中间加个竖线都会好一些" — a hairline
            // between the two squares, 80 % of their height, as far from each.
            let gap = 4 * m
            let ruleWidth = max(1, (0.6 * Double(m)).rounded())
            let rule = CGRect(x: Double(q + gap), y: Double(qz) + 0.1 * qf, width: ruleWidth, height: 0.8 * qf)
            return made(width: q + gap + Int(ruleWidth) + gap, glyph: glyph, stroke: max(1.5, Double(m)), wordsAt: nil, fontSize: 0,
                        tracking: 0, rule: rule, style: .icon, words: "")
        case .signature, .edgePrint:
            // The owner's pick 3: the words' ink `wordsInk` (else `wordsFraction` of the code's side), centred on the code, in Futura's
            // condensed capitals tracked out; the line mark 1.22 times the words, on the same middle.
            let edge = mark.style == .edgePrint
            let words = edge ? "FILMLAB" : Self.capitals(mark.words)
            let face: Face = edge ? .edge : .text
            let tracking = edge ? 0.30 : 0.16
            let probe = 100.0
            let inked = inkBounds(words, face: face, size: probe, tracking: tracking, language: mark.language)
            let want = wordsInk ?? wordsFraction * qf
            let size = inked.height > 0 ? probe * want / Double(inked.height) : want
            let ink = inkBounds(words, face: face, size: size, tracking: tracking, language: mark.language)
            let th = Double(ink.height)
            let g = max(8, (th * 1.22).rounded())
            let stroke = max(1.25, (g / 17 * 4).rounded() / 4)
            let mid = Double(side) / 2
            let glyphRect = CGRect(x: 0, y: (mid - g / 2).rounded(), width: g, height: g)
            // Left to right: the mark, a gap of 0.42 the words' height, the words, then the code (B: a hairline between).
            let x = (g + 0.42 * th).rounded()
            let textRight = x + Double(ink.width)
            var rule: CGRect?
            var width: Double
            if edge {
                let ruleWidth = max(1, (stroke * 0.6).rounded())
                let rx = (textRight + 0.55 * th).rounded()
                rule = CGRect(x: rx, y: (mid - g / 2).rounded(), width: ruleWidth, height: g)
                width = rx + ruleWidth + 0.55 * th
            } else {
                width = textRight + 0.75 * th
            }
            // y down: the baseline sits below the middle by the ink's middle above the baseline.
            let baseline = mid + Double(ink.midY)
            return made(width: Int(width.rounded(.up)), glyph: glyphRect, stroke: stroke,
                        wordsAt: CGPoint(x: x - Double(ink.minX), y: baseline), fontSize: size, tracking: tracking,
                        rule: rule, style: mark.style, words: words)
        }
    }

    /// The words as option 3 sets them: Latin in capitals; between CJK and Latin a thin space, since the tracking
    /// already spaces them.
    static func capitals(_ words: String) -> String {
        let up = words.uppercased(with: Locale(identifier: "en_US_POSIX"))
        let cjk = up.unicodeScalars.contains { $0.value >= 0x2E80 }
        return cjk ? up.replacingOccurrences(of: " ", with: "\u{2009}") : up
    }

    static func blur(module m: Int, side q: Int) -> Double { max(2, 0.038 * Double(q)) }   // about a tenth of the words' height

    /// Where the mark sits: `picture` is the finished picture's rect on the file (its pixels, y down: the whole file,
    /// or the picture inside a border's sheet); `band` the paper under it where the border holds the mark.
    struct Placed: Equatable, Sendable {
        var plan: Plan
        /// The mark on the file, y down, whole pixels; its image covers `plateRect`.
        var rect: CGRect
        /// The photograph's box it was placed in (the band when `onBand`), on the file, y down.
        var box: CGRect
        var onBand: Bool

        var plateRect: CGRect { rect.insetBy(dx: -CGFloat(plan.bleed), dy: -CGFloat(plan.bleed)) }
    }

    /// Nil where the mark does not fit (a picture a few hundred pixels across): a signature falls back to 纯图标 first.
    /// `tone`: the ink, when known (the paper's, the page's); else `mark.tone`, else light until the file is read.
    /// `fileLong`: the whole file's long side in pixels, which sizes the code.
    static func place(_ mark: Mark, picture: CGRect, band: CGRect? = nil, tone: Tone? = nil, fileLong: Double) -> Placed? {
        guard !code.isEmpty, picture.width > 0, picture.height > 0 else { return nil }
        let styles: [Style] = mark.style == .icon || mark.bareCode ? [.icon] : [mark.style, .icon]
        // On the paper: the code's right edge on the picture's, the row centred in the band.
        if mark.placement == .border, let band, band.height > 0, !brokenIgnoresBand {
            let m = module(forFileLong: fileLong)
            let words = ExportCreditMetrics.wordsInk(shortSide: Double(min(picture.width, picture.height)))
            for style in styles {
                var asked = mark
                asked.style = style
                let p = plan(asked, module: m, wordsInk: words, tone: tone ?? .dark, shadow: false)
                let w = Double(p.size.width), h = Double(p.size.height)
                guard w - Double(quiet * m) <= Double(picture.width), h <= Double(band.height) else { continue }
                let x = (Double(picture.maxX) + Double(quiet * m) - w).rounded(.down)
                let y = (Double(band.midY) - h / 2).rounded(.down)
                return Placed(plan: p, rect: CGRect(x: x, y: y, width: w, height: h), box: band, onBand: true)
            }
        }
        let unit = mark.box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !unit.isNull, unit.width > 0, unit.height > 0 else { return nil }
        let box = CGRect(x: picture.minX + unit.minX * picture.width, y: picture.minY + unit.minY * picture.height,
                         width: unit.width * picture.width, height: unit.height * picture.height)
        let short = Double(min(box.width, box.height))
        let m = module(forFileLong: fileLong)
        let words = ExportCreditMetrics.wordsInk(shortSide: short)
        let inset = max(2, (margin * short).rounded())
        for style in styles {
            var asked = mark
            asked.style = style
            let p = plan(asked, module: m, wordsInk: words, tone: tone ?? mark.tone ?? .light, shadow: true)
            let w = Double(p.size.width), h = Double(p.size.height)
            guard w <= Double(box.width) - 2 * inset, h <= Double(box.height) - 2 * inset else { continue }
            #if CREDIT_MARK_SELFTEST
            if broken == .outsideBox {
                return Placed(plan: p, rect: CGRect(x: (Double(picture.maxX) - w).rounded(.down), y: (Double(picture.maxY) - h).rounded(.down),
                                                    width: w, height: h), box: box, onBand: false)
            }
            #endif
            let x = (Double(box.maxX) - inset - w).rounded(.down), y = (Double(box.maxY) - inset - h).rounded(.down)
            return Placed(plan: p, rect: CGRect(x: x, y: y, width: w, height: h), box: box, onBand: false)
        }
        return nil
    }

    private static var brokenIgnoresBand: Bool {
        #if CREDIT_MARK_SELFTEST
        return broken == .bandIgnored
        #else
        return false
        #endif
    }

    // MARK: - the image

    private final class Kept { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private static let kept: NSCache<NSString, Kept> = {
        let c = NSCache<NSString, Kept>(); c.countLimit = 24; return c
    }()

    /// The mark's image, sRGB, 8 bits, premultiplied alpha, `plan.size` plus `plan.bleed` on every side: the same pixels
    /// the file and the page get. Transparent but for the ink, its shadow and the code's tile.
    static func plate(_ p: Plan) -> CGImage? {
        var key = "\(p.style.rawValue)|\(p.glyph.width)|\(p.module)|\(p.tone.rawValue)|\(p.shadow)|\(p.language ?? "")|\(p.words)|\(p.fontSize)|\(p.size.width)|\(p.wordsAt.map { "\($0.x),\($0.y)" } ?? "")"
        #if CREDIT_MARK_SELFTEST
        key += "|\(broken?.rawValue ?? "")"
        #endif
        let cacheKey = key as NSString
        if let hit = kept.object(forKey: cacheKey) { return hit.image }
        let b = p.bleed
        let w = p.size.width + 2 * b, h = p.size.height + 2 * b
        guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // y down, as the plan is measured, offset by the bleed.
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX + CGFloat(b), y: CGFloat(h - b) - r.maxY, width: r.width, height: r.height) }
        let m = CGFloat(p.module)
        let inkColour = p.tone == .light ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96)
                                         : CGColor(srgbRed: ink.r, green: ink.g, blue: ink.b, alpha: 0.9)
        let blurRadius = CGFloat(blur(module: p.module, side: Int(p.code.width)))
        let shadowColour = p.tone == .light ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42)
                                            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.3)

        // The ink: the line mark, the words, B's hairline, under one shadow.
        ctx.saveGState()
        if p.shadow { ctx.setShadow(offset: CGSize(width: 0, height: -0.25 * m), blur: blurRadius, color: shadowColour) }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(inkColour)
        ctx.setStrokeColor(inkColour)
        if p.glyph.width > 0 { lineGlyph(ctx, in: up(p.glyph), stroke: CGFloat(p.stroke), ticks: p.style == .icon) }
        if let at = p.wordsAt, !p.words.isEmpty {
            let line = Self.line(p.words, face: p.style == .edgePrint ? .edge : .text, size: p.fontSize, tracking: p.tracking,
                                 language: p.language, colour: inkColour)
            ctx.textPosition = CGPoint(x: at.x + Double(b), y: Double(h - b) - at.y)
            CTLineDraw(line, ctx)
        }
        if let rule = p.rule { ctx.fill(up(rule)) }
        ctx.endTransparencyLayer()
        ctx.restoreGState()

        // The code's tile: white just its quiet zone, a fainter shadow where the ink is white.
        ctx.saveGState()
        if p.shadow, p.tone == .light {
            ctx.setShadow(offset: .zero, blur: blurRadius, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.25))
        }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: paper))
        ctx.addPath(CGPath(roundedRect: up(p.tile), cornerWidth: 0.6 * m, cornerHeight: 0.6 * m, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        // The code: each dark module a whole-pixel square, no smoothing.
        ctx.setShouldAntialias(false)
        ctx.interpolationQuality = .none
        let codeRect = p.code
        func fillCode() {
            ctx.setFillColor(CGColor(srgbRed: codeInk.r, green: codeInk.g, blue: codeInk.b, alpha: 1))
            for (y, row) in code.enumerated() {
                for (x, dark) in row.enumerated() where dark {
                    ctx.fill(up(CGRect(x: codeRect.minX + CGFloat(x) * m, y: codeRect.minY + CGFloat(y) * m, width: m, height: m)))
                }
            }
        }
        #if CREDIT_MARK_SELFTEST
        if broken == .smoothCode, let smooth = smoothCode() {
            ctx.interpolationQuality = .high
            ctx.draw(smooth, in: up(codeRect.insetBy(dx: -0.5, dy: -0.5)))
        } else { fillCode() }
        #else
        fillCode()
        #endif
        guard let made = ctx.makeImage() else { return nil }
        kept.setObject(Kept(made), forKey: cacheKey)
        return made
    }

    /// FilmLab's frame drawn in one line weight, in `r` (y up): the frame with its notch, the picture window, and the
    /// edge print's ▸ and rule — the app icon's glyph, simplified to read at a few dozen pixels.
    static func lineGlyph(_ c: CGContext, in r: CGRect, stroke s: CGFloat, ticks: Bool = true) {
        let g = r.width, u = g / 25, h = s / 2
        let x0 = r.minX + h, y0 = r.minY + h, x1 = r.maxX - h, y1 = r.maxY - h
        let radius = 1.4 * u
        // The notch on the left edge, 4u down from the top, deep enough to read at any size.
        let depth = max(1.9 * u, 1.7 * s)
        let nt = y1 - 4 * u, nb = nt - max(3.2 * u, 2.2 * depth), nx = x0 + depth
        let p = CGMutablePath()
        p.move(to: CGPoint(x: x0, y: nb))
        p.addLine(to: CGPoint(x: x0, y: y0 + radius))
        p.addArc(tangent1End: CGPoint(x: x0, y: y0), tangent2End: CGPoint(x: x0 + radius, y: y0), radius: radius)
        p.addArc(tangent1End: CGPoint(x: x1, y: y0), tangent2End: CGPoint(x: x1, y: y0 + radius), radius: radius)
        p.addArc(tangent1End: CGPoint(x: x1, y: y1), tangent2End: CGPoint(x: x1 - radius, y: y1), radius: radius)
        p.addArc(tangent1End: CGPoint(x: x0, y: y1), tangent2End: CGPoint(x: x0, y: y1 - radius), radius: radius)
        p.addLine(to: CGPoint(x: x0, y: nt))
        p.addLine(to: CGPoint(x: nx, y: (nt + nb) / 2))
        p.closeSubpath()
        // The picture window: in 3.6u at the sides, 2.8u at the top, 5.8u at the bottom (the edge print's strip).
        let window = CGRect(x: r.minX + 3.6 * u, y: r.minY + 5.8 * u, width: g - 7.2 * u, height: g - 8.6 * u)
        let inner = window.insetBy(dx: h, dy: h)
        if inner.width > s, inner.height > s {
            p.addRoundedRect(in: inner, cornerWidth: min(0.5 * u, inner.width / 2), cornerHeight: min(0.5 * u, inner.height / 2))
        }
        c.addPath(p)
        c.setLineWidth(s); c.setLineJoin(.round); c.setLineCap(.round)
        c.strokePath()
        // The edge print: ▸ and a rule where "FILMLAB" stands, once there is room for them.
        guard ticks, g >= 24 else { return }
        let ty = r.minY + 2.9 * u
        let t = CGMutablePath()
        t.move(to: CGPoint(x: r.minX + 3.6 * u, y: ty - 0.9 * u))
        t.addLine(to: CGPoint(x: r.minX + 5.1 * u, y: ty))
        t.addLine(to: CGPoint(x: r.minX + 3.6 * u, y: ty + 0.9 * u))
        t.closeSubpath()
        c.addPath(t); c.fillPath()
        c.move(to: CGPoint(x: r.minX + 15.4 * u, y: ty)); c.addLine(to: CGPoint(x: r.maxX - 3.6 * u, y: ty))
        c.setLineWidth(max(1, s * 0.85)); c.setLineCap(.butt); c.strokePath()
    }

    // MARK: - the words

    enum Face { case text, edge }

    /// Both: Futura Condensed Medium (macOS's own), the CJK falling back to the light face of the words' language —
    /// PingFang SC / TC Light, Hiragino Sans W3 for Japanese. `edge` (FILMLAB) has no CJK. Where Futura is missing,
    /// the system's condensed face.
    static func face(_ face: Face, size: Double, language: String?) -> CTFont {
        var base = CTFontCreateWithName("Futura-CondensedMedium" as CFString, size, nil)
        if (CTFontCopyPostScriptName(base) as String) != "Futura-CondensedMedium" {
            let system = CTFontCreateUIFontForLanguage(.system, size, nil) ?? base
            let condensed = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(system),
                [kCTFontTraitsAttribute: [kCTFontWeightTrait: 0.23, kCTFontWidthTrait: -0.4]] as CFDictionary)
            base = CTFontCreateWithFontDescriptor(condensed, size, nil)
        }
        guard face == .text else { return base }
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

    static func line(_ s: String, face f: Face, size: Double, tracking: Double, language: String?, colour: CGColor) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): face(f, size: size, language: language),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
        ]
        if tracking != 0 { attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = tracking * size }
        if let language { attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language }
        return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
    }

    /// The words' ink about their baseline's start, y up (Core Text's image bounds).
    static func inkBounds(_ s: String, face f: Face, size: Double, tracking: Double, language: String?) -> CGRect {
        guard !s.isEmpty, let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return .zero }
        let l = line(s, face: f, size: size, tracking: tracking, language: language, colour: CGColor(gray: 0, alpha: 1))
        return CTLineGetImageBounds(l, ctx)
    }

    // MARK: - onto the file

    /// `image` with the mark laid on it (a copy, at the picture's own depth and in its own colour space), and where it
    /// went; the image as it was where the mark does not fit. `picture`: the finished picture's rect on `image` (the
    /// border's `pictureOutput`), the whole image when nil; `band`: the paper under it that holds the mark.
    static func stamp(_ image: CGImage, mark: Mark, picture: CGRect? = nil, band: CGRect? = nil) throws -> (image: CGImage, placed: Placed?) {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard var placed = place(mark, picture: picture ?? whole, band: band, fileLong: Double(max(image.width, image.height)))
        else { return (image, nil) }
        // The ink: the paper's, or the page's decision, or this file's corner.
        if placed.onBand || mark.tone == nil {
            placed.plan.tone = Tone(light: light(of: image, in: placed.rect.insetBy(dx: -CGFloat(placed.plan.module),
                                                                                    dy: -CGFloat(placed.plan.module))))
        }
        guard let plate = plate(placed.plan) else { return (image, nil) }
        guard let ctx = context(like: image) else { throw StampFailure.noRoom }
        let h = CGFloat(image.height)
        copy(image, into: ctx)
        ctx.setBlendMode(.normal)
        ctx.interpolationQuality = .none
        let r = placed.plateRect
        ctx.draw(plate, in: CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height))
        guard let made = ctx.makeImage() else { throw StampFailure.noRoom }
        return (made, placed)
    }

    /// The mean sRGB-coded light of `image` in `rect` (y down), 0…1.
    static func light(of image: CGImage, in rect: CGRect) -> Double {
        let r = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        guard !r.isNull, r.width > 0, r.height > 0, let crop = image.cropping(to: r),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return 0.5 }
        let w = 32, h = 32
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0.5 }
        ctx.interpolationQuality = .medium
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum = 0.0
        for i in 0..<(w * h) {
            sum += 0.2126 * Double(px[i * 4]) + 0.7152 * Double(px[i * 4 + 1]) + 0.0722 * Double(px[i * 4 + 2])
        }
        return sum / Double(w * h) / 255
    }

    enum StampFailure: Error, CustomStringConvertible {
        case noRoom
        var description: String { "no room to lay the FilmLab mark" }
    }

    /// A bitmap of `image`'s own layout where one can be made (`FinishedCut.context`'s order).
    static func context(like image: CGImage) -> CGContext? {
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!
        let bits = image.bitsPerComponent
        let layouts: [UInt32] = [
            image.bitmapInfo.rawValue,
            bits == 16 ? CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue,
            CGImageAlphaInfo.noneSkipLast.rawValue,
            CGImageAlphaInfo.premultipliedLast.rawValue,
        ]
        for layout in layouts {
            if let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: bits, bytesPerRow: 0,
                                   space: space, bitmapInfo: layout) { return ctx }
        }
        return nil
    }

    /// The picture's exact samples into `ctx`: a row copy where the layouts match (the border's sheet does the same,
    /// `ExportFrameSheet`), else Core Graphics at 1:1.
    static func copy(_ image: CGImage, into ctx: CGContext) {
        let pixelBytes = image.bitsPerPixel / 8
        let row = image.width * pixelBytes
        if ctx.bitmapInfo == image.bitmapInfo, ctx.bitsPerPixel == image.bitsPerPixel, image.bitsPerPixel % 8 == 0,
           image.decode == nil, let target = ctx.data, let source = image.dataProvider?.data,
           CFDataGetLength(source) >= (image.height - 1) * image.bytesPerRow + row, let bytes = CFDataGetBytePtr(source) {
            for y in 0..<image.height { memcpy(target + y * ctx.bytesPerRow, bytes + y * image.bytesPerRow, row) }
            return
        }
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// A gain map's codes held to none under the mark, in proportion to its cover: code × (1 − α), as
    /// `WatermarkComposite.unboost` holds a 成片 mark's. `codes` is `width` × `height`, one byte a block of `subsample`.
    static func hold(_ codes: inout Data, width: Int, height: Int, subsample: Int, under placed: Placed) {
        #if CREDIT_MARK_SELFTEST
        if broken == .noHold { return }
        #endif
        guard let plate = plate(placed.plan) else { return }
        hold(&codes, width: width, height: height, subsample: subsample, plate: plate, rect: placed.plateRect)
    }

    /// The same for any image laid on the file at `r` (y down): 相机信息's caption holds its gain the same way.
    static func hold(_ codes: inout Data, width: Int, height: Int, subsample: Int, plate: CGImage, rect r: CGRect) {
        guard width > 0, height > 0, codes.count >= width * height else { return }
        let alpha = alphas(plate)
        let s = max(1, subsample)
        let x0 = max(0, Int(r.minX) / s), x1 = min(width - 1, (Int(r.maxX) - 1) / s)
        let y0 = max(0, Int(r.minY) / s), y1 = min(height - 1, (Int(r.maxY) - 1) / s)
        guard x0 <= x1, y0 <= y1 else { return }
        let pw = plate.width, ph = plate.height
        codes.withUnsafeMutableBytes { raw in
            let c = raw.bindMemory(to: UInt8.self)
            for by in y0...y1 {
                for bx in x0...x1 {
                    // The block's cover: its pixels' mean alpha.
                    var sum = 0, count = 0
                    for py in (by * s)..<min((by + 1) * s, Int(r.maxY)) where py >= Int(r.minY) {
                        for px in (bx * s)..<min((bx + 1) * s, Int(r.maxX)) where px >= Int(r.minX) {
                            let u = px - Int(r.minX), v = py - Int(r.minY)
                            guard u < pw, v < ph else { continue }
                            sum += Int(alpha[v * pw + u]); count += 1
                        }
                    }
                    guard count > 0 else { continue }
                    let a = Double(sum) / Double(s * s) / 255
                    let i = by * width + bx
                    c[i] = UInt8((Double(c[i]) * (1 - a)).rounded())
                }
            }
        }
    }

    /// An image's alpha, row-major, y down.
    static func alphas(_ plate: CGImage) -> [UInt8] {
        let w = plate.width, h = plate.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [UInt8](repeating: 0, count: w * h) }
        ctx.draw(plate, in: CGRect(x: 0, y: 0, width: w, height: h))
        // A bitmap context's memory is top row first.
        return (0..<(w * h)).map { rgba[$0 * 4 + 3] }
    }

    // MARK: - the self-test's broken rules

    #if CREDIT_MARK_SELFTEST
    enum Broken: String, CaseIterable { case smoothCode, outsideBox, noHold, bandIgnored }
    nonisolated(unsafe) static var broken: Broken?

    /// The code drawn as a one-pixel-a-module image enlarged with smoothing: what a resize with interpolation makes.
    private static func smoothCode() -> CGImage? {
        let n = code.count
        guard n > 0, let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.setFillColor(gray: 0.11, alpha: 1)
        for (y, row) in code.enumerated() { for (x, d) in row.enumerated() where d { ctx.fill(CGRect(x: x, y: n - 1 - y, width: 1, height: 1)) } }
        return ctx.makeImage()
    }
    #endif
}
