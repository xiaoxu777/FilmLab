//  camera_caption_selftest.swift — 导出's 相机信息 (the camera, its settings, the film), checked on this Mac.
//
//      tools/selftest.sh --only camera_caption_selftest
//      "$out/camera_caption_selftest" [--keep DIR]   # keep the stamped files, to look at
//      "$out/camera_caption_selftest" --self-test     # each broken rule must be caught
//
//  `Engine/ExportCameraCaption.swift` writes a frame's camera, lens, settings, film and day on its exported file, in
//  four layouts (A 一行 on the border's widened bottom edge, B 居中 centred under the picture, D 画廊标签 at its left, C
//  照片上 in the photograph's lower left), beside 导出's FilmLab mark. What it must not get wrong, and what is held here:
//
//  - **the words**: 1/250s, f/2.8, f/0.95, 35mm, ISO 400 from EXIF's numbers (rounded, not cut: 1/0.0167 s is 1/60s);
//    the brand from EXIF's Make without the company ("NIKON CORPORATION" → NIKON, "LEICA CAMERA AG" → LEICA), the model
//    without the brand it repeats and Sony's codes as names ("ILCE-7RM5" → α7R V, which the face must have: no letter from another); the day as
//    the camera wrote it;
//  - **the brand's own logo** (the owner, 2026-12-21: "要用官方 logo 图"): every brand FilmLab has one for finds its file,
//    the caption draws it (not the name in words) in the words' one ink, a badge (Leica's red dot) in its own colours; a
//    brand without one is set in words;
//  - **what is missing is left out**: no EXIF still writes the film; nothing at all is no caption;
//  - **where**: A, B and D inside the band the border was widened for (`ExportCaptionMetrics.band`, `ExportFrameLayout`)
//    and the picture's width, at full size; C inside the photograph's box, the safe margin in; never on the FilmLab mark
//    (on a bar the mark is its bare code at the right); without a border they go on the photograph;
//  - **the page agrees**: the plan laid out on the picture alone with the paper's tone (what the page draws) is the file's;
//  - **only its image changes the file**, and its pixels carry ink; a gain map is held under it;
//  - **纯图标** keeps a hairline between its two squares (the owner, 2026-12-21).

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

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

typealias CC = ExportCameraCaption

