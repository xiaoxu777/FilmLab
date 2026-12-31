//  MacEdgeCropCheck.swift — 片边 with a 成片 crop: 冲洗, 二级调色 and their crop page against the exported file
//  (the owner, 2026-12-27: 「以导出为准，修」; `tools/edge_crop_check.sh`).
//
//      FilmLab --edge-crop-check <dir> --import <folder of two photographs> [--edge-crop-only <words of a case's name>|<…>]
//              [--edge-crop-long <px>] [--edge-crop-pictures] [--edge-crop-switch] [--edge-crop-record]
//
//  Edit's crop is a share of the finished picture, film and all; the pages before 个性化 show the photograph without its
//  film, and cut the same share out of that: another part of the photograph (`HeldEdgePlace`). So what is held here is what
//  is on the screen. Each page's picture is cut out of the window as it is drawn, and looked for in the file, patch by
//  patch: the same part of the photograph is every patch where it is in the file, to a pixel or two and the scan's own
//  tilt (the bare photograph has never shown that, `HeldEdgePlace`). The bar is the frame's tilt, not a number of this
//  check. The crop page likewise: its box, opened and closed, a box drawn and exported.
//
//  `--edge-crop-switch`: instead, the edge switched and other films taken after the crop was made (`MacEdgeSwitchCheck.swift`).
//
//  `--edge-crop-record`: instead, a line for each picture this must not change — 片边 off, 片边 with no 成片 crop, 个性化,
//  导出, a pair, the film's edge alone, and the files — with its hash, under seeds of its own, to be held against the same
//  lines of another build (`tools/edge_crop_check.sh --record`). Debug only.

#if DEBUG && targetEnvironment(macCatalyst)
import CoreImage
import CryptoKit
import ImageIO
import UIKit

@MainActor
enum MacEdgeCropCheck {
    static let tag = "edge-crop-check"

