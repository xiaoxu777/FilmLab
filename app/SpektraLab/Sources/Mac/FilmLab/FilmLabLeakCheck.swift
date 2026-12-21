//  FilmLabLeakCheck.swift — a debug build's proof that 漏光 is one leak on every surface that shows the frame (trap 33),
//  in the running app (driven by `tools/leak_check.sh`).
//
//      CFFIXED_USER_HOME=<scratch>/home SpektraLab --leak-check <dir> --export-check-pictures <raw> [--export-check-exit]
//
//  The owner, 2026-12-20: "现在导出的时候莫名其妙有这个红色的东西，我前面加了漏光，但是到导出页就不同了" — a Sony ARW with a
//  6×9 film edge and a leak: 冲洗 showed one leak, 个性化, 导出 and the file a round pink one. 冲洗 develops the edit with
//  个性化's film edge held back (`FrameEdit.withoutPersonalize`), and until 2.8.2 the held-back edge read as no edge, so
//  冲洗's leak was laid on a 135 body (`FrameEdit.leakCamera`): another place, another size, and under 自动 another kind.
//
//  The picture (copied into `<dir>/work/Card`, never moved) is linked as a folder and made a frame, with a 6×9 film edge
//  (整条胶片) and a leak, on a body and frame seed of the check's own. For each leak (光斑, 光带, 自动) the frame is shown
//  on the page's own four surfaces, switched as the bar switches them (`MacDevelopBar.chooseSurface`):
//
//  - **冲洗** (Film & Paper): the page's develop, the film edge held back — the bare picture;
//  - **个性化** and **导出's preview** (the Format step's two pages): the page's develop with the film edge — the film's
//    canvas, of which the picture is the gate (`FilmGeometry.pictureBox`); the preview draws this develop
//    (`FilmLabPurposeLook`), so it is read from the session on that page;
//  - **the file**: the frame exported through the app's own batch (`MacExportRun` → `ExportService`), its gate read back
//    as a reader reads it (ImageIO).
//
//  Each is read inside the picture (the middle 92 %: off the gate's soft edge), drawn into sRGB at 240 × 160, and held
//  against 个性化: the 99th percentile of the larger channel's difference within `bar` levels (`fileBar` for the file,
//  a JPEG through the export's own transform). 冲洗 is two canvases away — the bare picture against the gate, read
//  through the film's scan registration — so there the leak's light is compared: each surface with the leak less the
//  same surface without it. The leak must also be there to be compared: 个性化 against it off differs by more than
//  `seen` (a check that cannot fail is not one). Measured on the a7R V's DSC05445 at 6×9: before the fix 冲洗's
//  pictures against 个性化's p99 132–177; after it the light they add agrees (`report.json`).
//
//  `<dir>/report.json`, the samples (`<dir>/samples/*.png`) and, with `--capture-window`, the window at each surface
//  are left for a look. Not in a release build.

#if targetEnvironment(macCatalyst) && DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

@MainActor
enum FilmLabLeakCheck {
    /// The 99th percentile's bar, in 8-bit levels, for a surface against 个性化: the page's own develop on each.
    static let bar = 8
    /// …and for the file, which is the full render through the export's own output transform, written as JPEG at 95
    /// (measured 8 on the a7R V's DSC05445 at 2,400 px, against 132–177 for 冲洗 before the fix).
    static let fileBar = 14
    /// What the leak must change on 个性化, at that percentile, to be a leak worth comparing.
    static let seen = 25
    static let w = 240, h = 160