func words(_ c: inout Checker) {
    let shutters: [(Double, String)] = [(0.004, "1/250s"), (0.000125, "1/8000s"), (0.0167, "1/60s"), (1.0 / 3, "1/3s"),
                                        (0.00625, "1/160s"), (0.5, "0.5s"), (1.3, "1.3s"), (2, "2s"), (30, "30s"), (0.8, "0.8s")]
    for (t, want) in shutters { c.expect(CC.shutter(t) == want, "\(t) s is \(want), not \(CC.shutter(t) ?? "nil")") }
    c.expect(CC.shutter(0) == nil && CC.shutter(-1) == nil && CC.shutter(.nan) == nil, "no shutter for 0, negative, NaN")
    let apertures: [(Double, String)] = [(2.8, "f/2.8"), (8, "f/8"), (1.4, "f/1.4"), (11, "f/11"), (5.6, "f/5.6"), (2.0, "f/2"),
                                         (0.95, "f/0.95"), (1.7, "f/1.7"), (22, "f/22")]
    for (f, want) in apertures { c.expect(CC.aperture(f) == want, "f-number \(f) is \(want), not \(CC.aperture(f) ?? "nil")") }
    let focals: [(Double, String)] = [(35, "35mm"), (23, "23mm"), (4.3, "4.3mm"), (6, "6mm"), (105.2, "105mm"), (50.0, "50mm")]
    for (mm, want) in focals { c.expect(CC.focal(mm) == want, "\(mm) mm is \(want), not \(CC.focal(mm) ?? "nil")") }
    c.expect(CC.iso(400) == "ISO 400" && CC.iso(0) == nil, "ISO 400; no ISO for 0")
    var f = CC.Facts()
    f.focal = 23; f.fNumber = 2.8; f.seconds = 0.004; f.iso = 400
    c.expect(CC.exposure(f) == "23mm   f/2.8   1/250s   ISO 400", "the settings' line: \(CC.exposure(f) ?? "nil")")
    f.focal = nil; f.iso = nil
    c.expect(CC.exposure(f) == "f/2.8   1/250s", "what is missing is left out: \(CC.exposure(f) ?? "nil")")
    c.expect(CC.exposure(CC.Facts()) == nil, "no settings, no line")

    let brands: [(String, String?)] = [
        ("SONY", "SONY"), ("NIKON CORPORATION", "NIKON"), ("NIKON", "NIKON"), ("FUJIFILM", "FUJIFILM"), ("Hasselblad", "HASSELBLAD"),
        ("LEICA CAMERA AG", "LEICA"), ("Leica Camera AG", "LEICA"), ("Canon", "CANON"), ("RICOH IMAGING COMPANY, LTD.", "RICOH"),
        ("OM Digital Solutions", "OM SYSTEM"), ("OLYMPUS IMAGING CORP.", "OLYMPUS"), ("OLYMPUS CORPORATION", "OLYMPUS"),
        ("Apple", "APPLE"), ("Panasonic", "PANASONIC"), ("PENTAX Corporation", "PENTAX"), ("Phase One A/S", "PHASE ONE"),
        ("DJI", "DJI"), ("samsung", "SAMSUNG"), ("Xiaomi", "XIAOMI"), ("Google", "GOOGLE"), ("EASTMAN KODAK COMPANY", "KODAK"),
        ("FUJI PHOTO FILM CO., LTD.", "FUJIFILM"), ("SIGMA", "SIGMA"), ("  ", nil), ("", nil),
    ]
    for (make, want) in brands { c.expect(CC.brand(make: make) == want, "Make \"\(make)\" is \(want ?? "nil"), not \(CC.brand(make: make) ?? "nil")") }
    let models: [(String, String, String?)] = [
        ("LEICA Q3", "LEICA CAMERA AG", "Q3"), ("LEICA M11", "Leica Camera AG", "M11"), ("Canon EOS R5", "Canon", "EOS R5"),
        ("ILCE-7RM5", "SONY", "α7R V"), ("ILCE-6700", "SONY", "α6700"), ("ILCE-1", "SONY", "α1"),
        ("ILCE-7M4", "SONY", "α7 IV"), ("ILCE-7CM2", "SONY", "α7C II"), ("ILCE-7C", "SONY", "α7C"), ("DSC-RX100M7", "SONY", "RX100 VII"), ("DSC-RX1RM2", "SONY", "RX1R II"),
        ("NIKON Z 7_2", "NIKON CORPORATION", "Z 7II"), ("Z f", "NIKON CORPORATION", "Z f"), ("X-T5", "FUJIFILM", "X-T5"),
        ("X2D 100C", "Hasselblad", "X2D 100C"), ("iPhone 15 Pro", "Apple", "iPhone 15 Pro"),
        ("RICOH GR III", "RICOH IMAGING COMPANY, LTD.", "GR III"), ("", "SONY", nil), ("E-M1MarkII", "OLYMPUS IMAGING CORP.", "E-M1MarkII"),
    ]
    for (model, make, want) in models {
        c.expect(CC.model(model, make: make) == want, "Model \"\(model)\" (\(make)) is \(want ?? "nil"), not \(CC.model(model, make: make) ?? "nil")")
    }
    // One face: every letter of a Sony's name and of the settings is Avenir Next's own, none filled from another.
    for text in ["α7R V", "24mm   f/2.8   1/80s   ISO 1000", "Kodak Portra 400 · Portra Endura"] {
        for strong in [false, true] {
            let runs = CTLineGetGlyphRuns(CC.line(text, size: 40, strong: strong, tracking: 0.03, language: "zh-Hans", colour: CGColor(gray: 0, alpha: 1))) as! [CTRun]
            let faces = Set(runs.map { r -> String in
                let a = CTRunGetAttributes(r) as NSDictionary
                return CTFontCopyPostScriptName(a[kCTFontAttributeName] as! CTFont) as String
            })
            c.expect(faces == [strong ? "AvenirNext-Medium" : "AvenirNext-Regular"], "\"\(text)\" is set in one face (\(faces.sorted()))")
        }
    }
    // The logos: every brand's file is there and reads; a brand without one has none.
    for (brand, key) in CC.logoKeys {
        let logo = CC.logo(brand: brand)
        c.expect(logo?.key == key && (logo?.aspect ?? 0) > 0.5, "\(brand)'s logo \(key).pdf reads (\(String(describing: logo)))")
    }
    c.expect(CC.logo(brand: "LEICA")?.badge == true && CC.logo(brand: "SONY")?.badge == false, "Leica's red dot is a badge, SONY is not")
    c.expect(CC.logo(brand: "OM SYSTEM") == nil && CC.logo(brand: "GOOGLE") == nil && CC.logo(brand: nil) == nil,
             "no logo for a brand FilmLab has none of")
    c.expect(CC.brand(make: "Carl Zeiss AG") == "ZEISS" && CC.brand(make: "GoPro") == "GOPRO" && CC.brand(make: "Mamiya") == "MAMIYA",
             "Zeiss, GoPro, Mamiya by name")
    c.expect(CC.day("2026:10:03 14:22:01") == "2026.10.03" && CC.day("0000:00:00 00:00:00") == nil && CC.day("garbage") == nil,
             "the day as the camera wrote it; none for an unset one")
    c.expect(CC.lens("XF23mmF1.4 R LM WR") == "XF23mmF1.4 R LM WR" && CC.lens("----") == nil && CC.lens("0.0 mm f/0.0") == nil && CC.lens("") == nil,
             "a lens name kept, a placeholder dropped")

    // The file's dictionaries as ImageIO hands them.
    let props: [CFString: Any] = [
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T5"] as [CFString: Any],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.004,
                                         kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFocalLength: 23,
                                         kCGImagePropertyExifLensModel: "XF23mmF1.4 R LM WR",
                                         kCGImagePropertyExifDateTimeOriginal: "2026:10:03 14:22:01"] as [CFString: Any],
    ]
    let facts = CC.Facts.of(props)
    let all = CC.Items(camera: true, lens: true, exposure: true, film: true, date: true)
    let full = CC.caption(facts, items: all, film: "Kodak Portra 400 · Supra Endura", layout: .bar, language: "en")
    c.expect(full?.brand == "FUJIFILM" && full?.model == "X-T5" && full?.lens == "XF23mmF1.4 R LM WR"
             && full?.exposure == "23mm   f/2.8   1/250s   ISO 400" && full?.film == "Kodak Portra 400 · Supra Endura"
             && full?.date == "2026.10.03", "a file's facts make the caption: \(String(describing: full))")
    var some = CC.Items(); some.lens = false; some.date = false; some.exposure = false
    let chosen = CC.caption(facts, items: some, film: "Kodak Gold 200", layout: .label, language: "en")
    c.expect(chosen?.lens == nil && chosen?.exposure == nil && chosen?.date == nil && chosen?.model == "X-T5",
             "what is switched off is not said")
    let bare = CC.caption(CC.Facts(), items: all, film: "Kodak Gold 200", layout: .bar, language: "en")
    c.expect(bare != nil && bare?.brand == nil && bare?.exposure == nil && bare?.film == "Kodak Gold 200", "no EXIF still says the film")
    c.expect(CC.caption(CC.Facts(), items: all, film: nil, layout: .bar, language: "en") == nil, "nothing to say is no caption")
}

