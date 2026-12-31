//  FilmLabCreditMarkCheck.swift — a debug build's proof that 导出's FilmLab 水印 is the same on the page and in the file,
//  and that its code scans from the file (driven by `tools/credit_mark_check.sh`).
//
//      CFFIXED_USER_HOME=<scratch>/home FilmLab -filmlab.welcomed YES --no-home --credit-mark-check <dir>
//          --export-check-pictures <raw> [--export-check-exit] [--capture-window <dir>/captures]
//
//  The picture (copied into `<dir>/work/Card`, never moved) is linked as a folder and made a frame, opened on 导出 and
//  exported through the app's own batch (`MacExportRun` → `ExportService` → `ExportEncodingWork`) in four cases, and four more with 相机信息 (一行, 居中, 画廊标签, 照片上):
//
//  - **A on the photograph, no film edge, a 1080 px file**: the module's floor;
//  - **A on a 6 % white border, a 2048 px long edge**: the bottom edge widened for it, the sheet fitted down;
//  - **B on a 6 % white border, a 6×9 film edge, the full-size file in Display P3**: the sheet at its own pixels;
//  - **纯图标 on a 4 % black border, turned to portrait, a 135 film edge, a 1920 px short edge**: white ink on black.
//
//  For each: the window on 导出 (`--capture-window`), the file read back, Vision's QR code in it (`VNDetectBarcodesRequest`)
//  saying `ExportCreditMark.address`, and found inside the mark the page draws — the page's place
//  (`FilmLabCreditMarkSettings.overlay`, what `DevelopCanvas` and 预览效果 draw from) moved onto the file by the picture's
//  place on its sheet (`ExportService.prepared`); on the paper, the band under the picture is paper (the sheet is the
//  right way up). `<dir>/report.json`, the files and a crop of each file's corner are left for a look. Not in a release
//  build.

#if targetEnvironment(macCatalyst) && DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers
import Vision