    static func startIfAsked(model: AppServices, arguments: [String] = CommandLine.arguments) {
        guard let i = MacCheckFolder.index(of: "--leak-check", in: arguments) else { return }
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
            print("leak-check: \(failures.isEmpty ? "PASS" : "FAIL (\(failures.count))") — \(out.appending(path: "report.json").path)")
            if exits {
                await model.macLibrary.host.shutdown()
                exit(failures.isEmpty ? 0 : 1)
            }
        }
    }

    // MARK: the page's surfaces

    enum Surface: String, CaseIterable { case develop = "冲洗", personalize = "个性化", export = "导出" }

    /// The page on a surface, as its bar's 冲洗 / 个性化 / 导出 put it there (`PadDevelopPage`'s `chooseSurface`).
    static func show(_ s: OpenFrameSession, _ surface: Surface) {
        s.show(.develop)
        switch surface {
        case .develop:
            if s.pageNavigation.step != .filmAndPaper { s.pageNavigation.select(DevelopStep.filmAndPaper) }
        case .personalize, .export:
            FilmLabFinish.shared.page = surface == .export ? .export : .personalize
            if s.pageNavigation.step != .format { s.pageNavigation.select(DevelopStep.format) }
        }
        s.pageNavigation.panelFolded = false
    }

    private static func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    /// The page's develop once it is of the edit as this page shows it (`shownEdit`) and nothing is owed.
    static func settled(_ s: OpenFrameSession, _ m: AppServices, from stamp: String?, edged: Bool) async -> CGImage? {
        _ = await until(20) { s.showsFilmEdge == edged }
        _ = await until(90) { s.developed != nil && s.developed?.stamp != stamp && !s.isCatchingUp }
        await MacMasksCheck.settle(m)
        _ = await until(30) { !s.isCatchingUp }
        return s.developedCGImage
    }

    // MARK: reading

    /// A unit rect (top-left origin) of an image, drawn into sRGB at w × h: RGB bytes.
    static func sample(_ image: CGImage, _ unit: CGRect) -> [UInt8]? {
        let r = CGRect(x: unit.minX * CGFloat(image.width), y: unit.minY * CGFloat(image.height),
                       width: unit.width * CGFloat(image.width), height: unit.height * CGFloat(image.height)).integral
        guard let cut = image.cropping(to: r) else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? buf : nil
    }

    /// The 99th percentile and the mean of the larger channel's difference, in levels.
    static func differ(_ a: [UInt8], _ b: [UInt8]) -> (p99: Int, mean: Double) { differ(a.map(Int.init), b.map(Int.init)) }
    static func differ(_ a: [Int], _ b: [Int]) -> (p99: Int, mean: Double) {
        var d: [Int] = []
        d.reserveCapacity(w * h)
        for i in stride(from: 0, to: min(a.count, b.count), by: 4) {
            d.append(max(abs(a[i] - b[i]), abs(a[i + 1] - b[i + 1]), abs(a[i + 2] - b[i + 2])))
        }
        guard !d.isEmpty else { return (255, 255) }
        let sorted = d.sorted()
        return (sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], Double(d.reduce(0, +)) / Double(d.count))
    }

    /// What a leak adds to a surface: its picture with the leak, less the same surface's without it, in levels.
    static func added(_ on: [UInt8], _ off: [UInt8]) -> [Int] { zip(on, off).map { Int($0) - Int($1) } }

    static func png(_ px: [UInt8], to url: URL) {
        var copy = px
        copy.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let image = ctx.makeImage(),
                  let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dest, image, nil)
            CGImageDestinationFinalize(dest)
        }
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

    // MARK: the run

    /// 个性化's reminder (the owner, 2026-12-20: 「因为更换大画幅而改变光晕，我希望有个小弹窗提醒下」): a format card's
    /// own act (`FilmLabEdgeSection.pick`) with the spot on says it over the picture, the window drawn once the new
    /// leak is in (`remind-personalize`); it goes by itself; with no leak another card says nothing.
    static func reminder(_ s: OpenFrameSession, _ model: AppServices, frame: LibraryFrame,
                         check: (Bool, String) -> Void) async -> [String: Any] {
        let actions = MacLibraryActions.shared
        let a = frame.originalSize.aspect
        let aspect = s.edit.geometry.quarterTurns % 2 == 0 ? a : 1 / max(a, 0.0001)
        let said = L("New format: the light leak moves and changes size")
        var out: [String: Any] = ["line": said]
        s.change { $0.leak.kind = .spot }
        show(s, .personalize)
        _ = await settled(s, model, from: nil, edged: true)
        let stamp = s.developed?.stamp
        FilmLabEdgeSection.pick(.f6x8, session: s, pictureAspect: aspect)
        check(s.edit.filmEdge.format == .f6x8, "reminder: the 6×8 card is picked")
        check(actions.notice?.reminder == true && actions.notice?.said == said,
              "reminder: 6×9 → 6×8 with a spot says \"\(said)\" (said: \(actions.notice?.said ?? "nothing"))")
        _ = await settled(s, model, from: stamp, edged: true)
        check(actions.notice?.said == said, "reminder: still said once the new leak is in")
        await MacMasksCheck.capture("remind-personalize")
        let shownAt = Date()
        _ = await until(8) { actions.notice == nil }
        let lasted = Date().timeIntervalSince(shownAt)
        out["lastedAfterDevelop"] = lasted
        check(actions.notice == nil, "reminder: goes by itself (\(String(format: "%.1f", lasted)) s after the develop landed)")
        s.change { $0.leak.kind = .off }
        FilmLabEdgeSection.pick(.f6x9, session: s, pictureAspect: aspect)
        check(s.edit.filmEdge.format == .f6x9 && actions.notice == nil, "reminder: no leak, another card says nothing")
        s.change { $0.leak.kind = .spot }
        FilmLabEdgeSection.pick(.f6x9, session: s, pictureAspect: aspect)
        check(actions.notice == nil, "reminder: the card already chosen says nothing")
        return out
    }

    static func run(_ model: AppServices, out: URL, picture: URL?) async -> [String: Any] {
        let fm = FileManager.default
        var failures: [String] = [], facts: [String: Any] = [:]
        func check(_ ok: Bool, _ what: String) {
            print("leak-check: \(ok ? "ok  " : "FAIL") \(what)")
            if !ok { failures.append(what) }
        }
        guard let picture else { return ["failures": ["no picture (--export-check-pictures)"]] }
        let work = out.appending(path: "work"), card = work.appending(path: "Card"), samples = out.appending(path: "samples")
        for d in [work, samples, out.appending(path: "files")] { try? fm.removeItem(at: d) }
        try? fm.createDirectory(at: card, withIntermediateDirectories: true)
        try? fm.createDirectory(at: samples, withIntermediateDirectories: true)
        try? fm.copyItem(at: picture, to: card.appending(path: picture.lastPathComponent))
        check(model.exporter.wroteFiles, "the engine writes files (a real engine)")
        check(EngineFeatures.knows(.leaks) && EngineFeatures.knows(.leakSeed), "the engine has leaks, a spot on every format")

        let store = model.macLibrary
        await store.start()
        do { _ = try await store.open(card) } catch { check(false, "the folder links: \(error.localizedDescription)") }
        await store.loadAll()
        guard let row = store.images.first(where: { $0.fileName == picture.lastPathComponent }),
              let id = (try? await store.frames(for: [row.id], focus: nil).frames)?[row.id] else {
            return ["failures": failures + ["the picture is a frame"]]
        }
        // The owner's frame: a 6×9 film edge, the whole strip, on a body and frame seed of the check's own.
        model.library.update(id) { f in
            f.edit.filmEdge.active = true
            f.edit.filmEdge.take(format: .f6x9, stockID: f.edit.params.filmStock)
            f.edit.filmEdge.mode = .strip
            f.edit.filmEdge.cameraSeed = 31
            f.edit.frameSeed = 7472
            f.edit.leak.kind = .spot
            f.edit.leak.amount = 1.5
        }
        guard let s = await MacMasksCheck.develop(model, id), let frame = model.library.frame(id) else {
            return ["failures": failures + ["Develop opens the frame"]]
        }

        // 个性化's reminder first, before any export's finished card can cover the window; the frame put back as it was.
        let owners = s.edit
        facts["reminder"] = await reminder(s, model, frame: frame, check: check)
        s.change { $0 = owners }
        if CommandLine.arguments.contains("--leak-check-remind-only") { return ["failures": failures, "facts": facts] }

        // The gate on 个性化's canvas: the film's geometry, as every guide draws it (unit rect, top-left origin).
        guard let film = model.filmEdge(for: frame, edit: s.edit) else { return ["failures": failures + ["the film edge resolves"]] }
        let mm = film.geometry.canvasMM, box = film.geometry.pictureBox.box
        func inset(_ r: CGRect) -> CGRect { r.insetBy(dx: r.width * 0.04, dy: r.height * 0.04) }
        let gate = inset(CGRect(x: box.minX / mm.width, y: box.minY / mm.height, width: box.width / mm.width, height: box.height / mm.height))
        let whole = inset(CGRect(x: 0, y: 0, width: 1, height: 1))
        facts["gate"] = [gate.minX, gate.minY, gate.width, gate.height].map { Double($0) }
        facts["film"] = ["format": s.edit.filmEdge.format.rawValue, "view": s.edit.filmEdge.view.rawValue, "tilt": film.geometry.pictureBox.tilt]

        var cases: [[String: Any]] = []
        for kind in [LeakKind.spot, .band, .auto] {
            var c: [String: Any] = ["kind": kind.rawValue]
            s.change { $0.leak.kind = kind }
            var read: [Surface: [UInt8]] = [:]
            var stamp = s.developed?.stamp
            // 个性化 first, so the first switch is to 冲洗 and every surface lands a develop of its own.
            for surface in [Surface.personalize, .develop, .export] {
                show(s, surface)
                let edged = surface != .develop
                guard let image = await settled(s, model, from: stamp, edged: edged) else {
                    check(false, "\(kind.rawValue): \(surface.rawValue) develops"); continue
                }
                stamp = s.developed?.stamp
                await MacMasksCheck.capture("leak-\(kind.rawValue)-\(surface)")
                check(s.showsFilmEdge == edged && (s.shownEdit == s.edit) == edged,
                      "\(kind.rawValue): \(surface.rawValue) shows the film edge \(edged ? "on" : "held back")")
                if let px = sample(image, edged ? gate : whole) {
                    read[surface] = px
                    png(px, to: samples.appending(path: "\(kind.rawValue)-\(surface).png"))
                }
            }
            // 导出's preview draws the page's own develop (`FilmLabPurposeLook`): the same picture as 个性化's.
            // The file: the whole film, its gate read back as a reader reads it.
            var recipe = ExportRecipe(format: .jpeg, size: .longEdge(2400), colour: .sRGB, destination: .files)
            recipe.quality = 95
            let file = await batch(model, id, recipe, into: out.appending(path: "files/\(kind.rawValue)"))
            check(file != nil, "\(kind.rawValue): exported")
            if let file, let src = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                c["file"] = ["path": file.path, "size": [image.width, image.height]]
                let canvasAspect = Double(mm.width / mm.height), fileAspect = Double(image.width) / Double(image.height)
                check(abs(canvasAspect - fileAspect) < 0.01, "\(kind.rawValue): the file is the film's canvas (\(fileAspect) against \(canvasAspect))")
                if let px = sample(image, gate) {
                    c["fileRead"] = true
                    png(px, to: samples.appending(path: "\(kind.rawValue)-file.png"))
                    if let p = read[.personalize] {
                        let d = differ(px, p)
                        c["file_vs_personalize"] = ["p99": d.p99, "mean": d.mean]
                        check(d.p99 <= fileBar, "\(kind.rawValue): the file's leak is 个性化's (p99 \(d.p99), mean \(String(format: "%.2f", d.mean)))")
                    }
                }
            }
            // 导出's preview against 个性化: the same develop, read on its own page.
            if let p = read[.personalize], let px = read[.export] {
                let d = differ(px, p)
                c["export_vs_personalize"] = ["p99": d.p99, "mean": d.mean]
                check(d.p99 <= bar, "\(kind.rawValue): 导出's preview is 个性化's picture (p99 \(d.p99), mean \(String(format: "%.2f", d.mean)))")
            }
            // The leak off, on 个性化 and on 冲洗: what each surface's leak adds is its picture with it less without it.
            s.change { $0.leak.kind = .off }
            var off: [Surface: [UInt8]] = [:]
            for surface in [Surface.personalize, .develop] {
                show(s, surface)
                let edged = surface != .develop
                guard let image = await settled(s, model, from: stamp, edged: edged), let px = sample(image, edged ? gate : whole) else {
                    check(false, "\(kind.rawValue): \(surface.rawValue) develops with the leak off"); continue
                }
                stamp = s.developed?.stamp
                off[surface] = px
                png(px, to: samples.appending(path: "\(kind.rawValue)-\(surface)-off.png"))
            }
            // The leak is there to compare: 个性化 with it off differs.
            if let p = read[.personalize], let o = off[.personalize] {
                let d = differ(o, p)
                c["leak_on_vs_off"] = ["p99": d.p99, "mean": d.mean]
                check(d.p99 > seen, "\(kind.rawValue): the leak is in 个性化's picture to compare (p99 \(d.p99) against it off)")
            }
            // 冲洗's leak against 个性化's, as light added: the bare picture and the film's gate are two canvases, read
            // through the film's scan registration (a fraction of a degree: `pictureBox.tilt`) and a cut a pixel either
            // way, so the pictures themselves differ at every edge by that much; the leak's light, the difference of
            // each surface with itself, does not.
            if let p = read[.personalize], let po = off[.personalize], let dv = read[.develop], let dvo = off[.develop] {
                let d = differ(added(dv, dvo), added(p, po))
                c["develop_vs_personalize"] = ["p99": d.p99, "mean": d.mean]
                check(d.p99 <= bar, "\(kind.rawValue): 冲洗's leak is 个性化's (p99 \(d.p99), mean \(String(format: "%.2f", d.mean)) of the light it adds)")
                let pictures = differ(dv, p)
                c["develop_vs_personalize_pictures"] = ["p99": pictures.p99, "mean": pictures.mean]
            }
            cases.append(c)
        }
        facts["cases"] = cases
        facts["bar"] = bar
        facts["fileBar"] = fileBar
        facts["seen"] = seen
        return ["failures": failures, "facts": facts]
    }
}
#endif