/// A busy "photograph" on a white sheet, as the border's sheet makes it.
func sheet(_ size: PixelSize, picture: CGRect, seed: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
    let r = CGRect(x: picture.minX, y: CGFloat(size.height) - picture.maxY, width: picture.width, height: picture.height)
    let g = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.08, green: 0.12, blue: 0.2, alpha: 1),
                                                    CGColor(srgbRed: 0.45, green: 0.35, blue: 0.3, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.saveGState(); ctx.clip(to: r)
    ctx.drawLinearGradient(g, start: CGPoint(x: r.minX, y: r.minY), end: CGPoint(x: r.maxX, y: r.maxY), options: [])
    var s = UInt64(seed)
    for _ in 0..<60 {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        let x = r.minX + CGFloat(s % 1000) / 1000 * r.width, y = r.minY + CGFloat((s >> 20) % 1000) / 1000 * r.height
        ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.3, blue: 0.35, alpha: 0.5))
        ctx.fillEllipse(in: CGRect(x: x, y: y, width: r.width * 0.05, height: r.width * 0.05))
    }
    ctx.restoreGState()
    return ctx.makeImage()!
}

func bytes(_ i: CGImage) -> (Data, Int) { (i.dataProvider!.data! as Data, i.bytesPerRow) }

struct Case {
    var name: String
    var size: PixelSize
    var layout: CC.Layout
    var border: Bool = true
    var mark: ExportCreditMark.Placement? = nil
    var style: ExportCreditMark.Style = .signature
    var sparse = false
    var limit: ExportRecipe.Size = .full
    /// A portrait sheet's bar may set its words smaller to fit the picture's width (not below 70 %).
    var shrinks = false
    /// The camera: (Make, Model, the model as written, the logo's file).
    var camera = leica
}

