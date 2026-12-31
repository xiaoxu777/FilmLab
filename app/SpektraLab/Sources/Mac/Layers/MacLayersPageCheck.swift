//  MacLayersPageCheck.swift — the 蒙版 page under a hand (方案 A, 2026-12-26; LAYERS-SPEC §16): in by its row, back by 返回 and by
//  Esc, in a window past the screen's corner (`tools/layers_page_check.sh`).
//
//      FilmLab --layers-page-check <dir> --import <folder of two photographs> [--layers-page-check-list] [--capture-window <dir>]
//
//  The owner could not find the way back, so what is held here is that: each press and key is posted into the app's own
//  queue (`MacHIDPost`) and lands where a hand's would. The entry row and the bar are pressed at their far end, where
//  neither has a word, because the whole row is the button. Then Esc's order (an open list, the tool, the page), B, ↑ ↓,
//  a mask's row and its eye, the page kept from one photograph to the next, 二级调色's own way in and out, and a double's
//  and a pair's pictures the same way. Debug only.

#if DEBUG && targetEnvironment(macCatalyst)
import UIKit

@MainActor
enum MacLayersPageCheck {
    static let tag = "layers-page-check"

    static func startIfAsked(model: AppServices, arguments: [String] = CommandLine.arguments) {
        guard let i = MacCheckFolder.index(of: "--" + tag, in: arguments) else { return }
        let out = URL(fileURLWithPath: arguments[i + 1])
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            await pause(1.5)
            let failures = await run(model)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: ["failures": failures], options: [.prettyPrinted]) {
                try? data.write(to: out.appending(path: "report.json"))
            }
            print("\(tag): \(failures.isEmpty ? "PASS" : "FAIL (\(failures.count))")")
            await model.macLibrary.host.shutdown()
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    private static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func shot(_ name: String) async { await pause(0.6); MacWindowCapture.capture(named: name) }

    private enum Key: UInt16 { case escape = 53, up = 126, down = 125, b = 11, m = 46 }
    private static func key(_ k: Key) async { _ = await MacHIDPost.key(keyCode: k.rawValue); await pause(0.35) }

    /// The far end of the row under the histogram — the entry row's and the bar's — short of its corner.
    private static func pressHead() async {
        let f = LayersHeadProbe.frame
        _ = await MacHIDPost.press(CGPoint(x: f.maxX - f.width * 0.12, y: f.midY), moves: 2)
        await pause(0.6)
    }

