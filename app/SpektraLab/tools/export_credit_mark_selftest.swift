//  export_credit_mark_selftest.swift — the "made with FilmLab" mark on an exported file, checked on this Mac.
//
//      tools/selftest.sh --only export_credit_mark_selftest
//      "$out/export_credit_mark_selftest" [--keep DIR]   # keep the JPEGs it wrote, to look at
//      "$out/export_credit_mark_selftest" --self-test     # each broken rule must be caught
//
//  `Engine/ExportCreditMark.swift` lays the FilmLab mark — a line-drawn FilmLab frame, words (A: 「使用 FilmLab 制作」,
//  B: FILMLAB as an edge print) or none (纯图标), and a QR code for FilmLab's page — in one tone, with no card, in the
//  photograph's lower right or on the border's widened bottom edge. What it must not get wrong, and what is held here:
//
//  - **the code scans**: each case's stamped picture is written as a JPEG by the export's own writer
//    (`ExportWriter.write`), read back, and Vision (`VNDetectBarcodesRequest`) must find one QR code saying exactly
//    `ExportCreditMark.address`, inside the mark — at a 1080 px post and a 24 MP file, on dark and bright corners,
//    on white paper and black;
//  - **crisp**: every pixel of the code's area is ink or paper, none between (no interpolation smoothing), with
//    white its quiet zone round it;
//  - **WeChat, and no bigger**: at least 2 px a module once Moments has scaled the file to 1080 px on its long side
//    (the owner's Moments test, 2026-12-20: every mark from 1.4 px scanned; they picked 2, "A2"), and the smallest
//    module that gives it — one fewer pixel would fall below 2 (4 was "这太夸张了");
//  - **the words**: A's words and B's FILMLAB at option 3's size for the photograph (`ExportCreditMetrics.wordsInk`),
//    not the code's — they stay put while the code grows for WeChat — centred on the code, in Futura's condensed
//    capitals tracked out (the owner's pick from the type sheet), the line mark the words' size;
//  - **the tone**: white ink on a dark corner, dark on a bright one and on white paper;
//  - **where**: on the photograph inside its box (the gate under a film edge, the picture inside a border), the safe
//    margin in from its lower right; on the paper, in the border's bottom band (widened for it: `ExportFrameLayout`),
//    centred in it, the code's right edge on the picture's; nothing outside the mark's image changed;
//  - **the page agrees**: the place worked out on the picture alone (what 导出's canvas and 预览效果 are given) is the
//    file's, moved by the picture's offset on the sheet;
//  - **HDR**: the gain map is held to none under the mark and untouched elsewhere;
//  - a picture too small for the mark gets none, and is handed back as it was.

import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

struct Checker {
    var passed = 0
    var failed = 0
    var quiet = false
    mutating func expect(_ ok: Bool, _ what: @autoclosure () -> String) {
        if ok { passed += 1 } else {
            failed += 1
            if !quiet { print("  FAILED: \(what())") }
        }
    }
}

/// A busy "photograph": gradients, discs and noise right up to its corners, so the mark is laid on something; `bright`
/// lifts it all towards white (a sky, a white wall).
func picture(_ size: PixelSize, space: CGColorSpace, bits: Int, seed: UInt64, bright: Bool = false) -> CGImage {
    let info = bits == 16 ? CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
                          : CGImageAlphaInfo.noneSkipLast.rawValue
    let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: bits, bytesPerRow: 0, space: space,
                        bitmapInfo: info)!
    let g = CGGradient(colorsSpace: space, colors: [CGColor(red: 0.1, green: 0.25, blue: 0.4, alpha: 1),
                                                    CGColor(red: 0.85, green: 0.6, blue: 0.3, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
    var s = seed
    func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) }
    for _ in 0..<160 {
        let r = (0.02 + 0.12 * next()) * Double(min(size.width, size.height))
        ctx.setFillColor(CGColor(red: next(), green: next(), blue: next(), alpha: 0.6))
        ctx.fillEllipse(in: CGRect(x: next() * Double(size.width) - r, y: next() * Double(size.height) - r, width: 2 * r, height: 2 * r))
    }
    // Fine noise in the lower right, where the mark goes.
    let step = max(2, min(size.width, size.height) / 300)
    for y in stride(from: 0, to: size.height / 3, by: step) {
        for x in stride(from: size.width * 2 / 3, to: size.width, by: step) {
            ctx.setFillColor(CGColor(gray: bright ? 0.75 + 0.25 * next() : next(), alpha: 0.5))
            ctx.fill(CGRect(x: x, y: y, width: step, height: step))
        }
    }
    if bright {
        ctx.setFillColor(CGColor(gray: 1, alpha: 0.7))
        ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    }
    return ctx.makeImage()!
}