let leica = ("LEICA CAMERA AG", "LEICA Q3", "Q3", "leica")
let sony = ("SONY", "ILCE-7RM5", "α7R V", "sony")
let canon = ("Canon", "Canon EOS R5", "EOS R5", "canon")
let hasselblad = ("Hasselblad", "X2D 100C", "X2D 100C", "hasselblad")

let cases: [Case] = [
    Case(name: "A bar, 24 MP landscape", size: PixelSize(width: 4500, height: 3000), layout: .bar),
    Case(name: "A bar, QR on the band", size: PixelSize(width: 4500, height: 3000), layout: .bar, mark: .border),
    Case(name: "A bar, portrait, QR on the band, Moments", size: PixelSize(width: 3000, height: 4500), layout: .bar, mark: .border,
         limit: .shortEdge(1920), shrinks: true),
    Case(name: "A bar, mark on the photo", size: PixelSize(width: 4000, height: 3000), layout: .bar, mark: .photo),
    Case(name: "A bar, only the film", size: PixelSize(width: 4000, height: 3000), layout: .bar, sparse: true),
    Case(name: "A bar, no border falls to the photo", size: PixelSize(width: 4000, height: 3000), layout: .bar, border: false),
    Case(name: "B label, landscape", size: PixelSize(width: 4500, height: 3000), layout: .label),
    Case(name: "B label, QR beside it", size: PixelSize(width: 4500, height: 3000), layout: .label, mark: .border),
    Case(name: "B label, portrait QR, 1080", size: PixelSize(width: 2000, height: 3000), layout: .label, mark: .border, style: .icon,
         limit: .longEdge(1080)),
    Case(name: "B label, only the film", size: PixelSize(width: 3000, height: 2000), layout: .label, sparse: true),
    Case(name: "C photo, landscape, mark on the photo", size: PixelSize(width: 4500, height: 3000), layout: .photo, border: false, mark: .photo),
    Case(name: "C photo, portrait, icon on the photo", size: PixelSize(width: 3000, height: 4500), layout: .photo, border: false, mark: .photo,
         style: .icon),
    Case(name: "C photo, 1080 post, mark on the photo", size: PixelSize(width: 1080, height: 1350), layout: .photo, border: false, mark: .photo),
    Case(name: "C photo in a border, mark on the band", size: PixelSize(width: 4000, height: 3000), layout: .photo, mark: .border),
    Case(name: "A bar, Sony, QR on the band", size: PixelSize(width: 4500, height: 3000), layout: .bar, mark: .border, camera: sony),
    Case(name: "A bar, Canon red", size: PixelSize(width: 4500, height: 3000), layout: .bar, camera: canon),
    Case(name: "A bar, Hasselblad portrait", size: PixelSize(width: 3000, height: 4500), layout: .bar, mark: .border, shrinks: true,
         camera: hasselblad),
    Case(name: "B label, Sony", size: PixelSize(width: 4500, height: 3000), layout: .label, mark: .border, camera: sony),
    Case(name: "B label, Canon portrait", size: PixelSize(width: 3000, height: 4500), layout: .label, camera: canon),
    Case(name: "D gallery, Sony, landscape", size: PixelSize(width: 4500, height: 3000), layout: .gallery, camera: sony),
    Case(name: "D gallery, Leica, QR beside it", size: PixelSize(width: 4500, height: 3000), layout: .gallery, mark: .border),
    Case(name: "D gallery, Canon portrait, QR, 1080", size: PixelSize(width: 2000, height: 3000), layout: .gallery, mark: .border, style: .icon,
         limit: .longEdge(1080), shrinks: true, camera: canon),
    Case(name: "D gallery, only the film", size: PixelSize(width: 3000, height: 2000), layout: .gallery, sparse: true),
    Case(name: "D gallery, no border falls to the photo", size: PixelSize(width: 4000, height: 3000), layout: .gallery, border: false),
    Case(name: "C photo, Sony, mark on the photo", size: PixelSize(width: 4500, height: 3000), layout: .photo, border: false, mark: .photo,
         camera: sony),
    Case(name: "C photo, Canon portrait", size: PixelSize(width: 3000, height: 4500), layout: .photo, border: false, camera: canon),
]

