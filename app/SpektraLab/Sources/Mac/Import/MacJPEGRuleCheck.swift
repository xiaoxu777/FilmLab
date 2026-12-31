//  MacJPEGRuleCheck.swift — a JPEG in the running app (`FilmLabJPEG`, 2026-12-27): `tools/jpeg_rule_check.sh`.
//
//      FilmLab --jpeg-rule-check <dir> --filmlab-jpeg-rule --import <folder of two JPEGs> [--capture-window <dir>]
//
//  Its frame has no film and none can be put on (the switch, a reset, a film photo's settings, a revision); what 冲洗
//  shows is the file's own picture; 二级调色 has no 颗粒·光晕 and changes it; the film edge goes round it and into the file.
//  Then a folder opened through FilmLab's own import, and the notice it asks for. Debug only.

#if DEBUG && targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

@MainActor
enum MacJPEGRuleCheck {
    static let tag = "jpeg-rule-check"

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
    private static func shot(_ name: String) async { await pause(0.8); MacWindowCapture.capture(named: name) }

    private static func run(_ model: AppServices) async -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: String, _ detail: String = "") {
            if !ok { failures.append(what) }
            print("\(tag): \(ok ? "ok" : "FAIL") \(what)\(detail.isEmpty ? "" : " (\(detail))")")
        }
        _ = await MacMasksCheck.until(30, every: 200) { model.library.photographs(oldestFirst: true).count >= 2 }
        model.macLibrary.move.notNow()
        let photos = model.library.photographs(oldestFirst: true)
        guard photos.count >= 2 else { return ["two JPEGs to open (\(photos.count))"] }
        check(photos.allSatisfy { !$0.isRAW && $0.edit.filmLocked && !$0.edit.appliesFilm }, "a JPEG brought in has no film, and is locked")

        await combining(model, photos, check)

        guard let s = await MacMasksCheck.develop(model, photos[0].id) else { return failures + ["the JPEG opens in 冲洗"] }
        await pause(1.5)
        await shot("1-develop")
        // 普通版 has no 二级调色: the basic tools are in 冲洗.
        let pro = ProMode.shared.on
        ProMode.shared.on = false
        AdjustLayout.shared.show(.brightness)
        s.change { $0.adjustments.exposure = 0.8 }
        await pause(1.5)
        await shot("1b-develop-simple")
        s.change { $0.adjustments.exposure = 0 }
        ProMode.shared.on = pro
        await pause(1)
        s.change { $0.setAppliesFilm(true) }
        check(s.edit.filmLocked && !s.edit.appliesFilm, "the film switched on: still off")
        s.change { $0 = .default }
        check(s.edit.filmLocked && !s.edit.appliesFilm, "the whole edit put back to a new photo's: still off")
        var film = FrameEdit.default
        film.adjustments.exposure = 0.7; film.filmEdge.active = true
        let clip = SettingsClip(groups: Set(ClipboardGroup.offered), settings: film, sourceName: "")
        if let f = model.library.frame(photos[0].id) {
            s.change { $0 = clip.applied(to: $0, picture: f.originalSize) }
            check(s.edit.filmLocked && s.edit.filmEdge.active && s.edit.adjustments.exposure == 0.7,
                  "a film photo's settings pasted: its grade and its edge, no film")
        }
        s.change { $0.setFilmEdgeActive(false); $0.adjustments.exposure = 0 }

        func mode(_ m: WorkspaceMode) async {
            MainWindowLayout.chooseMode(m, rows: model.macLibrary.images, dev: MacShellBar.shared.develop, inDevelop: true, model: model)
            await pause(1.8)
        }
        await mode(.edit)
        FilmLabGradeState.shared.tab = .effects
        check(FilmLabGradeState.shared.shown(on: s) == .adjust && !FilmLabGradeTab.shown(on: s.edit).contains(.effects),
              "二级调色 on a JPEG: no 颗粒·光晕")
        s.change { $0.adjustments.exposure = 0.8 }
        check(s.edit.adjustments.exposure == 0.8, "a JPEG is graded")
        await shot("2-grade")
        await mode(.personalize)
        s.change { $0.setFilmEdgeActive(true) }
        if let f = model.library.frame(photos[0].id) { check(f.usesEdgeOnly(s.edit), "a film edge round the JPEG as it is") }
        await pause(2)
        await shot("3-edge")

        // ---- a folder through FilmLab's own import ----
        guard let i = CommandLine.arguments.firstIndex(of: "--jpeg-rule-folder"), i + 1 < CommandLine.arguments.count else { return failures }
        let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
        let had = UserDefaults.standard.object(forKey: "filmlab.jpegNotice.off")
        UserDefaults.standard.removeObject(forKey: "filmlab.jpegNotice.off")
        FilmLabImport.shared.createProject(named: "JPEG", items: [folder], inPlace: true, directories: [folder], grants: [], temporary: [],
                                           store: model.macLibrary, router: model.router)
        _ = await MacMasksCheck.until(20) { FilmLabJPEGNotice.shared.pending > 0 }
        check(FilmLabJPEGNotice.shared.pending == 2, "a folder with two JPEGs opened: the notice counts them", "\(FilmLabJPEGNotice.shared.pending)")
        func alert() -> UIAlertController? {
            func top(_ c: UIViewController?) -> UIViewController? { c?.presentedViewController.map { top($0) ?? $0 } }
            return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                .compactMap { top($0.rootViewController) as? UIAlertController }.first
        }
        if FilmLabJPEGNotice.shared.holds {
            _ = await MacMasksCheck.until(8) { FilmLabJPEGNotice.shared.heldForCheck }
            check(FilmLabJPEGNotice.shared.heldForCheck, "the notice is asked for once the import is over (not shown: --notice shows it)")
        } else {
            _ = await MacMasksCheck.until(8) { alert() != nil }
            let shown = alert()
            check(shown != nil && shown?.actions.count == 2, "the notice is on the window",
                  "\(shown?.title ?? "nothing") | \(shown?.message ?? "") | \(shown?.actions.compactMap(\.title) ?? [])")
            await shot("4-notice")
        }
        await asked(model, check)
        FilmLabJPEGNotice.shared.told(forGood: true)
        FilmLabJPEGNotice.shared.imported(3)
        check(FilmLabJPEGNotice.shared.pending == 0, "不再提示: the next import says nothing")
        UserDefaults.standard.set(had, forKey: "filmlab.jpegNotice.off")
        return failures
    }

    /// 合成 (2026-12-28): no double exposure and no pair has a JPEG in it, whichever way it is asked. The same two under a
    /// TIFF's name are made into both, so what is refused is the JPEG.
    private static func combining(_ model: AppServices, _ photos: [LibraryFrame], _ check: (Bool, String, String) -> Void) async {
        let a = photos[0], b = photos[1], library = model.library
        func pieces() -> Int { library.frames.filter(\.isComposite).count }
        func named(_ id: LibraryFrame.ID, _ name: String) { library.update(id) { $0.fileName = name } }
        check(model.makeDouble(a.id, b.id) == nil && model.makePair(a.id, b.id) == nil && pieces() == 0, "two JPEGs: no double exposure, no pair", "\(pieces())")
        named(a.id, "one.tif")
        check(model.makeDouble(a.id, b.id) == nil && model.makePair(a.id, b.id) == nil && model.makePair(b.id, nil) == nil && pieces() == 0,
              "a JPEG with another photo: neither, and no pair of the other alone", "\(pieces())")
        named(b.id, "two.tif")
        let double = model.makeDouble(a.id, b.id), pair = model.makePair(a.id, b.id)
        check(double != nil && pair != nil && pieces() == 2, "two photos that are not JPEGs: both made", "\(pieces())")
        named(b.id, b.fileName)
        if let double {
            check(!model.replaceDouble(double, .top, with: b.id), "a JPEG put in a double exposure's layer: refused", "")
            let held = library.frame(double)?.double
            check(Set([held?[.top]?.frame, held?[.bottom]?.frame]) == [a.id, b.id], "a double exposure already made with one is as it was", "")
        }
        named(a.id, a.fileName)
        library.remove(Set([double, pair].compactMap { $0 }))
        check(pieces() == 0, "and the two are put away again", "\(pieces())")
    }

    /// Asked of the library's own rows, once it has some.
    private static func asked(_ model: AppServices, _ check: (Bool, String, String) -> Void) async {
        let actions = MacLibraryActions.shared
        _ = await MacMasksCheck.until(20) { MacLibraryUI.store(model).images.count >= 2 }
        let store = MacLibraryUI.store(model), rows = store.images.filter { FilmLabJPEG.isOne($0.fileName) }
        actions.refusal = nil
        actions.makeDouble(Array(rows.prefix(2)), store: store, model: model)
        let said = actions.refusal
        actions.refusal = nil
        actions.makePair(Array(rows.prefix(1)), store: store, model: model)
        check(!rows.isEmpty && said == L("A JPEG can't be combined") && actions.refusal == said && actions.secondExposure == nil, "合成 asked of a JPEG: told why", said ?? "nothing")
        actions.refusal = nil
        // The picker, on a library of JPEGs alone: empty, and it says why. In the window itself: a sheet is not in its capture.
        guard let w = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: { $0.bounds.width > 400 }) else { return }
        let picker = MacPhotoPicker(title: L("Double Exposure"), subtitle: L("Choose the second exposure, on the same frame of film"), confirm: L("Create"), close: {}) { _ in }
        let host = UIHostingController(rootView: picker.background(Theme.background).appEnvironment(model))
        host.view.frame = CGRect(x: w.bounds.midX - 320, y: 80, width: 640, height: 460)
        w.addSubview(host.view)
        await pause(0.8)
        await shot("0-picker")
        host.view.removeFromSuperview()
    }
}
#endif