/// The picture laid on a border's sheet as the export lays it (`ExportFrameSheet`): the platform's paper, the
/// border's, then the picture at `pictureOutput` (y down).
func sheet(_ image: CGImage, layout: ExportFrameLayout, border: ExportRecipe.FrameBorder?, pad: ExportPlatformPad?) -> CGImage {
    let ctx = CGContext(data: nil, width: layout.output.width, height: layout.output.height, bitsPerComponent: image.bitsPerComponent,
                        bytesPerRow: 0, space: image.colorSpace!, bitmapInfo: image.bitmapInfo.rawValue)!
    ctx.setFillColor(CGColor(gray: pad?.colour == .black ? 0 : 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: layout.output.width, height: layout.output.height))
    let f = layout.frame.applying(layout.fitTransform)
    ctx.setFillColor(CGColor(gray: border?.colour == .black ? 0 : 1, alpha: 1))
    ctx.fill(CGRect(x: f.minX, y: CGFloat(layout.output.height) - f.maxY, width: f.width, height: f.height))
    let p = layout.pictureOutput
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: p.minX, y: CGFloat(layout.output.height) - p.maxY, width: p.width, height: p.height))
    return ctx.makeImage()!
}

/// RGBA8 sRGB of an image, rows top first.
func rgba(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let ctx = CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return out
}

/// The image's own bytes, rows top first (for "nothing outside the plate changed": exact at any depth).
func bytes(_ image: CGImage) -> (data: Data, row: Int) {
    (image.dataProvider!.data! as Data, image.bytesPerRow)
}

struct Case {
    var name: String
    var size: PixelSize
    var style: ExportCreditMark.Style
    var words = "Made with FilmLab"
    var language: String? = "en"
    var box = CGRect(x: 0, y: 0, width: 1, height: 1)
    var placement: ExportCreditMark.Placement = .photo
    var border: ExportRecipe.FrameBorder? = nil
    var pad: ExportPlatformPad? = nil
    var limit: ExportRecipe.Size = .full
    var space = CGColorSpace.sRGB
    var bits = 8
    var quality = 90
    var bright = false
    /// The style the mark must come out in (a signature falls back to 纯图标 where its words do not fit).
    var expect: ExportCreditMark.Style? = nil
    /// The ink it must take.
    var tone: ExportCreditMark.Tone
    /// It must land on the paper.
    var onBand = false
}

let white6 = ExportRecipe.FrameBorder(enabled: true, percent: 6, colour: .white)