func layouts(_ c: inout Checker, keep: URL?) {
    func facts(_ camera: (String, String, String, String)) -> CC.Facts {
        CC.Facts.of([
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: camera.0, kCGImagePropertyTIFFModel: camera.1] as [CFString: Any],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 5.6, kCGImagePropertyExifExposureTime: 0.002,
                                             kCGImagePropertyExifISOSpeedRatings: [100], kCGImagePropertyExifFocalLength: 28,
                                             kCGImagePropertyExifLensModel: "SUMMILUX 1:1.7/28 ASPH.",
                                             kCGImagePropertyExifDateTimeOriginal: "2026:11:14 09:12:00"] as [CFString: Any],
        ])
    }
    let all = CC.Items(camera: true, lens: true, exposure: true, film: true, date: true)
    for k in cases {
        var border = ExportRecipe.FrameBorder(enabled: k.border, percent: 4, colour: .white)
        border.markBand = k.mark == .border ? true : nil
        border.captionBand = k.layout.onPaper ? k.layout.rawValue : nil
        let made = ExportFrameLayout.make(picture: k.size, frame: border, platformPad: nil, limit: k.limit)
        let out = made?.output ?? k.size
        let picture = made?.pictureOutput ?? CGRect(x: 0, y: 0, width: k.size.width, height: k.size.height)
        let band = made?.bandOutput
        let image = sheet(out, picture: picture, seed: k.name.count)
        guard var caption = CC.caption(k.sparse ? CC.Facts() : facts(k.camera), items: all, film: "Kodak Gold 200 · Vision 2383",
                                       layout: k.layout, language: "en") else { c.expect(false, "\(k.name): a caption"); continue }
        caption.tone = .light
        let mark = k.mark.map { ExportCreditMark.Mark(style: k.style, words: "Made with FilmLab", language: "en", placement: $0, tone: .light) }
        let U = ExportCaptionMetrics.unit(Double(picture.width), Double(picture.height))
        if k.layout.onPaper, k.border {
            guard let b = band else { c.expect(false, "\(k.name): the border has a band"); continue }
            let need = Double(ExportCaptionMetrics.band(k.layout.rawValue, width: Double(picture.width), height: Double(picture.height)))
            c.expect(Double(b.height) >= need - 1, "\(k.name): the band \(Int(b.height)) px holds the \(k.layout.rawValue)'s \(Int(need))")
        }
        guard let stamped = try? CC.stamp(image, mark: mark, caption: caption, picture: picture, band: band),
              let placed = stamped.caption else { c.expect(false, "\(k.name): the caption is laid"); continue }
        let r = placed.rect, p = placed.plan
        let expected: CC.Layout = k.layout.onPaper && !k.border ? .photo : k.layout
        c.expect(p.layout == expected, "\(k.name): laid as \(p.layout.rawValue), \(expected.rawValue) wanted")
        c.expect(r.minX == r.minX.rounded() && r.minY == r.minY.rounded(), "\(k.name): on whole pixels")
        if !k.sparse {
            // The full caption, at its full size: the band was made for it.
            let want: Double
            switch expected {
            case .bar: want = ExportCaptionMetrics.lineText * U
            case .label: want = ExportCaptionMetrics.centreText * U
            case .gallery: want = ExportCaptionMetrics.galleryModel * U
            case .photo: want = 0
            }
            if want > 0, k.shrinks {
                c.expect(p.cap <= want && p.cap >= 0.7 * want, "\(k.name): set at \(p.cap) px, at most \(want) and no less than 70 %")
            } else if want > 0 { c.expect(abs(p.cap - want) < 0.5, "\(k.name): set at full size (\(p.cap) px, \(want) wanted)") }
            c.expect(p.runs.contains { $0.text.contains("1/500s") } && p.runs.contains { $0.text.contains(k.camera.2) },
                     "\(k.name): says the settings and the model (\(p.runs.map(\.text)))")
            // The brand is its logo, not its name in words; clear of the words; whole inside the caption.
            c.expect(p.logos.map(\.key) == [k.camera.3], "\(k.name): draws \(k.camera.3)'s logo (\(p.logos.map(\.key)))")
            c.expect(!p.runs.contains { $0.text.uppercased().contains(CC.brand(make: k.camera.0) ?? "?") },
                     "\(k.name): the brand is not also in words (\(p.runs.map(\.text)))")
            let bounds = CGRect(x: 0, y: 0, width: p.size.width, height: p.size.height)
            for logo in p.logos {
                c.expect(bounds.insetBy(dx: -0.5, dy: -0.5).contains(logo.rect), "\(k.name): the logo \(logo.rect) inside the caption \(bounds)")
                c.expect(logo.rect.height >= p.cap * 0.4, "\(k.name): the logo \(Int(logo.rect.height)) px high beside \(Int(p.cap)) px words")
                if let plate = CC.plate(p) { logoInk(&c, k.name, plate: plate, plan: p, logo: logo) }
            }
        }
        if placed.onBand, let b = band {
            c.expect(b.contains(r), "\(k.name): the caption \(r) is in the band \(b)")
            c.expect(r.minX >= picture.minX - 1 && r.maxX <= picture.maxX + 1, "\(k.name): within the picture's width \(picture)")
        } else {
            let box = picture
            let inset = max(2, (ExportCreditMetrics.margin * Double(min(box.width, box.height))).rounded())
            c.expect(r.minX >= box.minX + inset - 1 && r.maxY <= box.maxY - inset + 1 && r.minY >= box.minY + inset - 1,
                     "\(k.name): the caption \(r) is in the photograph, \(inset) px in")
            c.expect(abs(Double(r.minX) - (Double(box.minX) + inset)) <= 2, "\(k.name): at the photograph's left, the margin in")
        }
        if let m = stamped.mark {
            c.expect(!m.rect.intersects(r), "\(k.name): the caption \(r) is clear of the mark \(m.rect)")
            if k.layout == .bar, k.border, m.onBand {
                c.expect(m.plan.glyph.width == 0 && m.plan.wordsAt == nil && m.plan.size.width == Int(m.plan.tile.width),
                         "\(k.name): on the bar the mark is its bare code")
                c.expect(abs(m.rect.maxX - (picture.maxX + CGFloat(ExportCreditMark.quiet * m.plan.module))) <= 1,
                         "\(k.name): the code's right edge on the picture's")
            }
        } else if k.mark != nil {
            c.expect(false, "\(k.name): the mark is laid too")
        }
        // The page: laid out on the picture alone, with the paper's tone, it is the file's plan, moved by the picture's place.
        let local = band.map { $0.offsetBy(dx: -picture.minX, dy: -picture.minY) }
        let page = CC.arrange(mark: mark, caption: caption, picture: CGRect(origin: .zero, size: picture.size), band: local,
                              fileLong: Double(max(out.width, out.height)),
                              markTone: local != nil && mark?.placement == .border ? .dark : nil,
                              captionTone: local != nil && caption.layout.onPaper ? .dark : nil)
        c.expect(page.caption?.plan == p, "\(k.name): the page's plan is the file's")
        let pageRect = page.caption.map { $0.rect.offsetBy(dx: picture.minX, dy: picture.minY) } ?? .null
        c.expect(abs(pageRect.minX - r.minX) <= 0.5 && abs(pageRect.minY - r.minY) <= 0.5 && pageRect.size == r.size,
                 "\(k.name): the page puts it where the file has it (\(pageRect) and \(r))")
        if placed.onBand { c.expect(p.tone == .dark, "\(k.name): dark ink on white paper") }

        // Only the images changed the file, and the caption's carries ink.
        let (a, ra) = bytes(image), (bb, rb) = bytes(stamped.image)
        let plates = [placed.plateRect, stamped.mark?.plateRect].compactMap { $0 }
        var outside = 0, inked = 0
        a.withUnsafeBytes { pa in bb.withUnsafeBytes { pb in
            for y in stride(from: 0, to: image.height, by: 3) {
                for x in stride(from: 0, to: image.width, by: 3) {
                    let pt = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                    let differs = (0..<3).contains { pa[y * ra + x * 4 + $0] != pb[y * rb + x * 4 + $0] }
                    if plates.contains(where: { $0.contains(pt) }) { if differs && r.contains(pt) { inked += 1 } }
                    else if differs { outside += 1 }
                }
            }
        } }
        c.expect(outside == 0, "\(k.name): \(outside) samples changed outside the caption and the mark")
        c.expect(inked > 20, "\(k.name): the caption drew \(inked) samples")
        // HDR: the gain held under the caption's ink.
        let mw = image.width, mh = image.height
        var codes = Data(repeating: 180, count: mw * mh)
        CC.hold(&codes, width: mw, height: mh, subsample: 1, under: placed)
        c.expect(codes.contains { $0 < 180 } && codes[0] == 180, "\(k.name): the gain map is held under the caption, untouched elsewhere")

        if let keep {
            try? FileManager.default.createDirectory(at: keep, withIntermediateDirectories: true)
            let name = k.name.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ",", with: "")
            if let d = CGImageDestinationCreateWithURL(keep.appendingPathComponent("\(name).jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(d, stamped.image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
                CGImageDestinationFinalize(d)
            }
        }
    }

    // 纯图标: the line mark, a hairline, the code — three apart, the hairline 80 % of the code's height.
    let icon = ExportCreditMark.plan(.init(style: .icon, words: ""), module: 6)
    if let rule = icon.rule {
        c.expect(icon.glyph.maxX < rule.minX && rule.maxX < icon.tile.minX + CGFloat(ExportCreditMark.quiet * 6) && rule.minX > icon.glyph.maxX,
                 "纯图标: the hairline between the line mark and the code")
        c.expect(abs(rule.height - 0.8 * icon.glyph.height) <= 1 && abs(rule.midY - icon.glyph.midY) <= 1, "纯图标: the hairline 80 % tall, centred")
    } else { c.expect(false, "纯图标 has a hairline between its two squares") }

    // A picture too small for anything: none, handed back as it was.
    let tiny = sheet(PixelSize(width: 120, height: 90), picture: CGRect(x: 0, y: 0, width: 120, height: 90), seed: 1)
    var small = CC.caption(facts(leica), items: all, film: "Kodak Gold 200", layout: .photo, language: "en")!
    small.tone = .light
    let none = try? CC.stamp(tiny, mark: nil, caption: small)
    c.expect(none?.caption == nil && none?.image === tiny, "a 120 x 90 picture gets no caption and is handed back as it was")
}