    private static func run(_ model: AppServices) async -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String, _ detail: String = "") {
            if !ok { failures.append(what) }
            print("\(tag): \(ok ? "ok" : "FAIL") \(what)\(detail.isEmpty ? "" : " (\(detail))")")
        }
        _ = await MacMasksCheck.until(30, every: 200) { model.library.photographs(oldestFirst: true).count >= 2 }
        model.macLibrary.move.notNow()
        let photos = model.library.photographs(oldestFirst: true)
        guard photos.count >= 2 else { return ["two photographs to open (\(photos.count))"] }
        let tools = MaskTools.shared, stage = LayersStage.shared

        // ---- a photograph with no mask ----
        guard let s = await MacMasksCheck.develop(model, photos[0].id) else { return ["the first photograph opens in 冲洗"] }
        await pause(1)
        check(!s.showsLayersPage && LayersHeadProbe.frame.width > 200, "冲洗 opens on its own column, the 蒙版 row under the histogram", "\(LayersHeadProbe.frame)")
        await pressHead()
        check(s.showsLayersPage && s.layerPick == .film && s.edit.layers == nil, "the 蒙版 row pressed at its far end: the page, nothing made")
        await shot("1-no-mask")
        await pressHead()
        check(!s.showsLayersPage, "返回's bar pressed at its far end: 冲洗's own column")
        await pressHead()
        await key(.escape)
        check(!s.showsLayersPage, "Esc on the page: 冲洗's own column")
        await key(.b)
        check(s.showsLayersPage && tools.lit == .brush && s.edit.layers == nil, "B: the page with the brush in the hand, nothing made")
        await shot("2-brush")
        await key(.escape)
        check(s.showsLayersPage && tools.lit == nil, "Esc puts the brush down first; the page stays")
        await key(.escape)
        check(!s.showsLayersPage && s.edit.layers == nil, "Esc again: back, and no empty mask left behind")

        // ---- with masks ----
        let ids = sample(s)
        await MacMasksCheck.settle(model)
        await pressHead()       // the bar: the masks were made on the page
        check(!s.showsLayersPage && s.edit.layers?.items.count == 3, "返回 with a mask picked: the column, the masks kept")
        await shot("3-entry-three")
        await pressHead()
        check(s.maskPick == ids[2], "in again: the mask it was last on")
        await key(.up)
        check(s.maskPick == ids[2] && s.showsLayersPage, "↑ on the first mask: it stays there, on the page")
        await key(.down)
        check(s.maskPick == ids[1], "↓: the next mask")
        if let f = MaskRowFrames.frames[ids[0]] {
            _ = await MacHIDPost.press(CGPoint(x: f.midX, y: f.midY), moves: 2)
            await pause(0.5)
            check(s.maskPick == ids[0], "a mask's row pressed: picked")
        } else {
            check(false, "the last mask's row is on the page")
        }
        s.pick(row: .mask(ids[1]))
        await shot("4-three-masks")
        await key(.m)
        check(tools.held, "M: the masks shown on the picture")
        await shot("5-overlay")
        await key(.m)
        // The list ＋ opens, and Esc's first turn is its. Asked for by name only: AppKit keeps a popover on the screen, so
        // this one shows for a second in the owner's corner though its window is past it (measured 2026-12-26).
        if CommandLine.arguments.contains("--layers-page-check-list") {
            tools.sources = .new
            await pause(0.9)
            list(check)
            await key(.escape)
            check(tools.sources == nil && s.showsLayersPage && s.maskPick == ids[1], "Esc closes the open list; the page and the pick stay")
        } else {
            print("\(tag): NOT RUN ＋'s list and Esc on it (--list: it shows on the screen for a second)")
        }

        // ---- the next photograph, and a mode ----
        model.openSession(photos[1].id)?.change { $0.layers = nil }
        if let dev = MacShellBar.shared.develop { dev.open(photos[1].id) }
        _ = await MacMasksCheck.until(20) { MacShellBar.shared.develop?.frameID == photos[1].id }
        await pause(1.5)
        if let n = model.openSession(photos[1].id) {
            check(n.showsLayersPage && n.maskPick == nil, "the next photograph: the page still open, on what a mask can be made from")
            await key(.escape)
            check(!n.showsLayersPage, "and Esc leads back on it")
        } else {
            check(false, "the second photograph's page")
        }
        if let dev = MacShellBar.shared.develop { dev.open(photos[0].id) }
        _ = await MacMasksCheck.until(20) { MacShellBar.shared.develop?.frameID == photos[0].id }
        await pause(1.5)
        guard let back = model.openSession(photos[0].id) else { return failures + ["the first photograph again"] }
        check(!back.showsLayersPage, "back on the first photograph with the page closed: its own column, not a mask picked long ago")
        await pressHead()
        let was = back.maskPick
        func mode(_ m: WorkspaceMode) async {
            MainWindowLayout.chooseMode(m, rows: model.macLibrary.images, dev: MacShellBar.shared.develop, inDevelop: true, model: model)
            await pause(1.6)
        }
        await mode(.edit)
        check(!back.showsLayersPage, "二级调色 from an open page: the whole picture's own column")
        await shot("6-grade")
        await mode(.develop)
        check(back.showsLayersPage && back.maskPick == was && was != nil, "冲洗 again: the mask it was on")
        await mode(.edit)
        await pressHead()
        check(back.showsLayersPage && back.surface == .edit, "二级调色's 蒙版 row: the page, in 二级调色")
        await shot("7-grade-page")
        await pressHead()
        check(!back.showsLayersPage && back.surface == .edit, "返回二级调色: back in 二级调色, not in 冲洗")

        // ---- a double and a pair ----
        for (name, id, first, second) in [("double", model.makeDouble(photos[0].id, photos[1].id), LayerPick.exposure(.top), LayerPick.exposure(.bottom)),
                                          ("pair", model.makePair(photos[0].id, photos[1].id), .frame(.left), .frame(.right))] {
            guard let id, let p = await MacMasksCheck.develop(model, id) else { check(false, "a \(name) opens"); continue }
            p.show(.develop)
            await pause(1)
            check(!p.showsLayersPage && p.layerPick == .film, "a \(name) opens on its own column")
            await shot("8-\(name)-entry")
            await pressHead()
            check(p.showsLayersPage && p.layerPick == first, "a \(name)'s row pressed: its first picture's page")
            await shot("9-\(name)-page")
            await key(.up)
            check(p.layerPick == first, "↑ on a \(name)'s first picture stays there")
            await key(.down)
            check(p.layerPick == second, "↓: the other picture")
            stage.arranging = .init(frame: id, pick: p.layerPick)
            await pause(0.8)
            await shot("10-\(name)-arrange")
            await key(.escape)
            check(stage.arranging != nil && p.layerPick == second, "Esc while 摆放 is open: nothing thrown away")
            stage.arranging = nil
            await pause(0.8)
            await key(.escape)
            check(!p.showsLayersPage && p.layerPick == .film, "Esc on a \(name)'s page: its own column")
        }
        return failures
    }

    /// Three masks, oldest first: a subject switched off, a gradient of two parts at 60 %, a brush, the last one picked.
    private static func sample(_ s: OpenFrameSession) -> [UUID] {
        s.change { $0.layers = nil }
        let round = MaskPart.radial(MaskRadial(centre: MaskPoint(0.5, 0.45), rx: 0.22, ry: 0.3, feather: 0.4))
        s.makeLayer(.subject, parts: [round], stage: .finished)
        if let x = s.maskPick { s.setLayerOn(x, false) }
        s.makeLayer(.gradient, parts: [.linear(MaskLinear(a: MaskPoint(0.5, 0.0), b: MaskPoint(0.5, 0.6))),
                                       .radial(MaskRadial(centre: MaskPoint(0.5, 0.45), rx: 0.22, ry: 0.3, feather: 0.4), join: .subtract)], stage: .scene)
        if let x = s.maskPick { s.changeLayer(x) { $0.opacity = 0.6; $0.scene?.exposure = -0.7 } }
        s.makeLayer(.brush, parts: [.linear(MaskLinear(a: MaskPoint(0.2, 0.8), b: MaskPoint(0.4, 0.6)))], stage: .scene)
        return s.edit.layers?.items.map(\.id) ?? []
    }

    /// The list as it is presented: there, under ＋, and drawn from its own view, as no capture of the window has it.
    private static func list(_ check: (Bool, String, String) -> Void) {
        func top(_ c: UIViewController?) -> UIViewController? { c?.presentedViewController.map { top($0) ?? $0 } }
        let shown = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).compactMap { top($0.rootViewController) }.first
        guard let shown, let view = shown.view else { return check(false, "＋ opens its list", "nothing presented") }
        check(view.bounds.width > 150 && view.bounds.height > 200, "＋ opens its list", "\(view.bounds.size), \(type(of: shown))")
        MacWindowCapture.write(view, named: "4b-new-mask-list")
    }
}

/// Where the row under the histogram is in the window (`LayersHead`).
@MainActor enum LayersHeadProbe { static var frame: CGRect = .zero }
#endif