let cases: [Case] = [
    // A 1080 px post: the module's floor. Dark corner: white ink.
    Case(name: "post 1620x1080 A zh-Hans", size: PixelSize(width: 1620, height: 1080), style: .signature,
         words: "使用 FilmLab 制作", language: "zh-Hans", tone: .light),
    Case(name: "post 1080x1350 portrait icon", size: PixelSize(width: 1080, height: 1350), style: .icon, tone: .light),
    // A bright corner: dark ink.
    Case(name: "bright 2400x1600 B", size: PixelSize(width: 2400, height: 1600), style: .edgePrint, bright: true, tone: .dark),
    Case(name: "bright 1440x1920 A", size: PixelSize(width: 1440, height: 1920), style: .signature, words: "使用 FilmLab 制作",
         language: "zh-Hans", bright: true, tone: .dark),
    // On the paper: the border's bottom edge widened for it.
    Case(name: "Instagram 1440 short edge, white border 6%, A on the border", size: PixelSize(width: 1800, height: 1200),
         style: .signature, words: "使用 FilmLab 製作", language: "zh-Hant", placement: .border, border: white6.marked,
         limit: .shortEdge(1440), tone: .dark, onBand: true),
    Case(name: "WeChat 1080 long edge, white border 6%, B on the border", size: PixelSize(width: 4000, height: 3000),
         style: .edgePrint, placement: .border, border: white6.marked, limit: .longEdge(1080), tone: .dark, onBand: true),
    Case(name: "pad + black border 3%, portrait, B on the border", size: PixelSize(width: 1200, height: 2000), style: .edgePrint,
         placement: .border, border: ExportRecipe.FrameBorder(enabled: true, percent: 3, colour: .black).marked,
         pad: ExportPlatformPad(fits: 0.75...1.91, colour: .white), limit: .shortEdge(1440), tone: .light, onBand: true),
    Case(name: "24 MP portrait P3, icon on the border, full size", size: PixelSize(width: 4000, height: 6000), style: .icon,
         placement: .border, border: white6.marked, space: CGColorSpace.displayP3, tone: .dark, onBand: true),
    // On the border asked, no border: on the photograph.
    Case(name: "on the border with no border: the photo", size: PixelSize(width: 2000, height: 1500), style: .signature,
         placement: .border, tone: .light),
    // A film edge: the gate inside the film's canvas (135 on its rebate, sprocket holes above and below).
    Case(name: "135 film edge, gate box, A ja", size: PixelSize(width: 3000, height: 2200), style: .signature,
         words: "FilmLab で制作", language: "ja", box: CGRect(x: 0.06, y: 0.16, width: 0.88, height: 0.68), tone: .light),
    Case(name: "120 6x6 film edge, portrait canvas, icon", size: PixelSize(width: 2400, height: 2700), style: .icon,
         box: CGRect(x: 0.05, y: 0.09, width: 0.9, height: 0.8), tone: .light),
    // A large file, in Display P3, 8-bit JPEG at 100.
    Case(name: "24 MP landscape P3 B", size: PixelSize(width: 6000, height: 4000), style: .edgePrint,
         space: CGColorSpace.displayP3, quality: 100, tone: .light),
    // Every export size WeChat is handed: a 2048 px long edge, a 4000 px one, landscape and portrait, on the photo and
    // the border, dark and bright.
    Case(name: "2048 long edge, bright, A on the photo", size: PixelSize(width: 6000, height: 4000), style: .signature,
         words: "使用 FilmLab 制作", language: "zh-Hans", limit: .longEdge(2048), bright: true, tone: .dark),
    Case(name: "2048 long edge portrait, white border 6%, B on the border", size: PixelSize(width: 4000, height: 6000),
         style: .edgePrint, placement: .border, border: white6.marked, limit: .longEdge(2048), tone: .dark, onBand: true),
    Case(name: "4000 long edge portrait, icon on the photo", size: PixelSize(width: 4000, height: 6000), style: .icon,
         limit: .longEdge(4000), tone: .light),
    Case(name: "4000 long edge, white border 6%, A on the border", size: PixelSize(width: 6000, height: 4000),
         style: .signature, words: "使用 FilmLab 制作", language: "zh-Hans", placement: .border, border: white6.marked,
         limit: .longEdge(4000), tone: .dark, onBand: true),
    // Narrow: A's words do not fit, so it is 纯图标.
    Case(name: "narrow 400x1200 A falls back", size: PixelSize(width: 400, height: 1200), style: .signature, expect: .icon, tone: .light),
]

extension ExportRecipe.FrameBorder {
    var marked: Self { var b = self; b.markBand = true; return b }
}

/// WeChat Moments, as near as this Mac can come to it: the whole file scaled to `long` pixels on its long side (never
/// up), then a JPEG at quality 0.70 — what a post is re-encoded to before anyone presses 识别图中二维码.
func wechat(_ image: CGImage, long: Int) -> CGImage {
    let k = min(1, Double(long) / Double(max(image.width, image.height)))
    let w = max(1, Int((Double(image.width) * k).rounded())), h = max(1, Int((Double(image.height) * k).rounded()))
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let data = NSMutableData()
    let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.70] as CFDictionary)
    CGImageDestinationFinalize(dst)
    return CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data, nil)!, 0, nil)!
}

/// Two readers: Vision's and Core Image's older `CIDetector`.
func readers(_ image: CGImage) -> (vision: [String], ci: [String]) {
    let r = VNDetectBarcodesRequest()
    r.symbologies = [.qr]
    try? VNImageRequestHandler(cgImage: image).perform([r])
    let d = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
    let ci = d?.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
    return ((r.results ?? []).compactMap(\.payloadStringValue), ci)
}

func load(_ url: URL) -> CGImage? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

func decode(_ url: URL) -> [VNBarcodeObservation] {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    let handler = VNImageRequestHandler(url: url, options: [:])
    try? handler.perform([request])
    return request.results ?? []
}

