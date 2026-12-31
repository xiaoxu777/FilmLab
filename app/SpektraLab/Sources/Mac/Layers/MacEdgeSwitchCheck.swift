//  MacEdgeSwitchCheck.swift — the film edge switched, or another film taken, after a 成片 crop was made (the owner, 2026-12-27,
//  asked whether the crop follows the photograph then: 「跟着照片走」; `tools/edge_crop_check.sh --switch`).
//
//  A crop is a share of the finished picture, and the film is part of that: left as it was stored, the share is of another
//  part of the photograph once the edge is switched (`HeldEdgePlace.follow`). So the file made before the switch is what
//  everything after it is held against: the file and 个性化's page with the edge on, on each other film, and off again; the
//  page in the moment between the tap and the develop, which must not jump; a tile whose picture had an edge pasted onto it.
//  Switched back, the crop is the one that was made to the last digit, and the file the same bytes. Debug only.

#if DEBUG && targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

extension MacEdgeCropCheck {
    private struct Switch {
        var name: String
        var photo = 0
        /// The film on when the crop is made; nil: no edge.
        var start: FilmEdgeFormat?
        var crop = CropRect(x: 0.2, y: 0.25, width: 0.45, height: 0.45)
        var angle = 0.0, turns = 0, flip = false
        var photoCut: ((inout Geometry) -> Void)?
        /// Film emulation off: the edge alone, round the photograph as it is.
        var alone = false
        /// The films taken after it, the first with the switch: of a gate that has all of the crop, or it is not the same part.
        var then: [FilmEdgeFormat] = [.f135]
    }