/// The logo's pixels on the plate: Canon's red wordmark in the words' one ink; Leica's badge in its own red.
func logoInk(_ c: inout Checker, _ name: String, plate: CGImage, plan p: CC.Plan, logo: CC.LogoRun) {
    let b = CGFloat(p.bleed)
    let r = logo.rect.offsetBy(dx: b, dy: b).integral.intersection(CGRect(x: 0, y: 0, width: plate.width, height: plate.height))
    guard let crop = plate.cropping(to: r), let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data else {
        c.expect(false, "\(name): the logo's pixels"); return
    }
    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    let px = data.bindMemory(to: UInt8.self, capacity: crop.width * crop.height * 4)
    var inked = 0, red = 0
    for i in 0..<(crop.width * crop.height) where px[i * 4 + 3] > 200 {
        inked += 1
        if Int(px[i * 4]) > 150 && Int(px[i * 4 + 1]) < 90 { red += 1 }
    }
    c.expect(inked > 30, "\(name): \(logo.key)'s logo drew \(inked) pixels")
    let coloured = logo.key == "leica" || logo.key == "canon"
    let own = logo.badge
    if coloured && own { c.expect(red > inked / 4, "\(name): \(logo.key)'s logo in its own red (\(red) of \(inked))") }
    if coloured && !own { c.expect(red == 0, "\(name): \(logo.key)'s logo in the words' ink (\(red) red)") }
}