    static func startIfAsked(model: AppServices, arguments: [String] = CommandLine.arguments) {
        guard let i = MacCheckFolder.index(of: "--" + tag, in: arguments) else { return }
        let out = URL(fileURLWithPath: arguments[i + 1])
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            await MacMasksCheck.pause(1.5)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let failures = await run(model, out)
            if let data = try? JSONSerialization.data(withJSONObject: ["failures": failures], options: [.prettyPrinted]) {
                try? data.write(to: out.appending(path: "report.json"))
            }
            // Neither a pass nor a failure of the page can be told from a window the system was not drawing.
            if covered > 0 {
                print("\(tag): NOT RUN: the window was out of sight at \(covered) readings (\(failures.count) of the rows failed); run it again, one copy at a time")
            } else {
                print("\(tag): \(failures.isEmpty ? "PASS" : "FAIL (\(failures.count))")")
            }
            await model.macLibrary.host.shutdown()
            exit(covered > 0 ? 3 : failures.isEmpty ? 0 : 1)
        }
    }

    /// One framing: whose picture (0 and 1 the photographs, 2 a double of both), its film, its crops.
    private struct Case {
        var name: String
        var photo = 0
        var format = FilmEdgeFormat.f135
        /// Quarter turns of the film from the way it lies under such a picture.
        var across = false
        var crop = CropRect(x: 0.42, y: 0.30, width: 0.34, height: 0.50)
        var angle = 0.0
        var turns = 0
        var flip = false
        var photoCut: ((inout Geometry) -> Void)?
        /// The crop takes in some of the film: the page shows the photograph's part of the file.
        var film = false
        /// Also: the crop page from 二级调色, and a box drawn there.
        var pages = false
        /// How much of that box, from its left, is photograph the film does not have.
        var past = 0.0
    }

    private static let cases: [Case] = [
        // First, before its photographs are given edges of their own.
        Case(name: "a double", photo: 2, crop: CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.45)),
        Case(name: "135", pages: true),
        Case(name: "135 upright", photo: 1, crop: CropRect(x: 0.30, y: 0.22, width: 0.45, height: 0.40), pages: true),
        Case(name: "6x6", format: .f6x6, crop: CropRect(x: 0.2, y: 0.25, width: 0.5, height: 0.35), pages: true, past: (1.0 / 6 - 0.12) / 0.5),
        Case(name: "6x7", format: .f6x7, crop: CropRect(x: 0.35, y: 0.2, width: 0.4, height: 0.6)),
        Case(name: "half", format: .half, crop: CropRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)),
        Case(name: "xpan", format: .xpan, crop: CropRect(x: 0.3, y: 0.35, width: 0.4, height: 0.35)),
        Case(name: "645 across", photo: 1, format: .f645, across: true, crop: CropRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)),
        Case(name: "straightened", crop: CropRect(x: 0.34, y: 0.30, width: 0.36, height: 0.40), angle: 6),
        Case(name: "turned and flipped", crop: CropRect(x: 0.2, y: 0.25, width: 0.4, height: 0.45), turns: 1, flip: true, pages: true),
        Case(name: "the photo's own cut", crop: CropRect(x: 0.25, y: 0.25, width: 0.5, height: 0.45), photoCut: {
            $0.crop = CropRect(x: 0.3, y: 0.1, width: 0.6, height: 0.8); $0.angle = 4; $0.flipH = true
        }),
        Case(name: "the photo turned", format: .f6x7, crop: CropRect(x: 0.25, y: 0.3, width: 0.5, height: 0.35), photoCut: { $0.quarterTurns = 1 }),
        Case(name: "some of the film", crop: CropRect(x: 0, y: 0.05, width: 0.6, height: 0.6), film: true, pages: true),
    ]

    private static func run(_ m: AppServices, _ out: URL) async -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String, _ detail: String = "") {
            if !ok { failures.append(what) }
            print("\(tag): \(ok ? "ok" : "FAIL") \(what)\(detail.isEmpty ? "" : " (\(detail))")")
        }
        let a = CommandLine.arguments
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        let only = value("--edge-crop-only")?.split(separator: "|").map(String.init), long = value("--edge-crop-long").flatMap(Int.init) ?? 1200
        let pictures = a.contains("--edge-crop-pictures")
        func keep(_ image: CGImage?, _ name: String) {
            if pictures, let image { MacMasksCheck.write(image, out.appendingPathComponent(name.replacingOccurrences(of: " ", with: "-") + ".png")) }
        }
        _ = await MacMasksCheck.until(60, every: 200) { m.library.photographs(oldestFirst: true).count >= 2 }
        m.macLibrary.move.notNow()
        // A photograph lying down first, then one standing: the cases' own order, whatever the folder's.
        let photos = m.library.photographs(oldestFirst: true).sorted { wide($0) && !wide($1) }
        guard photos.count >= 2 else { return ["two photographs to open (\(photos.count))"] }
        var ids = [photos[0].id, photos[1].id]
        if only.map({ $0.contains { "a double".contains($0) } }) ?? true, let d = m.makeDouble(photos[0].id, photos[1].id) { ids.append(d) }

        if let n = value("--edge-crop-stale").flatMap(Int.init) { return await stale(m, ids[0], rounds: n, keep: keep) }
        if a.contains("--edge-crop-switch") { return await switched(m, ids, only: only, long: long, out, keep: keep) }
        if a.contains("--edge-crop-record") { return await record(m, ids, long: long, out, keep: keep) }
        for c in cases where only.map({ $0.contains { c.name.contains($0) } }) ?? true {
            print("\(tag): -- \(c.name)")
            guard c.photo < ids.count, let s = await MacMasksCheck.develop(m, ids[c.photo]), let frame = m.library.frame(ids[c.photo]) else {
                check(false, "\(c.name): the photograph opens"); continue
            }
            let id = frame.id
            s.change { e in
                e.geometry = .default
                c.photoCut?(&e.geometry)
                let g = e.geometry.outputSize(for: CGSize(width: frame.originalSize.width, height: frame.originalSize.height))
                e.filmEdge.take(format: c.format, stockID: e.params.filmStock)
                e.filmEdge.active = true
                e.filmEdge.turn = (c.format.defaultTurn(pictureAspect: g.width / g.height) + (c.across ? 1 : 0)) % 2
                e.printCrop = .default
                e.printCrop.crop = c.crop
                e.printCrop.angle = c.angle
                e.printCrop.quarterTurns = c.turns
                e.printCrop.flipH = c.flip
            }
            let stored = s.edit.printCrop
            await mode(m, s, .develop)
            guard let whole = await MacMaskToolsCheck.export(m, id, longEdge: long, to: out.appendingPathComponent("file.png")) else {
                check(false, "\(c.name): the file"); continue
            }
            guard let film = m.filmEdge(for: m.library.frame(id) ?? frame, edit: s.edit)?.geometry else { check(false, "\(c.name): the film's layout"); continue }
            // What of the file is photograph: all of it, or the gate's part of a crop that takes in some of the film.
            let file = c.film ? photograph(of: whole, film: film, crop: stored) : whole
            guard let file else { check(false, "\(c.name): the photograph's part of the file"); continue }
            keep(whole, "\(c.name)-file")
            let tilt = abs(film.pictureBox.tilt) * .pi / 180

            func holds(_ page: CGImage?, _ what: String) {
                guard let page else { return check(false, "\(c.name): \(what)", "no picture in the window") }
                keep(page, "\(c.name)-\(what)")
                let r = Match(page, in: file)
                let bar = tilt * r.halfDiagonal + 2
                check(r.found && r.worst <= bar && r.shape <= bar, "\(c.name): \(what) is the part of the photograph in the file", r.words + String(format: ", bar %.1f px", bar))
            }

            holds(canvasPicture(id), "冲洗")
            // The library's picture flies to where the page will have it (`FilmLabMotionFlight`).
            if let f = m.library.frame(id), s.heldPlace != nil {
                let lands = m.bareCanvasEdit(f, edit: s.edit), page = s.canvasEdit
                check(lands.printCrop == page.printCrop && lands.geometry == page.geometry, "\(c.name): the opening picture lands on the page's crop", "\(lands.printCrop.crop.rect)")
            }
            if c.pages {
                // The photograph before the film, held up against it: cut alike. Not against the file: a RAW's original is
                // the camera's own picture, its lens corrected the camera's way, up to 4 px of 720 off the develop's
                // all over (DSC05445). Against itself with no film edge, cut where 冲洗 has the crop, which the line
                // before has just held to the file.
                let page = s.canvasEdit, with = s.edit
                MacShellBar.shared.develop?.toggleOriginal()
                await settle(m, s)
                let original = canvasPicture(id)
                s.change { $0.filmEdge.active = false; $0.geometry = page.geometry; $0.printCrop = page.printCrop }
                await settle(m, s)
                let bare = canvasPicture(id)
                keep(original, "\(c.name)-original"); keep(bare, "\(c.name)-original-no-edge")
                let r = original.flatMap { a in bare.map { Match(a, in: $0) } }
                check(r.map { $0.found && $0.worst <= 1 && $0.shape <= 1 } ?? false, "\(c.name): the original on 冲洗 is cut where the develop is", r?.words ?? "no picture")
                s.change { $0 = with }
                MacShellBar.shared.develop?.toggleOriginal()
                await settle(m, s)
            }
            await openCrop(m, id)
            holds(cropPicture(id), "the crop page from 冲洗")
            await closeCrop(m, s, done: true)
            check(s.edit.printCrop == stored, "\(c.name): the crop page opened and closed changes nothing", "\(s.edit.printCrop.crop.rect)")
            await mode(m, s, .edit)
            holds(canvasPicture(id), "二级调色")
            if c.pages {
                await openCrop(m, id)
                holds(cropPicture(id), "the crop page from 二级调色")
                // A box drawn: what is in it is what is exported.
                NotificationCenter.default.post(name: MacDriver.cropBox, object: [0.12, 0.2, 0.5, 0.55])
                await MacMasksCheck.pause(0.8)
                // The box's left is past a square gate's side: that share of it is not on the film.
                let drawn = cropPicture(id).flatMap { p in
                    c.past == 0 ? p : p.cropping(to: CGRect(x: c.past * Double(p.width), y: 0, width: (1 - c.past) * Double(p.width), height: Double(p.height)).integral)
                }
                await closeCrop(m, s, done: true)
                let made = await MacMaskToolsCheck.export(m, id, longEdge: long, to: out.appendingPathComponent("file.png"))
                if let drawn, let made {
                    keep(drawn, "\(c.name)-drawn"); keep(made, "\(c.name)-drawn-file")
                    let r = Match(drawn, in: made), bar = tilt * r.halfDiagonal + 2
                    check(r.found && r.worst <= bar && r.shape <= bar, "\(c.name): the box drawn from 二级调色 is what is exported", r.words + String(format: ", bar %.1f px", bar))
                    let r2 = canvasPicture(id).map { Match($0, in: made) }
                    check(r2.map { $0.found && $0.worst <= bar && $0.shape <= bar } ?? false, "\(c.name): and what 二级调色 shows", r2?.words ?? "no picture")
                } else { check(false, "\(c.name): the box drawn from 二级调色 is what is exported", "no picture") }
                s.change { $0.printCrop = stored }
            }
            // 个性化 shows the film, and always agreed: the measure's own control, once. Its develop is what the strip cuts.
            if c.name == "135" || c.name == "6x6" {
                await mode(m, s, .personalize)
                if c.name == "135" {
                    let page = canvasPicture(id)
                    keep(page, "\(c.name)-个性化")
                    let r = page.map { Match($0, in: whole) }
                    check(r.map { $0.found && $0.worst <= 2 } ?? false, "\(c.name): 个性化 is the file", r?.words ?? "no picture")
                }
                // On another photograph's page: the frame is drawn from its kept develop, film and all.
                m.router.toLibrary()
                await settle(m, s)
                holds(await stripPicture(m, id), "the strip's picture")
            }
        }
        return failures
    }

    /// What has to stay as it was (`--edge-crop-record`): a hash a picture.
    private static func record(_ m: AppServices, _ ids: [UUID], long: Int, _ out: URL, keep: (CGImage?, String) -> Void) async -> [String] {
        var missing: [String] = []
        func note(_ image: CGImage?, _ name: String) {
            keep(image, name)
            guard let image, let px = MacMaskToolsCheck.pixels(image) else { missing.append(name); return }
            print("\(tag): record \(name) \(px.w)x\(px.h) \(hash(Data(px.px)))")
        }
        func file(_ id: UUID, _ name: String) async {
            let url = out.appendingPathComponent("record.png")
            note(await MacMaskToolsCheck.export(m, id, longEdge: long, to: url), name)
            if let d = try? Data(contentsOf: url) { print("\(tag): record \(name), its bytes \(d.count) \(hash(d))") }
        }
        let cut = CropRect(x: 0.42, y: 0.30, width: 0.34, height: 0.50)
        func edge(_ e: inout FrameEdit, _ format: FilmEdgeFormat, aspect: Double) {
            e.filmEdge.take(format: format, stockID: e.params.filmStock)
            e.filmEdge.active = true
            e.filmEdge.turn = format.defaultTurn(pictureAspect: aspect)
        }
        let states: [(String, (inout FrameEdit) -> Void)] = [
            ("no edge, a crop", { $0.printCrop.crop = cut }),
            ("no edge, a straightened crop", { $0.printCrop.crop = CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4); $0.printCrop.angle = 6 }),
            ("an edge, no crop", { edge(&$0, .f135, aspect: 1.5) }),
            ("6x6, the photo cut, no crop", { edge(&$0, .f6x6, aspect: 1.5); $0.geometry.crop = CropRect(x: 0.1, y: 0.1, width: 0.7, height: 0.8) }),
            ("an edge, turned only", { edge(&$0, .f6x7, aspect: 1.5); $0.printCrop.quarterTurns = 1 }),
            ("an edge and a crop", { edge(&$0, .f135, aspect: 1.5); $0.printCrop.crop = cut }),
            ("6x7 and a straightened crop", { edge(&$0, .f6x7, aspect: 1.5); $0.printCrop.crop = CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4); $0.printCrop.angle = -5 }),
            ("the edge alone and a crop", { $0.setAppliesFilm(false); $0.setFilmEdgeActive(true); $0.filmEdge.take(format: .f135, stockID: $0.params.filmStock); $0.filmEdge.turn = 0; $0.printCrop.crop = cut }),
        ]
        guard let s = await MacMasksCheck.develop(m, ids[0]) else { return ["the photograph opens"] }
        for (name, set) in states {
            s.change { e in
                e.geometry = .default; e.printCrop = .default; e.setAppliesFilm(true); e.filmEdge.active = false
                e.filmEdge.cameraSeed = 7; e.frameSeed = 99
                set(&e)
            }
            // The pages that show it as they did: all of them where there is no edge or no crop, else those with the edge.
            let bare = !(s.edit.appliesFilm && s.edit.filmEdge.active && HeldCuts.of(s.edit.printCrop))
            if bare {
                await mode(m, s, .develop); note(canvasPicture(ids[0]), "\(name): 冲洗")
                await mode(m, s, .edit); note(canvasPicture(ids[0]), "\(name): 二级调色")
                await openCrop(m, ids[0]); note(cropPicture(ids[0]), "\(name): the crop page"); await closeCrop(m, s, done: false)
            }
            await mode(m, s, .personalize); note(canvasPicture(ids[0]), "\(name): 个性化")
            await openCrop(m, ids[0]); note(cropPicture(ids[0]), "\(name): the crop page from 个性化"); await closeCrop(m, s, done: false)
            await mode(m, s, .export); note(canvasPicture(ids[0]), "\(name): 导出")
            await file(ids[0], "\(name): the file")
            await mode(m, s, .develop)
        }
        if let id = m.makePair(ids[0], ids[1]), let p = await MacMasksCheck.develop(m, id) {
            p.change { e in e.printCrop.crop = cut; e.filmEdge.cameraSeed = 7; e.frameSeed = 99 }
            await mode(m, p, .develop); note(canvasPicture(id), "a pair with a crop kept: 冲洗")
            await mode(m, p, .edit); note(canvasPicture(id), "a pair with a crop kept: 二级调色")
            await file(id, "a pair with a crop kept: the file")
        } else { missing.append("a pair") }
        return missing
    }

    /// A crop that leaves something out (`HeldEdgePlace.cuts`, spelled here so the record is made of builds without it).
    private enum HeldCuts { static func of(_ g: Geometry) -> Bool { !g.crop.isFull || g.angle != 0 } }

    static func hash(_ d: Data) -> String { SHA256.hash(data: d).prefix(8).map { String(format: "%02x", $0) }.joined() }

    static func wide(_ f: LibraryFrame) -> Bool { f.originalSize.width >= f.originalSize.height }

    // MARK: driving

    static func mode(_ m: AppServices, _ s: OpenFrameSession, _ w: WorkspaceMode) async {
        MainWindowLayout.chooseMode(w, rows: m.macLibrary.images, dev: MacShellBar.shared.develop, inDevelop: true, model: m)
        await settle(m, s)
    }

    static func settle(_ m: AppServices, _ s: OpenFrameSession) async {
        await MacMasksCheck.pause(0.8)
        if !(await MacMasksCheck.until(60, every: 100) { !s.isCatchingUp && m.scheduler.snapshots.isEmpty }) {
            print("\(tag): NOTE the page has not settled in 60 s: catching up \(s.isCatchingUp), \(m.scheduler.snapshots.count) waiting")
        }
        // The picture decoded and the canvas's own glide over.
        await MacMasksCheck.pause(1.2)
    }

    private static func openCrop(_ m: AppServices, _ id: UUID) async {
        CropStageProbe.now = nil
        m.router.show(.printCrop(id))
        _ = await MacMasksCheck.until(10) { CropStageProbe.now?.frame == id }
        await MacMasksCheck.pause(1)
    }

    private static func closeCrop(_ m: AppServices, _ s: OpenFrameSession, done: Bool) async {
        if done { m.router.inlineCrop?.finishes += 1 } else { m.router.inlineCrop = nil }
        _ = await MacMasksCheck.until(5) { m.router.inlineCrop == nil }
        await settle(m, s)
    }

    // MARK: what is drawn

    /// The page's picture, cut out of the window.
    static func canvasPicture(_ id: UUID) -> CGImage? {
        guard let p = DevelopCanvas.probe, p.frame == id else { return nil }
        return window(DevelopCanvas.probePlace.window(p.shown))
    }

    /// The crop page's box, cut out of the window.
    private static func cropPicture(_ id: UUID) -> CGImage? {
        guard let p = CropStageProbe.now, p.frame == id, p.target == .finished else { return nil }
        return window(CropStageProbe.place.window(p.box))
    }

    /// Readings taken while the system had the window out of sight. What is drawn of it then can be what it last showed, not
    /// what the page has (`MacEdgeStaleCheck`).
    static var covered = 0
    static func native() -> NSObject? {
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject] else { return nil }
        return windows.first { ($0.value(forKey: "isVisible") as? Bool) == true && (($0.value(forKey: "frame") as? NSValue)?.cgRectValue.height ?? 0) > 200 }
    }
    static func seen(_ w: NSObject?) -> Bool { ((w?.value(forKey: "occlusionState") as? NSNumber)?.intValue ?? 0) & 2 != 0 }

    static func window(_ r: CGRect) -> CGImage? {
        if !seen(native()) { covered += 1 }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden && $0.bounds.width > 0 }
        guard let w = windows.first(where: \.isKeyWindow) ?? windows.first, r.width > 8, r.height > 8 else { return nil }
        w.setNeedsLayout(); w.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        // The window whole, as `MacWindowCapture` draws it.
        let whole = UIGraphicsImageRenderer(bounds: w.bounds, format: format).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
        // The rectangle alone, to the fraction of a point: a whole pixel's rounding would be read as a shift.
        return UIGraphicsImageRenderer(size: r.size, format: format).image { _ in whole.draw(at: CGPoint(x: -r.minX, y: -r.minY)) }.cgImage
    }

    /// The film strip's picture of a frame, its film taken off and Edit's crop made (`Layer2Copies.stripThumbnail`), by the
    /// numbers `FrameThumbnail` draws it with.
    private static func stripPicture(_ m: AppServices, _ id: UUID) async -> CGImage? {
        _ = await MacMasksCheck.until(20, every: 200) { m.library.frame(id).flatMap { Layer2Copies.shared.stripThumbnail($0, model: m) } != nil }
        guard let f = m.library.frame(id), let source = Layer2Copies.shared.stripThumbnail(f, model: m),
              let cg = await ThumbnailStore.shared.image(source.picture, maxPixel: 1600)?.cgImage else { return nil }
        let photo = HostCut.image(CIImage(cgImage: cg), by: source.geometry)
        let cut = HostCut.image(photo, by: source.printCrop.onFinished(photo.extent.size))
        return CIContext().createCGImage(cut, from: cut.extent)
    }

    /// The gate's part of a level crop's file.
    static func photograph(of file: CGImage, film g: FilmGeometry, crop: Geometry) -> CGImage? {
        let b = g.pictureBox.box, w = g.canvasMM.width, h = g.canvasMM.height
        let points = [CGPoint(x: b.minX / w, y: b.minY / h), CGPoint(x: b.maxX / w, y: b.maxY / h)].map { crop.outputPoint(forSource: $0, imageSize: g.canvasMM) }
        let r = CGRect(x: min(points[0].x, points[1].x), y: min(points[0].y, points[1].y), width: abs(points[0].x - points[1].x), height: abs(points[0].y - points[1].y))
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return file.cropping(to: CGRect(x: r.minX * CGFloat(file.width), y: r.minY * CGFloat(file.height),
                                        width: r.width * CGFloat(file.width), height: r.height * CGFloat(file.height)).integral)
    }

    /// Where each patch of the file is in the page's picture, both laid at the page's size.
    struct Match {
        /// Whether the two are of one place at all: most patches with something in them were found near where they are.
        let found: Bool
        /// The furthest one lies from its own place, in the pixels of a picture `long` across.
        let worst: Double
        /// How far the pictures' shapes are apart, in the same pixels.
        let shape: Double
        let halfDiagonal: Double
        let words: String
        static let long = 720

        init(_ page: CGImage, in file: CGImage) {
            let k = Double(Self.long) / Double(max(page.width, page.height))
            let w = max(Int((Double(page.width) * k).rounded()), 1), h = max(Int((Double(page.height) * k).rounded()), 1)
            halfDiagonal = hypot(Double(w), Double(h)) / 2
            let asPage = Double(page.width) / Double(page.height), asFile = Double(file.width) / Double(file.height)
            shape = Double(min(w, h)) * abs(asPage / asFile - 1) / 2
            guard let p = Self.grey(page, w, h), let f = Self.grey(file, w, h) else {
                found = false; worst = .infinity; words = "no pixels"; return
            }
            let half = max(min(w, h) / 9, 24), reach = 14
            var worst = 0.0, with = 0, hits = 0
            for gy in 0..<4 {
                for gx in 0..<4 {
                    let cx = half + reach + (w - 2 * (half + reach)) * gx / 3, cy = half + reach + (h - 2 * (half + reach)) * gy / 3
                    guard cx - half - reach >= 0, cy - half - reach >= 0, cx + half + reach < w, cy + half + reach < h else { continue }
                    guard let m = Self.place(p, f, w, cx, cy, half, reach) else { continue }
                    with += 1
                    if m.like > 0.7 { hits += 1; worst = max(worst, m.off) }
                }
            }
            found = with >= 3 && hits * 4 >= with * 3
            self.worst = worst
            words = String(format: "%d of %d patches found, the furthest %.1f px off, shapes %.3f and %.3f, read at %dx%d", hits, with, worst, asPage, asFile, w, h)
        }

        /// A picture's light at a size, a little softened: the page's grain is a preview's, the file's its own.
        private static func grey(_ image: CGImage, _ w: Int, _ h: Int) -> [Float]? {
            guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpace(name: CGColorSpace.linearGray)!,
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let d = c.data else { return nil }
            let raw = (0..<w * h).map { sqrt(Float(d.load(fromByteOffset: $0, as: UInt8.self))) }
            var out = raw
            for y in 1..<max(h - 1, 2) where y < h - 1 {
                for x in 1..<max(w - 1, 2) where x < w - 1 {
                    var t: Float = 0
                    for dy in -1...1 { for dx in -1...1 { t += raw[(y + dy) * w + x + dx] } }
                    out[y * w + x] = t / 9
                }
            }
            return out
        }

        /// How much of a patch's detail lies across its main direction (the structure tensor's weak over its strong): 0.022
        /// for a bar alone, 0.054 and up for every other patch of the pictures this was made on.
        private static func detail(_ a: [Float], _ w: Int, _ cx: Int, _ cy: Int, _ half: Int) -> Double {
            var xx = 0.0, yy = 0.0, xy = 0.0
            for y in cy - half...cy + half {
                for x in cx - half...cx + half {
                    let k = y * w + x, gx = Double(a[k + 1] - a[k - 1]), gy = Double(a[k + w] - a[k - w])
                    xx += gx * gx; yy += gy * gy; xy += gx * gy
                }
            }
            let mean = (xx + yy) / 2, apart = hypot((xx - yy) / 2, xy)
            return mean + apart > 0 ? (mean - apart) / (mean + apart) : 0
        }

        /// The offset at which the file's patch is most like the page's, and how like (a correlation). Nil for a patch with
        /// nothing in it to place it by: flat, or a straight bar alone, which is as like itself anywhere along it (DSC05445's
        /// picture rail read 11 px off beside eight patches at 0 to 2). Asked of the file's patch only, never of the page's.
        private static func place(_ p: [Float], _ f: [Float], _ w: Int, _ cx: Int, _ cy: Int, _ half: Int, _ reach: Int) -> (off: Double, like: Double)? {
            func stats(_ a: [Float], _ x: Int, _ y: Int) -> (mean: Float, dev: Float) {
                var t: Float = 0, q: Float = 0, n: Float = 0
                for j in stride(from: -half, through: half, by: 2) { for i in stride(from: -half, through: half, by: 2) { let v = a[(y + j) * w + x + i]; t += v; q += v * v; n += 1 } }
                let mean = t / n
                return (mean, sqrt(max(q / n - mean * mean, 0)))
            }
            let s = stats(f, cx, cy)
            guard s.dev > 0.35, detail(f, w, cx, cy, half) > 0.04 else { return nil }
            func like(_ dx: Int, _ dy: Int) -> Double {
                let o = stats(p, cx + dx, cy + dy)
                guard o.dev > 0.05 else { return 0 }
                var t: Float = 0, n: Float = 0
                for j in stride(from: -half, through: half, by: 2) {
                    for i in stride(from: -half, through: half, by: 2) { t += (f[(cy + j) * w + cx + i] - s.mean) * (p[(cy + dy + j) * w + cx + dx + i] - o.mean); n += 1 }
                }
                return Double(t / n / (s.dev * o.dev))
            }
            var best = (like: -1.0, dx: 0, dy: 0)
            for dy in -reach...reach { for dx in -reach...reach { let v = like(dx, dy); if v > best.like { best = (v, dx, dy) } } }
            return (hypot(Double(best.dx), Double(best.dy)), best.like)
        }
    }
}
#endif