    private static let switches: [Switch] = [
        // First, before its photographs are given edges of their own.
        Switch(name: "a double", photo: 2),
        Switch(name: "135", then: [.f135, .f6x7, .half]),
        Switch(name: "some of the film", start: .f135, crop: CropRect(x: 0, y: 0.05, width: 0.6, height: 0.6), then: [.f135, .f6x9]),
        Switch(name: "upright, straightened and turned", photo: 1, crop: CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.32), angle: 5, turns: 1, flip: true, then: [.f135, .f645]),
        Switch(name: "the photo's own cut", crop: CropRect(x: 0.3, y: 0.25, width: 0.4, height: 0.5), photoCut: {
            $0.crop = CropRect(x: 0.2, y: 0.1, width: 0.7, height: 0.8); $0.flipH = true
        }, then: [.f6x6]),
        Switch(name: "the edge alone", alone: true, then: [.f135, .f6x7]),
    ]

    static func switched(_ m: AppServices, _ ids: [UUID], only: [String]?, long: Int, _ out: URL, keep: (CGImage?, String) -> Void) async -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String, _ detail: String = "") {
            if !ok { failures.append(what) }
            print("\(tag): \(ok ? "ok" : "FAIL") \(what)\(detail.isEmpty ? "" : " (\(detail))")")
        }
        func wanted(_ name: String) -> Bool { only.map { $0.contains { name.contains($0) } } ?? true }
        let url = out.appendingPathComponent("file.png")
        func tilt(_ s: OpenFrameSession, _ f: LibraryFrame) -> Double { abs(m.filmEdge(for: f, edit: s.edit)?.geometry.pictureBox.tilt ?? 0) * .pi / 180 }

        for c in switches where wanted(c.name) {
            print("\(tag): -- \(c.name)")
            guard c.photo < ids.count, let s = await MacMasksCheck.develop(m, ids[c.photo]), let frame = m.library.frame(ids[c.photo]) else {
                check(false, "\(c.name): the photograph opens"); continue
            }
            let id = frame.id
            var geometry = Geometry.default
            c.photoCut?(&geometry)
            let shape = geometry.outputSize(for: CGSize(width: frame.originalSize.width, height: frame.originalSize.height))
            let aspect = Double(shape.width / shape.height)
            // No crop first: the crop is set on the finished picture it is a share of, by a change of its own.
            s.change { e in
                // No body yet: the first switch gives it one, and lays the film the way the picture lies.
                e.geometry = geometry; e.printCrop = .default; e.filmEdge = FilmEdgeSettings(); e.frameSeed = 99
                e.setAppliesFilm(!c.alone)
                if let f = c.start { FilmLabEdgeSection.pick(f, in: &e, pictureAspect: aspect); FilmLabEdgeSection.setFilmEdge(true, in: &e, pictureAspect: aspect, body: 7) }
            }
            s.change { e in
                e.printCrop.crop = c.crop; e.printCrop.angle = c.angle; e.printCrop.quarterTurns = c.turns; e.printCrop.flipH = c.flip
            }
            await mode(m, s, .personalize)
            let made = s.edit
            // Twice: a photograph's first file of a run can be a few values off every later one (422 of 777,600 bytes, 7 at
            // most, the same on the build before this: which render it is cut from, not the crop).
            let warm = await MacMaskToolsCheck.export(m, id, longEdge: long, to: url), cold = try? Data(contentsOf: url)
            guard warm != nil, let first = await MacMaskToolsCheck.export(m, id, longEdge: long, to: url), let bytes = try? Data(contentsOf: url) else { check(false, "\(c.name): the file"); continue }
            if cold != bytes { print("\(tag): NOTE \(c.name): the first file of the run is not the second: \(cold.map(hash) ?? "none"), \(hash(bytes))") }
            // What of it is photograph.
            let before = c.start == nil ? first : m.filmEdge(for: frame, edit: made).flatMap { photograph(of: first, film: $0.geometry, crop: made.printCrop) }
            guard let before else { check(false, "\(c.name): the photograph's part of the file"); continue }
            keep(first, "\(c.name)-before")

            /// A tap, and the page at once, before its develop is there: it stays as it is.
            func tap(_ what: String, _ act: (inout FrameEdit) -> Void) async {
                let was = canvasPicture(id), stamp = s.developed?.stamp
                s.change(act)
                await MacMasksCheck.pause(0.03)
                let now = canvasPicture(id)
                if s.developed?.stamp == stamp, let was, let now {
                    let r = Match(now, in: was)
                    keep(now, "\(c.name)-\(what)-at-once")
                    check(r.found && r.worst <= 1 && r.shape <= 1, "\(c.name): \(what), the page stays as it is until the develop is there", r.words)
                } else { print("\(tag): NOTE \(c.name): \(what), the develop was there at once") }
                await settle(m, s)
            }
            /// The file and the page have the same part of the photograph as the file from before.
            func same(_ what: String) async {
                guard let f = m.library.frame(id), let file = await MacMaskToolsCheck.export(m, id, longEdge: long, to: url) else { return check(false, "\(c.name): \(what), the file") }
                keep(file, "\(c.name)-\(what)")
                let edge = s.edit.filmEdge.active, layout = m.filmEdge(for: f, edit: s.edit)?.geometry
                let part = c.start != nil && edge ? layout.flatMap { photograph(of: file, film: $0, crop: s.edit.printCrop) } : file
                guard let part else { return check(false, "\(c.name): \(what), the photograph's part of the file") }
                let r = Match(part, in: before)
                // The scan's tilt is about the gate's middle: a part that begins at the gate's own side is off by it at the
                // gate's corner, a crop of photograph alone at the crop's.
                let gate = part.width == file.width && part.height == file.height ? nil : layout
                let mm = gate.map { Double(part.width) / Double(file.width) * Double(s.edit.printCrop.crop.width) * Double($0.canvasMM.width) }
                let arm = mm.map { mm in Double(hypot(gate!.pictureBox.box.width, gate!.pictureBox.box.height)) / 2 / mm * Double(Match.long) * min(1, Double(part.width) / Double(part.height)) } ?? r.halfDiagonal
                let bar = (tilt(s, f) + abs(c.start == nil ? 0 : m.filmEdge(for: f, edit: made)?.geometry.pictureBox.tilt ?? 0) * .pi / 180) * arm + 2
                check(r.found && r.worst <= bar && r.shape <= bar, "\(c.name): \(what), the file is of the same part of the photograph", r.words + String(format: ", bar %.1f px", bar))
                let p = canvasPicture(id).map { Match($0, in: file) }
                check(p.map { $0.found && $0.worst <= 2 && $0.shape <= 2 } ?? false, "\(c.name): \(what), 个性化 is the file", p?.words ?? "no picture")
                if c.start != nil, edge, let g = layout {
                    let w = g.canvasMM.width, h = g.canvasMM.height, b = g.pictureBox.box, k = s.edit.printCrop.crop.rect
                    check(k.minX < b.minX / w - 0.005 && k.minY < b.minY / h - 0.005, "\(c.name): \(what), the film that was in the crop is in it still", "\(k)")
                }
            }

            for (i, format) in c.then.enumerated() where !(i == 0 && c.start != nil) {
                await tap(i == 0 ? "\(format.rawValue) switched on" : "\(format.rawValue) taken") { e in
                    FilmLabEdgeSection.pick(format, in: &e, pictureAspect: aspect)
                    FilmLabEdgeSection.setFilmEdge(true, in: &e, pictureAspect: aspect, body: 7)
                }
                await same(i == 0 ? "\(format.rawValue) switched on" : "\(format.rawValue) taken")
            }
            // Undo is the state as it was, and so is Redo.
            if c.then.count > 1 {
                let now = s.edit
                s.undo(); await settle(m, s)
                let back = s.edit
                s.redo(); await settle(m, s)
                check(back.filmEdge.format == c.then[c.then.count - 2] && back != now && s.edit == now, "\(c.name): undone and done again, each as it was", "\(back.printCrop.crop.rect)")
            }
            let on = s.historySnapshot()
            await tap("switched off") { FilmLabEdgeSection.setFilmEdge(false, in: &$0, pictureAspect: aspect, body: 7) }
            let off = s.historySnapshot()
            check(HistoryLabels.develop(from: on, to: off) == HistoryLabel("Film Edge", valueKey: "Off"), "\(c.name): the step is the film edge's, the crop no step of its own", HistoryLabels.develop(from: on, to: off).text)
            await same("switched off")
            if let start = c.start {
                await tap("switched on again") { e in
                    FilmLabEdgeSection.pick(start, in: &e, pictureAspect: aspect); FilmLabEdgeSection.setFilmEdge(true, in: &e, pictureAspect: aspect, body: 7)
                }
            }
            check(s.edit.printCrop == made.printCrop, "\(c.name): the edge as it was at first, the crop is the one that was made", "\(s.edit.printCrop.crop.rect)")
            _ = await MacMaskToolsCheck.export(m, id, longEdge: long, to: url)
            check((try? Data(contentsOf: url)) == bytes, "\(c.name): and the file the same bytes", "\(bytes.count) \(hash(bytes))")
        }
        if wanted("the tile") { await tile(m, ids, long: long, url, keep: keep, check: check) }
        return failures
    }

    /// A film edge pasted onto a picture nobody has open: its tile until the new develop is there, then, and the file.
    private static func tile(_ m: AppServices, _ ids: [UUID], long: Int, _ url: URL, keep: (CGImage?, String) -> Void, check: (Bool, String, String) -> Void) async {
        print("\(tag): -- the tile")
        let id = ids[1]
        guard let s = await MacMasksCheck.develop(m, id), let frame = m.library.frame(id) else { return check(false, "the tile: the photograph opens", "") }
        s.change { e in e.geometry = .default; e.printCrop = .default; e.setAppliesFilm(true); e.filmEdge = FilmEdgeSettings(); e.filmEdge.cameraSeed = 7; e.frameSeed = 99 }
        s.change { $0.printCrop.crop = CropRect(x: 0.25, y: 0.3, width: 0.45, height: 0.35) }
        await mode(m, s, .export)
        guard let before = await MacMaskToolsCheck.export(m, id, longEdge: long, to: url) else { return check(false, "the tile: the file", "") }
        guard await MacMasksCheck.develop(m, ids[0]) != nil else { return check(false, "the tile: another photograph opens", "") }
        _ = await MacMasksCheck.until(20) { m.openSession(id) == nil && m.library.frame(id)?.shownDevelop != nil && m.scheduler.snapshots.isEmpty }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { !$0.isHidden && $0.bounds.width > 0 }
        guard let w = windows.first(where: \.isKeyWindow) ?? windows.first else { return check(false, "the tile: a window", "") }
        // The view the library draws a tile with, over the page, following the library's frame.
        let host = UIHostingController(rootView: SwitchTile(id: id).ignoresSafeArea().environment(m).environment(m.library).environment(m.settings))
        let square = CGRect(x: 40, y: 60, width: 480, height: 480)
        host.view.frame = square
        w.addSubview(host.view)
        defer { host.view.removeFromSuperview() }
        func picture() -> CGImage? {
            guard let f = m.library.frame(id) else { return nil }
            let aspect = MacShownFrame.aspect(f), size = aspect > 1 ? CGSize(width: 480, height: 480 / aspect) : CGSize(width: 480 * aspect, height: 480)
            return window(CGRect(x: square.midX - size.width / 2, y: square.midY - size.height / 2, width: size.width, height: size.height))
        }
        await MacMasksCheck.pause(1.2)
        let was = picture(), stamp = m.library.frame(id)?.developed?.stamp
        keep(was, "tile-before")
        guard let other = m.library.frame(ids[0]) else { return }
        var look = other.edit
        look.setAppliesFilm(true); look.filmEdge = FilmEdgeSettings(); look.filmEdge.cameraSeed = 7; look.setFilmEdgeActive(true)
        MacLibraryActions.shared.applyFilmEdge(of: other, edit: look, onto: [id], model: m)
        let now = picture(), still = m.library.frame(id)?.developed?.stamp == stamp
        keep(now, "tile-at-once")
        check(m.library.frame(id)?.edit.filmEdge.active == true && still, "the tile: the edge is pasted, its develop on its way", "")
        let r = now.flatMap { a in was.map { Match(a, in: $0) } }
        check(r.map { $0.found && $0.worst <= 1 && $0.shape <= 1 } ?? false, "the tile: it stays as it is until the develop is there", r?.words ?? "no picture")
        _ = await MacMasksCheck.until(60) { m.library.frame(id)?.developed?.stamp != stamp && m.scheduler.snapshots.isEmpty }
        await MacMasksCheck.pause(1.2)
        let after = picture()
        keep(after, "tile-after")
        let turn = abs(m.filmEdge(for: m.library.frame(id) ?? frame)?.geometry.pictureBox.tilt ?? 0) * .pi / 180
        for (what, image) in [("the tile with the edge", after), ("the file", await MacMaskToolsCheck.export(m, id, longEdge: long, to: url))] {
            let r = image.map { Match($0, in: before) }, bar = turn * (r?.halfDiagonal ?? 0) + 2
            check(r.map { $0.found && $0.worst <= bar && $0.shape <= bar } ?? false, "the tile: \(what) is of the same part of the photograph", (r?.words ?? "no picture") + String(format: ", bar %.1f px", bar))
        }
    }
}

private struct SwitchTile: View {
    let id: UUID
    @Environment(FrameCatalog.self) private var library
    var body: some View {
        ZStack {
            Color.black
            if let f = library.frame(id) { FrameView(frame: f, pointSize: 480, contentMode: .fit) }
        }
        .frame(width: 480, height: 480)
    }
}
#endif