@MainActor
enum FilmLabCreditMarkCheck {
    static func startIfAsked(model: AppServices, arguments: [String] = CommandLine.arguments) {
        guard let i = MacCheckFolder.index(of: "--credit-mark-check", in: arguments) else { return }
        let out = URL(fileURLWithPath: arguments[i + 1])
        var pictures: [URL] = []
        if let p = arguments.firstIndex(of: "--export-check-pictures") {
            pictures = arguments[(p + 1)...].prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
        }
        let exits = arguments.contains("--export-check-exit")
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            let report = await run(model, out: out, picture: pictures.first)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: out.appending(path: "report.json"))
            }
            let failures = (report["failures"] as? [String]) ?? ["no report"]
            print("credit-mark-check: \(failures.isEmpty ? "PASS" : "FAIL (\(failures.count))") — \(out.appending(path: "report.json").path)")
            if exits {
                await model.macLibrary.host.shutdown()
                exit(failures.isEmpty ? 0 : 1)
            }
        }
    }

    private static func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private static func batch(_ model: AppServices, _ id: LibraryFrame.ID, _ recipe: ExportRecipe, into folder: URL) async -> URL? {
        let run = MacExportRun.shared
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = await until(30) { !run.isRunning && !model.exporter.isExporting }
        run.reset()
        try? await Task.sleep(for: .milliseconds(300))
        guard run.start([id], recipe: recipe, folder: folder, exporter: model.exporter) else { return nil }
        _ = await until(900) { !run.isRunning }
        return run.lines.compactMap { l -> URL? in if case .saved(let u) = l.state { u } else { nil } }.first
    }

    /// The file scaled to `long` on its long side and re-encoded as a JPEG at 0.70, as WeChat Moments does.
    private static func wechat(_ image: CGImage, long: Int) -> CGImage? {
        let k = min(1, Double(long) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * k).rounded())), h = max(1, Int((Double(image.height) * k).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSMutableData()
        guard let small = c.makeImage(),
              let dst = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, small, [kCGImageDestinationLossyCompressionQuality: 0.70] as CFDictionary)
        CGImageDestinationFinalize(dst)
        return CGImageSourceCreateWithData(data, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    private static func codes(in image: CGImage?) -> [String] {
        guard let image else { return [] }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    private static func codes(in url: URL) -> [VNBarcodeObservation] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(url: url, options: [:]).perform([request])
        return request.results ?? []
    }

    private static func meanLight(_ image: CGImage) -> CGFloat? {
        var px = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (CGFloat(px[0]) + CGFloat(px[1]) + CGFloat(px[2])) / 3
    }

    private static func png(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    struct Case {
        var name: String
        var style: ExportCreditMark.Style
        var edge: FilmEdgeFormat?
        var turns = 0
        var border: ExportRecipe.FrameBorder? = nil
        var placement: ExportCreditMark.Placement = .photo
        var recipe: ExportRecipe
        /// 相机信息 beside the mark (2026-12-21); nil: off.
        var caption: ExportCameraCaption.Layout? = nil
    }

    static func run(_ model: AppServices, out: URL, picture: URL?) async -> [String: Any] {
        let fm = FileManager.default
        var failures: [String] = [], facts: [String: Any] = [:]
        func check(_ ok: Bool, _ what: String) {
            print("credit-mark-check: \(ok ? "ok  " : "FAIL") \(what)")
            if !ok { failures.append(what) }
        }
        guard let picture else { return ["failures": ["no picture (--export-check-pictures)"]] }
        let work = out.appending(path: "work"), card = work.appending(path: "Card"), files = out.appending(path: "files")
        for d in [work, files] { try? fm.removeItem(at: d) }
        try? fm.createDirectory(at: card, withIntermediateDirectories: true)
        try? fm.createDirectory(at: files, withIntermediateDirectories: true)
        try? fm.copyItem(at: picture, to: card.appending(path: picture.lastPathComponent))
        check(model.exporter.wroteFiles, "the engine writes files (a real engine)")

        let store = model.macLibrary
        await store.start()
        do { _ = try await store.open(card) } catch { check(false, "the folder links: \(error.localizedDescription)") }
        await store.loadAll()
        guard let row = store.images.first(where: { $0.fileName == picture.lastPathComponent }),
              let id = (try? await store.frames(for: [row.id], focus: nil).frames)?[row.id] else {
            return ["failures": failures + ["the picture is a frame"]]
        }
        guard let s = await MacMasksCheck.develop(model, id) else { return ["failures": failures + ["Develop opens the frame"]] }

        func recipe(_ size: ExportRecipe.Size, _ colour: ExportRecipe.Colour, _ quality: Int) -> ExportRecipe {
            var r = ExportRecipe(format: .jpeg, size: size, colour: colour, destination: .files)
            r.quality = quality
            return r
        }
        let white6 = ExportRecipe.FrameBorder(enabled: true, percent: 6, colour: .white)
        let cases = [
            Case(name: "A-photo-1080", style: .signature, edge: nil, recipe: recipe(.longEdge(1080), .sRGB, 90)),
            Case(name: "A-border-white-2048", style: .signature, edge: nil, border: white6, placement: .border,
                 recipe: recipe(.longEdge(2048), .sRGB, 90)),
            Case(name: "B-border-6x9-full", style: .edgePrint, edge: .f6x9, border: white6, placement: .border,
                 recipe: recipe(.full, .displayP3, 95)),
            Case(name: "icon-border-black-135-portrait-1920", style: .icon, edge: .f135, turns: 1,
                 border: ExportRecipe.FrameBorder(enabled: true, percent: 4, colour: .black), placement: .border,
                 recipe: recipe(.shortEdge(1920), .sRGB, 90)),
            // 相机信息: 一行 with the code bare at its right; 居中 and 画廊标签 beside the mark (one on black paper); 照片上.
            Case(name: "caption-bar-border-white-2048", style: .signature, edge: nil, border: white6, placement: .border,
                 recipe: recipe(.longEdge(2048), .sRGB, 90), caption: .bar),
            Case(name: "caption-centred-border-white-2048", style: .signature, edge: nil, border: white6, placement: .border,
                 recipe: recipe(.longEdge(2048), .sRGB, 90), caption: .label),
            Case(name: "caption-gallery-border-black-2048", style: .icon, edge: nil,
                 border: ExportRecipe.FrameBorder(enabled: true, percent: 6, colour: .black), placement: .border,
                 recipe: recipe(.longEdge(2048), .sRGB, 90), caption: .gallery),
            Case(name: "caption-photo-1080", style: .icon, edge: nil, recipe: recipe(.longEdge(1080), .sRGB, 90), caption: .photo),
        ]
        let borders = FilmLabFrameBorderSettings.shared, credit = FilmLabCreditMarkSettings.shared
        let keptBorder = borders.choice, keptCredit = (credit.enabled, credit.style, credit.placement)
        let captions = FilmLabCameraCaptionSettings.shared
        let keptCaption = (captions.enabled, captions.layout, captions.items)
        defer {
            borders.choice = keptBorder; credit.enabled = keptCredit.0; credit.style = keptCredit.1; credit.placement = keptCredit.2
            captions.enabled = keptCaption.0; captions.layout = keptCaption.1; captions.items = keptCaption.2
        }

        var stamp = s.developed?.stamp
        var made: [[String: Any]] = []
        for k in cases {
            var c: [String: Any] = ["case": k.name, "style": k.style.rawValue, "placement": k.placement.rawValue]
            let before = s.edit
            s.change { e in
                e.geometry.quarterTurns = k.turns
                if let format = k.edge {
                    e.filmEdge.active = true
                    e.filmEdge.take(format: format, stockID: e.params.filmStock)
                    e.filmEdge.mode = .strip
                    e.filmEdge.cameraSeed = 31
                } else {
                    e.filmEdge.active = false
                }
            }
            borders.choice = k.border ?? ExportRecipe.FrameBorder(enabled: false)
            credit.enabled = true
            credit.style = k.style
            credit.placement = k.placement
            captions.enabled = k.caption != nil
            captions.layout = k.caption ?? .bar
            captions.items = ExportCameraCaption.Items(camera: true, lens: k.caption == .gallery, exposure: true, film: true, date: k.caption == .gallery)
            FilmLabLeakCheck.show(s, .export)
            // A new develop is waited for only where the edit moved: the cases that differ in the border, the mark or the
            // caption alone develop nothing, and waiting for a new stamp there ran out its 90 s each time.
            _ = await FilmLabLeakCheck.settled(s, model, from: s.edit == before ? nil : stamp, edged: k.edge != nil)
            stamp = s.developed?.stamp
            await MacMasksCheck.capture("credit-\(k.name)-export")

            // The page's plate: what 导出's canvas draws, from the file's own pixels.
            guard let frame = model.library.frame(id) else { check(false, "\(k.name): the frame is there"); continue }
            let page = credit.overlay(frame, edit: s.shownEdit, recipe: k.recipe, platformPad: nil, model: model)
            let pagePlaced = page.flatMap { p in
                p.mark.flatMap {
                    ExportCreditMark.place($0, picture: CGRect(origin: .zero, size: p.pixels), band: p.band,
                                           tone: p.band != nil ? p.paper : nil, fileLong: p.fileLong)
                }
            }
            check(page != nil && pagePlaced != nil, "\(k.name): 导出 draws the mark")
            check(pagePlaced?.onBand == (k.placement == .border), "\(k.name): the page puts it on the \(k.placement.rawValue)")
            // 相机信息 as the page lays it out with the mark (`FilmLabCreditMarkOverlay`).
            let pageLaid = page.map { p in
                ExportCameraCaption.arrange(mark: p.mark, caption: p.caption, picture: CGRect(origin: .zero, size: p.pixels), band: p.band,
                                            fileLong: p.fileLong,
                                            markTone: p.band != nil && p.mark?.placement == .border ? p.paper : nil,
                                            captionTone: p.band != nil && p.caption?.layout.onPaper == true ? p.paper : nil)
            }
            let pageCaption = pageLaid?.caption
            if let layout = k.caption {
                c["caption"] = page?.caption.map { [$0.brand, $0.model, $0.lens, $0.exposure, $0.film, $0.date].map { $0 ?? "-" } } ?? []
                check(page?.caption?.exposure != nil && page?.caption?.model != nil,
                      "\(k.name): the RAW's EXIF gives the camera and its settings (\(String(describing: c["caption"])))")
                check(page?.caption?.film != nil, "\(k.name): the film is named")
                check(pageCaption?.plan.layout == layout, "\(k.name): the page lays the caption out as \(layout.rawValue)")
                // The brand as its own logo (the owner, 2026-12-21: "要用官方 logo 图"): the app finds its bundle's.
                let brand = page?.caption?.brand
                let want = ExportCameraCaption.logoKeys[brand ?? ""]
                c["logos"] = pageCaption?.plan.logos.map(\.key) ?? []
                check(want == nil || pageCaption?.plan.logos.map(\.key) == [want!],
                      "\(k.name): the page draws \(brand ?? "-")'s logo (\(String(describing: c["logos"])))")
            }
            let planned = model.exporter.prepared(frame, borders.capture(k.recipe))
            let pictureOnFile = planned.borderLayout?.pictureOutput
                ?? CGRect(x: 0, y: 0, width: planned.output.width, height: planned.output.height)

            guard let file = await batch(model, id, k.recipe, into: files.appending(path: k.name)),
                  let src = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                check(false, "\(k.name): exported"); continue
            }
            let kept = out.appending(path: "\(k.name).jpg")
            try? fm.removeItem(at: kept); try? fm.copyItem(at: file, to: kept)
            c["file"] = ["path": kept.path, "size": [image.width, image.height]]
            check(image.width == planned.output.width && image.height == planned.output.height,
                  "\(k.name): the file is \(image.width) x \(image.height), as planned (\(planned.output.width) x \(planned.output.height))")
            if let page {
                check(abs(page.pixels.width - pictureOnFile.width) < 1.5 && abs(page.pixels.height - pictureOnFile.height) < 1.5,
                      "\(k.name): the page plans the file's picture, \(Int(page.pixels.width)) x \(Int(page.pixels.height)) (file \(Int(pictureOnFile.width)) x \(Int(pictureOnFile.height)))")
            }
            let found = codes(in: file)
            let said = found.compactMap(\.payloadStringValue)
            c["vision"] = said
            check(said == [ExportCreditMark.address], "\(k.name): Vision reads \(said) from the file")
            // As WeChat Moments hands it on: 1080 px on the long side, JPEG 0.70.
            let moments = Self.wechat(image, long: 1080)
            let afterMoments = Self.codes(in: moments)
            c["wechat1080"] = afterMoments
            check(afterMoments == [ExportCreditMark.address], "\(k.name): after WeChat's 1080 px re-encode, Vision reads \(afterMoments)")
            if let p = pagePlaced {
                let px = Double(p.plan.module) * min(1, ExportCreditMetrics.wechatLongSide / Double(max(image.width, image.height)))
                c["modulePxAfterWeChat"] = px
                let want = ExportCreditMetrics.wechatModule
                check(px >= want - 1e-9, "\(k.name): \(String(format: "%.2f", px)) px a module after WeChat (\(want) wanted)")
            }
            if let pagePlaced, let o = found.first {
                let plate = pagePlaced.rect.offsetBy(dx: pictureOnFile.minX.rounded(.down), dy: pictureOnFile.minY.rounded(.down))
                c["tone"] = pagePlaced.plan.tone.rawValue
                let bb = o.boundingBox
                let seen = CGRect(x: bb.minX * CGFloat(image.width), y: (1 - bb.maxY) * CGFloat(image.height),
                                  width: bb.width * CGFloat(image.width), height: bb.height * CGFloat(image.height))
                c["plate"] = [plate.minX, plate.minY, plate.width, plate.height].map { Double($0) }
                c["code"] = [seen.minX, seen.minY, seen.width, seen.height].map { Double($0) }
                c["module"] = pagePlaced.plan.module
                c["drawn"] = pagePlaced.plan.style.rawValue
                check(plate.insetBy(dx: -3, dy: -3).contains(seen), "\(k.name): the file's code \(seen.integral) is in the page's plate \(plate)")
                let box = pagePlaced.box.offsetBy(dx: pictureOnFile.minX, dy: pictureOnFile.minY)
                check(box.insetBy(dx: -1, dy: -1).contains(plate), "\(k.name): the mark is inside \(pagePlaced.onBand ? "the band" : "the photograph's box") \(box.integral)")
                if pagePlaced.onBand, let layout = planned.borderLayout {
                    // The sheet is the right way up: the band just under the picture's foot is paper of the border's
                    // colour (above any words: 一行 has the brand's logo at the band's left middle; clear of the JPEG's
                    // ringing at the picture's edge). Upside down, the photograph would be there.
                    let paper: CGFloat = k.border?.colour == .black ? 0 : 255
                    let probe = CGRect(x: pictureOnFile.minX + 4, y: box.minY + 10, width: 4, height: 4)
                    if let crop = image.cropping(to: probe), let l = Self.meanLight(crop) {
                        check(abs(l - paper) < 12, "\(k.name): the band under the picture is paper (\(Int(l)) of \(Int(paper)))")
                    }
                    c["footer"] = layout.footer
                }
                // The corner, for a look: three plates' worth round it.
                let around = CGRect(x: plate.maxX - plate.width * 3, y: plate.maxY - plate.height * 3, width: plate.width * 3.4, height: plate.height * 3.4)
                    .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
                if let corner = image.cropping(to: around) { png(corner, to: out.appending(path: "\(k.name)-corner.png")) }
            }
            // 相机信息 in the file: ink where the page draws the words (the page's plan, moved to the picture's place).
            if k.caption != nil, let pc = pageCaption {
                let r = pc.rect.offsetBy(dx: pictureOnFile.minX.rounded(), dy: pictureOnFile.minY.rounded()).integral
                    .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                var inked = 0
                if let crop = image.cropping(to: r), let space = CGColorSpace(name: CGColorSpace.sRGB),
                   let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
                                       space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = ctx.data {
                    ctx.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
                    let px = data.bindMemory(to: UInt8.self, capacity: crop.width * crop.height * 4)
                    for i in 0..<(crop.width * crop.height) {
                        let l = (Int(px[i * 4]) + Int(px[i * 4 + 1]) + Int(px[i * 4 + 2])) / 3
                        if pc.plan.tone == .dark ? l < 190 : l > (pc.onBand ? 70 : 215) { inked += 1 }
                    }
                }
                c["captionRect"] = [r.minX, r.minY, r.width, r.height].map { Double($0) }
                c["captionInk"] = inked
                check(inked > 40, "\(k.name): the file carries the caption's ink where the page draws it (\(inked) px in \(r))")
                if let mark = pageLaid?.mark {
                    let m = mark.rect.offsetBy(dx: pictureOnFile.minX.rounded(.down), dy: pictureOnFile.minY.rounded(.down))
                    check(!m.intersects(r), "\(k.name): the caption is clear of the mark")
                }
                let around = r.insetBy(dx: -r.height, dy: -r.height).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
                if let crop = image.cropping(to: around) { png(crop, to: out.appending(path: "\(k.name)-caption.png")) }
            }
            made.append(c)
        }
        facts["cases"] = made
        facts["address"] = ExportCreditMark.address
        return ["failures": failures, "facts": facts]
    }
}
#endif