func run(_ c: inout Checker, keep: URL?) {
    words(&c)
    layouts(&c, keep: keep)
}

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        // The tree's logos (the app reads its bundle's): a missing folder would set every brand in words, and pass.
        CC.logoFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/CameraLogos")
        guard FileManager.default.fileExists(atPath: CC.logoFolder!.appending(path: "sony.pdf").path) else {
            print("camera caption: FAILED no logos at \(CC.logoFolder!.path)"); exit(1)
        }
        let keep = args.firstIndex(of: "--keep").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        if args.contains("--self-test") {
            var caught = 0
            for rule in CC.Broken.allCases {
                CC.broken = rule
                var c = Checker(quiet: true)
                run(&c, keep: nil)
                if c.failed > 0 { caught += 1 } else { print("  NOT CAUGHT: \(rule.rawValue)") }
            }
            CC.broken = nil
            print("camera caption self-test: \(caught) of \(CC.Broken.allCases.count) broken rules caught")
            exit(caught == CC.Broken.allCases.count ? 0 : 1)
        }
        var c = Checker()
        let started = Date()
        run(&c, keep: keep)
        print("camera caption: \(c.passed) passed, \(c.failed) failed, \(cases.count) layouts stamped in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        exit(c.failed == 0 ? 0 : 1)
    }
}