func light(_ px: [UInt8], _ w: Int, _ x: Int, _ y: Int) -> Int {
    let o = (y * w + x) * 4
    return (Int(px[o]) + Int(px[o + 1]) + Int(px[o + 2])) / 3
}

func run(_ c: inout Checker, keep: URL?) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("credit-mark-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    c.expect(ExportCreditMark.address == "https://laminate.one/filmlab", "the address is FilmLab's download page")
    c.expect(!ExportCreditMark.code.isEmpty && ExportCreditMark.code.count == ExportCreditMark.code.first?.count,
             "Core Image made a square code (\(ExportCreditMark.code.count) modules)")
    c.expect(ExportCreditMark.code.count == ExportCreditMetrics.modules,
             "the border's band is sized for the code's \(ExportCreditMark.code.count) modules (ExportCreditMetrics.modules \(ExportCreditMetrics.modules))")

    for (i, k) in cases.enumerated() {
        let space = CGColorSpace(name: k.space)!
        let photo = picture(k.size, space: space, bits: k.bits, seed: UInt64(i + 1), bright: k.bright)
        var base = photo
        var pictureRect = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        var band: CGRect?
        var layout: ExportFrameLayout?
        if k.border != nil || k.pad != nil || k.limit != .full {
            if let l = ExportFrameLayout.make(picture: k.size, frame: k.border, platformPad: k.pad, limit: k.limit) {
                base = sheet(photo, layout: l, border: k.border, pad: k.pad)
                pictureRect = l.pictureOutput
                band = l.bandOutput
                layout = l
            }
        }
        if k.onBand {
            guard let l = layout, let b = band else { c.expect(false, "\(k.name): the border has no band for the mark"); continue }
            let need = Double(ExportCreditMetrics.band(fileLong: Double(max(base.width, base.height))))
            c.expect(l.footer > 0 && Double(b.height) >= need - 1,
                     "\(k.name): the bottom edge is widened (\(l.footer) px on the sheet) to hold the mark: band \(Int(b.height)) px of \(Int(need))")
            c.expect(abs((l.picture.minY - l.frame.minY) - (l.picture.minX - l.frame.minX)) < 0.5,
                     "\(k.name): the top edge keeps the sides' width")
            c.expect(abs(Double(l.output.width) * Double(l.sheet.height) - Double(l.output.height) * Double(l.sheet.width)) <= Double(max(l.sheet.width, l.sheet.height)),
                     "\(k.name): the file is the sheet's shape")
        }
        var mark = ExportCreditMark.Mark(style: k.style, words: k.words, language: k.language, box: k.box, placement: k.placement)
        // As the app hands it: the page's tone on the photograph (the bright cases leave it to the file's corner).
        if !k.onBand, !k.bright { mark.tone = k.tone }
        guard let made = try? ExportCreditMark.stamp(base, mark: mark, picture: pictureRect, band: band), let placed = made.placed else {
            c.expect(false, "\(k.name): no mark laid"); continue
        }
        let out = made.image, r = placed.rect, box = placed.box, p = placed.plan
        let m = p.module
        c.expect(out.width == base.width && out.height == base.height && out.bitsPerComponent == base.bitsPerComponent,
                 "\(k.name): the file keeps its size and depth")
        c.expect(placed.onBand == k.onBand, "\(k.name): on the \(placed.onBand ? "paper" : "photograph"), not the \(k.onBand ? "paper" : "photograph")")
        if placed.onBand {
            let code = p.code.offsetBy(dx: r.minX, dy: r.minY)
            c.expect(r.minY >= box.minY - 0.5 && r.maxY <= box.maxY + 0.5 && abs(r.midY - box.midY) <= 1,
                     "\(k.name): the mark \(r) is centred in the band \(box)")
            c.expect(abs(code.maxX - pictureRect.maxX) <= 1, "\(k.name): the code's right edge \(code.maxX) is the picture's \(pictureRect.maxX)")
            c.expect(r.minX >= box.minX, "\(k.name): the mark is on the paper")
        } else {
            let short = Double(min(box.width, box.height))
            let inset = max(2, (ExportCreditMark.margin * short).rounded())
            c.expect(r.minX >= box.minX + inset - 1 && r.minY >= box.minY + inset - 1 && r.maxX <= box.maxX - inset + 1 && r.maxY <= box.maxY - inset + 1,
                     "\(k.name): the mark \(r) is inside the photograph's box \(box), \(inset) px in")
            c.expect(abs(Double(r.maxX) - (Double(box.maxX) - inset)) <= 1 && abs(Double(r.maxY) - (Double(box.maxY) - inset)) <= 1,
                     "\(k.name): the mark sits in the box's lower right, the safe margin in (\(r) in \(box))")
        }
        // The code sized from the whole file's long side (WeChat scales the file, border and all).
        let fileLong = Double(max(base.width, base.height))
        c.expect(m == ExportCreditMetrics.module(fileLong: fileLong),
                 "\(k.name): \(m) px a module, \(ExportCreditMetrics.module(fileLong: fileLong)) for a \(Int(fileLong)) px long side")
        c.expect(r.minX == r.minX.rounded() && r.minY == r.minY.rounded(), "\(k.name): the mark is on whole pixels")
        c.expect(m >= ExportCreditMetrics.minimumModule, "\(k.name): \(m) px a module")
        // No bigger than WeChat needs: a module one pixel smaller would fall below 2 px after the 1080 px re-encode.
        let k1080 = min(1, ExportCreditMetrics.wechatLongSide / fileLong)
        c.expect(Double(m) * k1080 >= 2 - 1e-9 && (m == ExportCreditMetrics.minimumModule || Double(m - 1) * k1080 < 2),
                 "\(k.name): \(m) px a module is \(String(format: "%.2f", Double(m) * k1080)) px after WeChat's 1080, the least at or over 2 wanted")
        if let style = k.expect { c.expect(p.style == style, "\(k.name): drawn as \(style), not \(p.style)") }
        c.expect(p.tone == k.tone, "\(k.name): \(p.tone) ink, not \(k.tone)")
        // The owner's pick (3): the words small beside the code — their ink option 3's size for the photograph (the box
        // it was placed in; the picture, on the paper), however large the code — centred on it — in
        // Futura's condensed capitals, tracked out, with PingFang Light for the Chinese; the line mark the words' size.
        let side = Double(p.code.width)
        let codeMid = Double(p.code.midY)
        if let at = p.wordsAt, p.style != .icon {
            let face: ExportCreditMark.Face = p.style == .edgePrint ? .edge : .text
            let ink = ExportCreditMark.inkBounds(p.words, face: face, size: p.fontSize, tracking: p.tracking, language: p.language)
            let short = placed.onBand ? Double(min(pictureRect.width, pictureRect.height)) : Double(min(box.width, box.height))
            let want = ExportCreditMetrics.wordsInk(shortSide: short)
            c.expect(abs(Double(ink.height) - want) <= 1.5,
                     "\(k.name): the words are \(Int(ink.height)) px tall, \(Int(want)) wanted (option 3's for a \(Int(short)) px short side; the code is \(Int(side)))")
            // y down: the baseline less the ink's middle above it.
            let inkMid = Double(at.y) - Double(ink.midY)
            c.expect(abs(inkMid - codeMid) <= 1, "\(k.name): the words' middle \(inkMid) is the code's \(codeMid)")
            let font = ExportCreditMark.face(face, size: p.fontSize, language: p.language)
            c.expect((CTFontCopyPostScriptName(font) as String) == "Futura-CondensedMedium",
                     "\(k.name): set in \(CTFontCopyPostScriptName(font)), not Futura's condensed")
            c.expect(p.tracking >= 0.1, "\(k.name): tracked out (\(p.tracking) em)")
            c.expect(!p.words.contains { $0.isASCII && $0.isLowercase }, "\(k.name): the Latin in capitals (\(p.words))")
            c.expect(abs(Double(p.glyph.height) - 1.22 * Double(ink.height)) <= 1.5 && abs(Double(p.glyph.midY) - codeMid) <= 1,
                     "\(k.name): the line mark \(Int(p.glyph.height)) px, the words' size, on the code's middle")
            let inkLeft = Double(at.x) + Double(ink.minX), inkRight = Double(at.x) + Double(ink.maxX)
            c.expect(Double(p.glyph.maxX) < inkLeft && inkRight < Double(p.tile.minX),
                     "\(k.name): mark, words and code in a row, apart")
            if placed.onBand {
                // On the paper, the drawn words' rows: as tall as planned (no stale face, no stale size).
                let px = rgba(out)
                var top = Int.max, foot = Int.min
                let x0 = Int(r.minX + CGFloat(inkLeft)), x1 = Int(r.minX + CGFloat(inkRight))
                for y in Int(r.minY)..<Int(r.maxY) {
                    for x in stride(from: x0, to: x1, by: 1) {
                        let l = light(px, out.width, x, y)
                        if p.tone == .dark ? l < 128 : l > 128 { top = min(top, y); foot = max(foot, y); break }
                    }
                }
                let drawn = foot - top + 1
                c.expect(abs(Double(drawn) - want) <= 3, "\(k.name): the words drawn \(drawn) px tall on the paper, \(Int(want)) wanted")
            }
        } else if p.style != .icon {
            c.expect(false, "\(k.name): no words for \(p.style)")
        }

        // Nothing outside the mark's image changed: the picture's own bytes, row by row.
        let pr = placed.plateRect
        let (a, ra) = bytes(base), (b, rb) = bytes(out)
        let pixelBytes = base.bitsPerPixel / 8
        var outside = 0
        a.withUnsafeBytes { pa in b.withUnsafeBytes { pb in
            for y in stride(from: 0, to: base.height, by: 3) {
                let inRows = CGFloat(y) >= pr.minY && CGFloat(y) < pr.maxY
                for x in stride(from: 0, to: base.width, by: 3) where !(inRows && CGFloat(x) >= pr.minX && CGFloat(x) < pr.maxX) {
                    for k in 0..<min(pixelBytes, 6) where pa[y * ra + x * pixelBytes + k] != pb[y * rb + x * pixelBytes + k] { outside += 1 }
                }
            }
        } }
        c.expect(outside == 0, "\(k.name): \(outside) samples changed outside the mark")

        // Crisp: the code's pixels are ink or paper; its quiet zone is paper.
        let px = rgba(out)
        let code = p.code.offsetBy(dx: r.minX, dy: r.minY)
        var between = 0, inkCount = 0
        for y in Int(code.minY)..<Int(code.maxY) {
            for x in Int(code.minX)..<Int(code.maxX) {
                let l = light(px, out.width, x, y)
                if l < 70 { inkCount += 1 } else if l < 200 { between += 1 }
            }
        }
        c.expect(between == 0 && inkCount > 0, "\(k.name): the code is crisp (\(between) pixels between ink and paper)")
        let q = CGFloat(ExportCreditMetrics.quiet * m)
        var dim = 0
        for t in stride(from: 1, to: Int(q) - 1, by: 1) {
            for x in stride(from: Int(code.minX), to: Int(code.maxX), by: 2) {
                if light(px, out.width, x, Int(code.minY) - t) < 220 || light(px, out.width, x, Int(code.maxY) - 1 + t) < 220 { dim += 1 }
            }
        }
        c.expect(dim == 0, "\(k.name): \(ExportCreditMetrics.quiet) modules of white round the code (\(dim) dim pixels)")
        // The line mark is drawn, in its tone.
        let g = p.glyph.offsetBy(dx: r.minX, dy: r.minY)
        var inked = 0
        for y in stride(from: Int(g.minY), to: Int(g.maxY), by: 1) {
            let l = light(px, out.width, Int(g.minX + max(1, CGFloat(p.stroke) / 2)), y)
            if p.tone == .light ? l > 200 : l < 90 { inked += 1 }
        }
        c.expect(inked > Int(g.height) / 3, "\(k.name): the frame's left edge is drawn in \(p.tone) ink (\(inked) of \(Int(g.height)) rows)")

        // The page's place: the same mark, worked out on the picture alone and moved by its offset.
        let pageBand = band.map { $0.offsetBy(dx: -pictureRect.minX, dy: -pictureRect.minY) }
        if let page = ExportCreditMark.place(mark, picture: CGRect(origin: .zero, size: pictureRect.size), band: pageBand,
                                             tone: placed.onBand ? (k.border?.colour == .black ? .light : .dark) : nil,
                                             fileLong: fileLong) {
            let moved = page.rect.offsetBy(dx: pictureRect.minX, dy: pictureRect.minY)
            var pagePlan = page.plan
            if k.bright { pagePlan.tone = p.tone }   // the page hands its tone; here the file read its own corner
            c.expect(pagePlan == p && abs(moved.minX - r.minX) <= 1 && abs(moved.minY - r.minY) <= 1,
                     "\(k.name): the page's mark \(moved) is the file's \(r)")
        } else { c.expect(false, "\(k.name): the page places no mark") }

        // The file: the export's writer, then Vision.
        let url = folder.appendingPathComponent("\(i)-\(k.style.rawValue).jpg")
        do {
            _ = try ExportWriter.write(out, format: .jpeg, quality: k.quality, to: url)
        } catch { c.expect(false, "\(k.name): the JPEG was not written: \(error)"); continue }
        let found = decode(url)
        let said = found.compactMap(\.payloadStringValue)
        c.expect(said == [ExportCreditMark.address], "\(k.name): Vision reads \(said), not [\(ExportCreditMark.address)]")
        if let o = found.first {
            // Vision's box: normalised, origin lower left.
            let bb = o.boundingBox
            let seen = CGRect(x: bb.minX * CGFloat(out.width), y: (1 - bb.maxY) * CGFloat(out.height),
                              width: bb.width * CGFloat(out.width), height: bb.height * CGFloat(out.height))
            c.expect(r.insetBy(dx: -2, dy: -2).contains(seen), "\(k.name): the code Vision found \(seen) is the mark's \(r)")
        }
        if let keep {
            try? FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
            let name = k.name.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "%", with: "pc")
            let kept = keep.appendingPathComponent("\(i)-\(name).jpg")
            try? FileManager.default.removeItem(at: kept)
            try? FileManager.default.copyItem(at: url, to: kept)
        }

        // WeChat: the file as Moments re-encodes it — 1080 px on its long side, JPEG 0.70 — must still scan. WeChat's own
        // reader is the judge (the owner's Moments post); here, Apple's readers must still read it there.
        if let back = load(url) {
            let w1080 = readers(wechat(back, long: 1080))
            c.expect(w1080.vision == [ExportCreditMark.address] || w1080.ci == [ExportCreditMark.address],
                     "\(k.name): after WeChat's 1080 px, Vision reads \(w1080.vision), Core Image \(w1080.ci)")
            if w1080.vision != [ExportCreditMark.address] { print("  note: \(k.name): Vision misses it at 1080 px") }
            if w1080.ci != [ExportCreditMark.address] { print("  note: \(k.name): Core Image misses it at 1080 px") }
        }

        // HDR: the gain map held to none under the code's tile, at a full-size map and a quarter one.
        for s in [1, 4] {
            let mw = (out.width + s - 1) / s, mh = (out.height + s - 1) / s
            var codes = Data(repeating: 180, count: mw * mh)
            ExportCreditMark.hold(&codes, width: mw, height: mh, subsample: s, under: placed)
            let tile = p.tile.offsetBy(dx: r.minX, dy: r.minY)
            let ix = Int(tile.midX) / s, iy = Int(tile.midY) / s
            let ox = Int(max(0, pr.minX - CGFloat(4 * s))) / s, oy = Int(r.midY) / s
            // Opaque white: the code under it is none.
            c.expect(codes[iy * mw + ix] <= 12, "\(k.name): the map under the mark is held (\(codes[iy * mw + ix]) at 1/\(s))")
            c.expect(codes[oy * mw + ox] == 180 && codes[0] == 180, "\(k.name): the map beside the mark is untouched (1/\(s))")
        }
    }

    // Too small for any mark: none, and the image handed back as it was.
    let tiny = picture(PixelSize(width: 160, height: 120), space: CGColorSpace(name: CGColorSpace.sRGB)!, bits: 8, seed: 99)
    let small = try? ExportCreditMark.stamp(tiny, mark: .init(style: .signature, words: "Made with FilmLab"))
    c.expect(small?.placed == nil && small?.image === tiny, "a 160 x 120 picture gets no mark and is handed back as it was")
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        let keep = args.firstIndex(of: "--keep").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        if args.contains("--self-test") {
            var caught = 0
            for rule in ExportCreditMark.Broken.allCases {
                ExportCreditMark.broken = rule
                var c = Checker(quiet: true)
                run(&c, keep: nil)
                if c.failed > 0 { caught += 1 } else { print("  NOT CAUGHT: \(rule.rawValue)") }
            }
            ExportCreditMark.broken = nil
            print("export credit mark self-test: \(caught) of \(ExportCreditMark.Broken.allCases.count) broken rules caught")
            exit(caught == ExportCreditMark.Broken.allCases.count ? 0 : 1)
        }
        var c = Checker()
        let started = Date()
        run(&c, keep: keep)
        print("export credit mark: \(c.passed) passed, \(c.failed) failed, \(cases.count) files read back by Vision in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        exit(c.failed == 0 ? 0 : 1)
    }
}
