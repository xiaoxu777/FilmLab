//  MacStockCompareCheck.swift — a debug build's proof of 胶片对比 in the running app (2026-12-26):
//
//      CFFIXED_USER_HOME=<scratch>/home FilmLab --stock-compare-check <dir> --export-check-pictures <a> <b> <c> [--export-check-exit]
//
//  The pictures (copied into `<dir>/work/Card`) are linked, made frames, and the first opened in Develop. Then, the app
//  in the background and its windows past the screen's corner (`tools/stock_compare_check.sh`), each pointer event
//  posted into the app's own queue (`MacHIDPost`):
//
//  - **The ＋ on a film card** (the owner, 2026-12-26: "有时候点击加号的时候会点不上"): pressed at its middle, at its edge, in
//    its square's corners and just outside it, on a card whose hover is a moment old and on one the wheel has just
//    brought under a pointer that never moved; each press says whether the film went into the comparison, was chosen
//    for the photograph instead, or nothing happened (`plus`).
//
//  `<dir>/report.json` is left for a look. Not in a release build.

#if targetEnvironment(macCatalyst) && DEBUG
import Foundation
import SwiftUI
import UIKit

/// What the check reads of the film cards as they are drawn (`StockGridCell`).
@MainActor
enum StockCompareProbe {
    static let on = CommandLine.arguments.contains("--stock-compare-check")
    /// Each film card's place in its window.
    static var cells: [String: CGRect] = [:]
    /// The card whose ＋ is shown as under a pointer. A posted move turns no hover on in an app that is not in front
    /// (measured 2026-12-26: 26 presses of 26 found no ＋ and chose the film), so the check says which card is hovered.
    @Observable final class Forced { var film: String? }
    static let forced = Forced()
    /// The film header's 对比, pressed (`StockCompareButton`): the photograph's film is its argument.
    static var pressCompare: ((String) -> Void)?
}

@MainActor
enum MacStockCompareCheck {
    static let tag = "stock-compare-check"

    static func startIfAsked(model: AppServices, arguments: [String] = CommandLine.arguments) {
        guard let i = MacCheckFolder.index(of: "--stock-compare-check", in: arguments) else { return }
        let out = URL(fileURLWithPath: arguments[i + 1])
        var pictures: [URL] = []
        if let p = arguments.firstIndex(of: "--export-check-pictures") {
            pictures = arguments[(p + 1)...].prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
        }
        let exits = arguments.contains("--export-check-exit")
        // A line at a time, into the script's log: it kills a run that says nothing for four minutes.
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            let report = await run(model, out: out, pictures: pictures)
            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: out.appending(path: "report.json"))
            }
            let failures = (report["failures"] as? [String]) ?? ["no report"]
            print("\(tag): \(failures.isEmpty ? "PASS" : "FAIL (\(failures.count))") — \(out.appending(path: "report.json").path)")
            if exits {
                await model.macLibrary.host.shutdown()
                // `leave-open`: quit as ⌘Q quits, so the system keeps what it keeps of the windows.
                if arguments.contains("--stock-compare-quit"),
                   let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject {
                    app.perform(NSSelectorFromString("terminate:"), with: nil)
                    return
                }
                exit(failures.isEmpty ? 0 : 1)
            }
        }
    }

    /// Each frame's row in the browser.
    static var rows: [UUID: MacImage.ID] = [:]

    /// Another photograph on the develop page as a click on its row in the strip under the picture puts it there
    /// (`MacDevelopOpening.open` into the page's own switch), not a new page.
    static func go(_ model: AppServices, _ id: UUID) {
        let store = model.macLibrary
        guard let dev = MacShellBar.shared.develop, let row = store.images.first(where: { $0.id == rows[id] }) else {
            model.router.toDevelop(id)
            return
        }
        MacDevelopOpening.open(row, store: store, into: dev.open)
    }

    static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    static func until(_ s: Double, every ms: Int = 50, _ done: () -> Bool) async -> Bool { await MacHistoryCheck.until(s, every: ms, done) }

    static func run(_ model: AppServices, out: URL, pictures: [URL]) async -> [String: Any] {
        let fm = FileManager.default
        var failures: [String] = [], facts: [String: Any] = [:]
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures.append(what); print("\(tag): FAIL \(what)") } else { print("\(tag): ok \(what)") }
        }
        guard pictures.count >= 3 else { return ["failures": ["three pictures (--export-check-pictures)"]] }
        let work = out.appending(path: "work"), card = work.appending(path: "Card")
        try? fm.removeItem(at: work)
        try? fm.createDirectory(at: card, withIntermediateDirectories: true)
        for p in pictures { try? fm.copyItem(at: p, to: card.appending(path: p.lastPathComponent)) }
        let store = model.macLibrary
        await store.start()
        do { _ = try await store.open(card) } catch { check(false, "the folder links: \(error.localizedDescription)") }
        await store.loadAll()
        var ids: [UUID] = []
        for p in pictures {
            guard let row = store.images.first(where: { $0.fileName == p.lastPathComponent }),
                  let id = (try? await store.frames(for: [row.id], focus: nil).frames)?[row.id] else {
                return ["failures": failures + ["\(p.lastPathComponent) is a frame"]]
            }
            ids.append(id)
            rows[id] = row.id
        }
        guard let s = await MacMasksCheck.develop(model, ids[0]) else { return ["failures": failures + ["the frame opens in Develop"]] }
        let strip = model.stockPreviews.strip(for: ids[0])
        _ = await until(60, every: 200) { !strip.shown.isEmpty && strip.shown.allSatisfy { strip.state($0).image != nil } }
        await MacMasksCheck.settle(model)
        let parts = Set((FilmLabCheckArgs.value("--stock-compare-parts") ?? "plus").split(separator: ",").map(String.init))
        if parts.contains("plus") { facts["plus"] = await plus(model, s, strip: strip, check: check) }
        if parts.contains("numbers") { facts["numbers"] = await numbers(out: out, check: check) }
        if parts.contains("window") { facts["window"] = await window(model, ids: ids, out: out, check: check) }
        if parts.contains("fast") { facts["fast"] = await fast(model, ids: ids, check: check) }
        if parts.contains("leave-open") { facts["leave-open"] = await leaveOpen(model, s, check: check) }
        if parts.contains("relaunched") { facts["relaunched"] = await relaunched(check: check) }
        return ["failures": failures, "facts": facts]
    }

    // MARK: the number on a chosen card

    /// How far a drawn digit's ink is from its disc's middle, in points of a disc `size` across: drawn at 8 px a point,
    /// the dark pixels' box against the picture's middle.
    static func inkOffset<V: View>(_ view: V, size: CGFloat) -> (dx: Double, dy: Double)? {
        let renderer = ImageRenderer(content: view.frame(width: size, height: size))
        renderer.scale = 8
        guard let image = renderer.cgImage, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        let w = image.width, h = image.height, row = image.bytesPerRow, bpp = image.bitsPerPixel / 8
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            for x in 0..<w {
                let p = bytes + y * row + x * bpp
                // The digit is the dark ink on the accent's disc; the picture's corners are clear.
                let dark = Int(p[0]) + Int(p[1]) + Int(p[2]) < 150 && p[3] > 200
                if dark { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            }
        }
        guard maxX >= 0 else { return nil }
        return ((Double(minX + maxX + 1) / 2 - Double(w) / 2) / 8, (Double(minY + maxY + 1) / 2 - Double(h) / 2) / 8)
    }

    /// The number as it was until 2026-12-26: text in a frame, centred by its line box and its advance.
    struct OldNumber: View {
        let number: Int
        var size: CGFloat
        var body: some View {
            Text(verbatim: "\(number)")
                .font(.system(size: size * 0.62, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.black.opacity(0.85))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.accent))
        }
    }

    struct NewNumber: View {
        let number: Int
        var size: CGFloat
        var body: some View {
            StockCompareDigit(number: number).fill(Color.black.opacity(0.85))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.accent))
        }
    }

    static func numbers(out: URL, check: (Bool, String) -> Void) async -> [String: Any] {
        var rows: [[String: Any]] = []
        var worstOld = 0.0, worstNew = 0.0
        for size in [17.0, 18, 20, 22] as [CGFloat] {
            for n in 1...4 {
                guard let old = inkOffset(OldNumber(number: n, size: size), size: size),
                      let new = inkOffset(NewNumber(number: n, size: size), size: size) else { check(false, "the number \(n) is drawn at \(size)"); continue }
                rows.append(["size": Double(size), "number": n, "old_dx": old.dx, "old_dy": old.dy, "new_dx": new.dx, "new_dy": new.dy])
                worstOld = max(worstOld, abs(old.dx), abs(old.dy)); worstNew = max(worstNew, abs(new.dx), abs(new.dy))
                print(String(format: "\(tag): number %d at %.0f pt — was %+.2f, %+.2f pt off the disc's middle; is %+.2f, %+.2f", n, Double(size), old.dx, old.dy, new.dx, new.dy))
            }
        }
        check(worstNew <= 0.13, String(format: "every number's ink is in its disc's middle at 17, 18, 20 and 22 pt (the worst %.2f pt off; it was %.2f)", worstNew, worstOld))
        // For a look: before over after, 1–4 at each size, six times life size.
        let sheet = VStack(alignment: .leading, spacing: 10) {
            ForEach([17.0, 18, 20, 22] as [CGFloat], id: \.self) { size in
                HStack(spacing: 6) {
                    ForEach(1...4, id: \.self) { OldNumber(number: $0, size: size) }
                    Spacer().frame(width: 14)
                    ForEach(1...4, id: \.self) { NewNumber(number: $0, size: size) }
                }
            }
        }
        .padding(12).background(Color(white: 0.16))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 6
        if let image = renderer.uiImage, let png = image.pngData() { try? png.write(to: out.appending(path: "numbers-before-after.png")) }
        return ["rows": rows, "worst_old": worstOld, "worst_new": worstNew]
    }

    // MARK: the comparison's window

    static func scenes() -> Int { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.count }

    /// The comparison's window as it is drawn, to `<out>/<name>.png`.
    static func picture(_ name: String, out: URL) async {
        guard let w = StockCompareWindow.shared.window else { return }
        w.setNeedsLayout(); w.layoutIfNeeded()
        await pause(0.5)
        let image = UIGraphicsImageRenderer(bounds: w.bounds).image { _ in w.drawHierarchy(in: w.bounds, afterScreenUpdates: true) }
        try? image.pngData()?.write(to: out.appending(path: name + ".png"))
    }

    /// Every candidate's picture made, of the strip the window shows.
    static func tilesReady(_ within: Double = 90) async -> Bool {
        let compare = StockCompare.shared
        return await until(within, every: 100) {
            guard let strip = compare.source?.strip, compare.list.canOpen else { return false }
            return compare.list.films.allSatisfy { if case .ready = strip.state(StockPreviewRules.compareCard($0)) { true } else { false } }
        }
    }

    /// AppKit's window as clear as it is, read every frame for `seconds`: the way in and the way out.
    static func alphas(_ seconds: Double) async -> [Double] {
        var seen: [Double] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            seen.append(StockCompareWindow.shared.nativeAlpha ?? -1)
            try? await Task.sleep(for: .milliseconds(16))
        }
        return seen
    }

    static func window(_ model: AppServices, ids: [UUID], out: URL, check: (Bool, String) -> Void) async -> [String: Any] {
        var facts: [String: Any] = [:]
        let compare = StockCompare.shared, win = StockCompareWindow.shared
        guard let s = model.openSession(ids[0]) else { check(false, "the first photograph is open"); return [:] }
        let own = s.edit.params.filmStock
        let films = Array(model.stockPreviews.strip(for: ids[0]).filmCards.map(\.film).filter { $0 != own }.prefix(2)) + [own]
        compare.clear()
        for film in films { compare.toggle(film) }
        check(compare.list.films == films, "three films are in (\(compare.list.films))")
        guard let press = StockCompareProbe.pressCompare else { check(false, "the film header's 对比 is on the page"); return [:] }

        StockGridHeights.shared.drag(film: 420, paper: 120)
        // The main window's cards with their marks, for a look: three numbers, and a ＋ on every other card.
        await pause(0.6)
        MacWindowCapture.capture(named: "main-cards-with-marks")

        // 1. 对比: a window of its own, on its way in.
        check(scenes() == 1 && win.window == nil, "before 对比 the app has its main window alone")
        press(s.edit.params.filmStock)
        let ramp = await alphas(1.5)
        _ = await until(5) { win.window != nil && win.shown }
        check(scenes() == 2 && win.window != nil, "对比 opens a second window (\(scenes()) scenes)")
        check(compare.isOpen && win.shown, "its page is in")
        let rising = ramp.filter { $0 >= 0 }
        facts["way_in_alpha"] = rising
        check((rising.first ?? 1) < 0.2 && (rising.last ?? 0) > 0.99 && rising.contains { $0 > 0.05 && $0 < 0.95 },
              "the window fades in: clear at first, part way after, whole at the end (\(rising.prefix(24).map { String(format: "%.2f", $0) }.joined(separator: " ")))")
        if let frame = win.nativeFrame, let screen = (NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "mainScreen") as? NSObject,
           let area = (screen.value(forKey: "frame") as? NSValue)?.cgRectValue {
            check(frame.minX >= area.maxX - 30, "a check copy's window is past the screen's corner (\(frame) on \(area))")
        }
        check(await tilesReady(), "every film's picture is made in the window")
        compare.view = .sideBySide
        await picture("window-1-side-by-side", out: out)
        compare.view = .split
        _ = await tilesReady()
        await picture("window-2-split", out: out)
        compare.view = .single
        _ = await tilesReady()
        await picture("window-3-one-by-one", out: out)
        compare.view = .sideBySide

        // 2. 对比 again: the same window, no third.
        let first = win.window
        press(s.edit.params.filmStock)
        await pause(1.0)
        check(scenes() == 2 && win.window === first, "对比 pressed again brings the same window (\(scenes()) scenes)")

        // 3. Its keys are its own while it is in front, and not the main window's.
        MacHIDPost.target = nil
        StockCompareWindow.keyForCheck = false
        let mainOnes = MacShortcutRegistry.shared.registrations(of: "3")
        func command(_ input: String) -> UIKeyCommand { UIKeyCommand(title: "", action: #selector(AppDelegate.spkShortcut(_:)), input: input, modifierFlags: []) }
        MacShortcutRegistry.shared.perform(command("3"))
        await pause(0.2)
        check(compare.view == .sideBySide, "with the main window in front, 3 is not the comparison's (\(mainOnes))")
        check(!MacShortcutRegistry.shared.canPerform(command(UIKeyCommand.inputEscape)) || compare.isOpen, "nor does the main window's Esc close it")
        MacShortcutRegistry.shared.perform(command(UIKeyCommand.inputEscape))
        await pause(0.4)
        check(win.window != nil && compare.isOpen, "Esc pressed in the main window leaves the comparison open")
        StockCompareWindow.keyForCheck = true
        await pause(0.2)
        MacShortcutRegistry.shared.perform(command("3"))
        await pause(0.2)
        check(compare.view == .single && compare.list.showing == films[2], "in front, 3 shows the third film alone (\(compare.view), \(compare.list.showing ?? "-"))")
        compare.view = .sideBySide

        // 4. Another photograph, several times: the window stays, its films are none, and the films put in again are
        // made for the new photograph every time (the trap of 2026-12-23: a page that went cleared what the next asked).
        var switches: [[String: Any]] = []
        for (n, at) in [1, 2, 0, 1, 2, 0].enumerated() {
            let shape = compare.source.flatMap { src in compare.list.films.first.flatMap { src.strip.state(StockPreviewRules.compareCard($0)).image?.size } }
            go(model, ids[at])
            _ = await until(30) { compare.source?.session.frameID == ids[at] }
            await pause(0.4)
            let emptied = compare.list.films.isEmpty, open = win.window != nil && compare.isOpen && scenes() == 2
            if n == 0 { await picture("window-4-another-photo", out: out) }
            compare.takeBefore(current: compare.source?.session.edit.params.filmStock ?? "")
            let ready = await tilesReady(60)
            let now = compare.source.flatMap { src in compare.list.films.first.flatMap { src.strip.state(StockPreviewRules.compareCard($0)).image?.size } }
            switches.append(["to": at, "emptied": emptied, "open": open, "ready": ready, "shape": "\(now ?? .zero)"])
            if n >= 3 { await pause(0.1) }
            check(emptied, "switch \(n + 1): another photograph starts with no films chosen")
            check(open, "switch \(n + 1): the window stays open")
            check(ready && compare.list.films == films, "switch \(n + 1): the last photograph's films, taken in one click, are all made for this one (\(now ?? .zero), was \(shape ?? .zero))")
            if n == 0 { await picture("window-5-films-again", out: out) }
        }
        // And with no rest between them, as the arrow key held: three photographs a quarter of a second apart, then the
        // films put in on the one it stops at.
        for at in [1, 2, 0, 1] { go(model, ids[at]); await pause(0.25) }
        _ = await until(30) { compare.source?.session.frameID == ids[1] }
        check(compare.list.films.isEmpty && win.window != nil, "stepped fast through four photographs: none chosen, the window open")
        compare.takeBefore(current: compare.source?.session.edit.params.filmStock ?? "")
        check(await tilesReady(60) && compare.list.films == films, "and the films put in on the one it stopped at are all made")
        facts["switches"] = switches

        // 5. Its size is remembered: closed by Done (the way out), opened again.
        win.setNativeSize(CGSize(width: 940, height: 660))
        await pause(0.8)
        let sized = win.nativeFrame?.size ?? .zero
        await picture("window-6-smaller", out: out)
        compare.close()
        let falling = (await alphas(0.5)).filter { $0 >= 0 }
        _ = await until(5) { win.window == nil && scenes() == 1 }
        facts["way_out_alpha"] = falling
        check(falling.contains { $0 > 0.05 && $0 < 0.95 }, "Done fades the window out (\(falling.prefix(16).map { String(format: "%.2f", $0) }.joined(separator: " ")))")
        check(win.window == nil && scenes() == 1 && !compare.isOpen, "and closes it: the main window alone again (\(scenes()) scenes)")
        guard let here = compare.source?.session else { check(false, "the develop page is still there"); return facts }
        check(compare.list.films == films, "the films stay chosen for this photograph")
        press(here.edit.params.filmStock)
        _ = await until(5) { win.window != nil && win.shown }
        await pause(0.6)
        check(win.nativeFrame.map { abs($0.width - sized.width) < 1 && abs($0.height - sized.height) < 1 } == true,
              "opened again, the window is the size it was left (\(win.nativeFrame?.size ?? .zero) for \(sized))")

        // 6. Esc in the window closes it.
        StockCompareWindow.keyForCheck = true
        await pause(0.2)
        check(MacShortcutRegistry.shared.canPerform(command(UIKeyCommand.inputEscape)), "Esc is the window's while it is in front")
        MacShortcutRegistry.shared.perform(command(UIKeyCommand.inputEscape))
        _ = await until(5) { win.window == nil && scenes() == 1 }
        check(win.window == nil && scenes() == 1, "Esc closes the window")
        StockCompareWindow.keyForCheck = false

        // 7. Use This: the film on the photograph, the window gone.
        press(here.edit.params.filmStock)
        _ = await until(5) { win.window != nil && win.shown }
        _ = await tilesReady()
        StockCompareWindow.keyForCheck = true
        let other = films.first { $0 != here.edit.params.filmStock } ?? films[0]
        compare.show(other)
        compare.view = .single
        await pause(0.4)
        MacShortcutRegistry.shared.perform(command("\r"))
        _ = await until(5) { win.window == nil && scenes() == 1 }
        check(here.edit.params.filmStock == other, "Use This puts the film on the photograph (\(here.edit.params.filmStock))")
        check(win.window == nil && scenes() == 1, "and closes the window: the main window is the one left")
        StockCompareWindow.keyForCheck = false
        compare.view = .sideBySide

        // 8. The system's own close (⌘W, the red button: the scene let go of from outside the page).
        press(here.edit.params.filmStock)
        _ = await until(5) { win.window != nil && win.shown }
        if let scene = win.window?.windowScene {
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil, errorHandler: nil)
        }
        _ = await until(5) { win.window == nil && scenes() == 1 }
        check(win.window == nil && !compare.isOpen && scenes() == 1, "closed as ⌘W closes it, the comparison knows it is gone")

        // 9. The develop page left for the Library: the window closes.
        press(here.edit.params.filmStock)
        _ = await until(5) { win.window != nil && win.shown }
        model.router.home()
        _ = await until(8) { win.window == nil && scenes() == 1 }
        check(win.window == nil && scenes() == 1, "leaving the develop page closes the window")

        // 10. Saved sets: kept under a name, across a relaunch (the defaults), applied in one click on another photograph,
        // renamed, deleted; a film that is gone is said.
        guard let back = await MacMasksCheck.develop(model, ids[0]) else { check(false, "the photograph opens again"); return facts }
        _ = await until(10) { compare.source?.session === back }
        compare.clear()
        for film in films { compare.toggle(film) }
        compare.save(as: "  Evening three ")
        let kept = StockCompareSets(data: UserDefaults.standard.data(forKey: StockCompare.setsKey))
        check(kept.sets.map(\.name) == ["Evening three"] && kept.sets.first?.films.map(\.id) == films,
              "a set saved is on disk under its name, cleaned (\(kept.sets.map(\.name)))")
        go(model, ids[1])
        _ = await until(30) { compare.source?.session.frameID == ids[1] }
        await pause(0.3)
        check(compare.list.films.isEmpty, "another photograph: none chosen")
        if let id = compare.sets.sets.first?.id {
            compare.apply(id, current: compare.source?.session.edit.params.filmStock ?? "")
            check(compare.list.films == films && compare.notice == nil, "the saved set applied in one click (\(compare.list.films))")
            compare.rename(id, to: "Night")
            check(compare.sets.sets.first?.name == "Night", "renamed")
        }
        if let gone = compare.keep("Old favourites", films: [.init(id: films[0], name: "A"), .init(id: "no_such_film_2019", name: "Agfa Ultra 50"), .init(id: films[1], name: "B")]) {
            compare.apply(gone, current: "")
            check(compare.list.films == [films[0], films[1]] && compare.notice?.message.contains("Agfa Ultra 50") == true,
                  "a set with a film that is gone puts the others in and says which is gone (\(compare.notice?.message ?? "nothing said"))")
            facts["missing_notice"] = [compare.notice?.title ?? "", compare.notice?.message ?? ""]
            compare.notice = nil
            compare.delete(gone)
        }
        check(compare.sets.sets.map(\.name) == ["Night"], "deleted (\(compare.sets.sets.map(\.name)))")
        check(StockCompareSets(data: UserDefaults.standard.data(forKey: StockCompare.setsKey)).sets.map(\.name) == ["Night"], "and on disk the same")
        return facts
    }

    /// Why the tiles are not made: what the window's strip is asked for and shows.
    static func why(_ model: AppServices) -> String {
        let compare = StockCompare.shared
        guard let source = compare.source else { return "no source" }
        let strip = source.strip, id = source.session.frameID
        let states = compare.list.films.map { f -> String in
            switch strip.state(StockPreviewRules.compareCard(f)) {
            case .ready: "ready"
            case .rendering(let p): p == nil ? "rendering" : "rendering(old)"
            case .failed: "failed"
            }
        }
        let cards = strip.shown.map { strip.state($0).image != nil }
        return "the strip is its frame's: \(model.stockPreviews.holds(strip)); frame \(id.uuidString.prefix(4)) strip frame \(strip.frameID.uuidString.prefix(4)); compared \(strip.compared.count) \(states); "
            + "its film cards \(cards.filter { $0 }.count)/\(cards.count) made; session held \(source.session.isHeld), developed \(source.session.developed != nil); "
            + "page's session same \(model.openSession(id) === source.session); jobs \(model.scheduler.snapshots.count); scene \(model.scheduler.frontend.scene)"
    }

    /// Photographs stepped through with no rest, the window open: the films put in where it stops are made, each time.
    static func fast(_ model: AppServices, ids: [UUID], check: (Bool, String) -> Void) async -> [String: Any] {
        let compare = StockCompare.shared, win = StockCompareWindow.shared
        // From the Library, as the window's part leaves another photograph open.
        model.router.home()
        await pause(1.0)
        guard let s = await MacMasksCheck.develop(model, ids[0]) else { check(false, "the first photograph opens"); return [:] }
        _ = await until(10) { compare.source?.session === s && StockCompareProbe.pressCompare != nil }
        guard let press = StockCompareProbe.pressCompare else { check(false, "the film header's 对比 is on the page"); return [:] }
        let own = s.edit.params.filmStock
        let films = Array(StockPreviewRules.filmStrip().map(\.film).filter { $0 != own }.prefix(2)) + [own]
        compare.clear()
        for film in films { compare.toggle(film) }
        press(own)
        _ = await until(5) { win.window != nil && win.shown }
        check(await tilesReady(), "the films are made on the first photograph")
        var rows: [String] = []
        for (round, gap) in [0.6, 0.25, 0.25, 0.12, 0.12, 0.05].enumerated() {
            let order = round % 2 == 0 ? [1, 2, 0, 1] : [2, 0, 1, 2, 0]
            for at in order { go(model, ids[at]); await pause(gap) }
            let stop = ids[order.last!]
            _ = await until(30) { compare.source?.session.frameID == stop }
            await pause(0.3)
            compare.takeBefore(current: compare.source?.session.edit.params.filmStock ?? "")
            let ready = await tilesReady(45)
            rows.append("\(gap) s: \(ready)")
            check(ready && compare.list.films == films, "round \(round + 1), \(order.count) photographs \(gap) s apart: the films put in where it stops are all made\(ready ? "" : " — " + why(model))")
        }
        compare.close()
        _ = await until(5) { win.window == nil }
        return ["rounds": rows]
    }

    // MARK: a relaunch

    /// The first of two launches: the comparison's window left open as the app is quit.
    static func leaveOpen(_ model: AppServices, _ s: OpenFrameSession, check: (Bool, String) -> Void) async -> [String: Any] {
        let compare = StockCompare.shared, win = StockCompareWindow.shared
        let films = Array(model.stockPreviews.strip(for: s.frameID).filmCards.map(\.film).prefix(3))
        compare.clear()
        for film in films { compare.toggle(film) }
        StockCompareProbe.pressCompare?(s.edit.params.filmStock)
        _ = await until(5) { win.window != nil && win.shown }
        check(win.window != nil && scenes() == 2, "the window is open as the app quits (\(scenes()) scenes)")
        compare.save(as: "Kept across a launch")
        UserDefaults.standard.synchronize()
        return ["sessions": UIApplication.shared.openSessions.count]
    }

    /// The second: no window but the main one, and the saved set is there.
    static func relaunched(check: (Bool, String) -> Void) async -> [String: Any] {
        await pause(3)
        check(scenes() == 1 && StockCompareWindow.shared.window == nil, "after a relaunch there is the main window alone (\(scenes()) scenes, \(UIApplication.shared.openSessions.count) sessions)")
        check(StockCompare.shared.sets.sets.map(\.name) == ["Kept across a launch"], "the saved set is still there (\(StockCompare.shared.sets.sets.map(\.name)))")
        return ["scenes": scenes(), "sessions": UIApplication.shared.openSessions.count]
    }

    // MARK: the ＋ on a card

    /// Where a film card's ＋ is in the window: its disc's middle, and a point of the page there (`StockCompareMark`:
    /// the disc 4 in from the picture's left and 4 up from its foot).
    static func mark(_ film: String, cell: CGFloat, imageHeight: CGFloat) -> (centre: CGPoint, point: CGFloat)? {
        guard let r = StockCompareProbe.cells[film], r.width > 0 else { return nil }
        let k = r.width / cell, half = StockCompareMark.disc / 2 + StockCompareMark.inset
        return (CGPoint(x: r.minX + half * k, y: r.minY + (imageHeight - half) * k), k)
    }

    static func plus(_ model: AppServices, _ s: OpenFrameSession, strip: StockStrip, check: (Bool, String) -> Void) async -> [String: Any] {
        let compare = StockCompare.shared
        // Three rows of cards in the film's strip, so there are cards to press.
        StockGridHeights.shared.drag(film: 420, paper: 120)
        await pause(1.0)
        _ = await until(60, every: 200) { !strip.shown.isEmpty && strip.shown.allSatisfy { strip.state($0).image != nil } }
        await MacMasksCheck.settle(model)
        let laid = MacStockGridCheck.laid(film: strip.filmCards, paper: StockPreviewRules.paperShelf(under: s.edit.params.filmStock))
        guard let grid = laid.film else { check(false, "the film's grid is on the page"); return [:] }
        let width = Double(grid.view.bounds.width)
        let cell = CGFloat(StockGridRule.cell(width: width)), imageHeight = CGFloat(StockGridRule.imageHeight(width: width))
        // The cards on screen that are not the photograph's own film, whole inside the strip's window.
        func onScreen() -> [String] {
            strip.shown.filter { $0.strip == .film && $0.film != s.edit.params.filmStock }.map(\.film).filter { film in
                guard let m = mark(film, cell: cell, imageHeight: imageHeight) else { return false }
                // Clear of the maker's name held at the strip's top, which takes the presses under it (the grid's rule),
                // and of the strip's foot.
                return m.centre.y - 62 * m.point > grid.frame.minY && m.centre.y + 30 * m.point < grid.frame.maxY
            }
        }
        var rows: [[String: Any]] = []
        var facts_note = ""
        var map: [String] = []
        var counts: [String: [String: Int]] = [:]
        /// One press `dx`, `dy` page points from the ＋'s middle, on a card not yet in: what it did. `shown`: the ＋ is
        /// on the card as under a pointer (`StockCompareProbe.forced`); false: the press comes with no hover before it.
        func press(_ film: String, dx: CGFloat, dy: CGFloat, how: String, shown: Bool = true, busy: Bool = false, quiet: Bool = false) async {
            guard let m = mark(film, cell: cell, imageHeight: imageHeight) else { return }
            let p = CGPoint(x: m.centre.x + dx * m.point, y: m.centre.y + dy * m.point)
            let before = s.edit.params.filmStock
            StockCompareProbe.forced.film = shown ? film : nil
            await pause(quiet ? 0.05 : 0.15)
            let rendering = (strip.filmCards.first { $0.film == film }.map { strip.state($0).isRendering } ?? false)
            _ = await MacHIDPost.press(p)
            await pause(0.25)
            let added = compare.list.contains(film), picked = s.edit.params.filmStock != before
            let did = added ? "added" : picked ? "picked" : "nothing"
            rows.append(["film": film, "dx": Double(dx), "dy": Double(dy), "how": how, "did": did])
            counts[how, default: [:]][did, default: 0] += 1
            if !quiet { print("\(tag): plus \(how) \(film) at \(dx),\(dy)\(busy ? " (its picture being made: \(rendering))" : "") → \(did)") }
            StockCompareProbe.forced.film = nil
            // As it was, for the next press: out of the comparison, the photograph's film back.
            if added { compare.toggle(film) }
            if picked {
                s.change { $0.params.load(film: before) }
                if quiet { await pause(0.3) } else { _ = await MacMasksCheck.developed(s, model, from: nil) }
            }
        }
        let films = onScreen()
        if let f = films.first, let r = StockCompareProbe.cells[f], let m = mark(f, cell: cell, imageHeight: imageHeight) {
            print("\(tag): geometry — grid frame \(grid.frame) bounds \(grid.view.bounds.size) factor \(grid.frame.width / grid.view.bounds.width); cell \(f) \(r) of \(cell) pt, image \(imageHeight), k \(m.point), ＋ at \(m.centre)")
        }
        guard films.count >= 4 else { check(false, "four film cards on screen to press (\(films.count))"); return [:] }
        // 0. Where a press takes the ＋, point by point: every 3 pt across 15 pt each way of its middle, on one card.
        // "+": the film went in; "x": the card was chosen instead; ".": nothing.
        if let film = films.first {
            if let wait = FilmLabCheckArgs.value("--stock-compare-wait").flatMap(Double.init) { await pause(wait) }
            var lines: [String] = []
            for dy in stride(from: -15.0, through: 15.0, by: 3) {
                var line = ""
                for dx in stride(from: -15.0, through: 15.0, by: 3) {
                    await press(film, dx: CGFloat(dx), dy: CGFloat(dy), how: "map", quiet: true)
                    line += rows.last?["did"] as? String == "added" ? "+" : rows.last?["did"] as? String == "picked" ? "x" : "."
                }
                lines.append(line)
                print("\(tag): map \(String(format: "%+5.1f", dy))  \(line)")
            }
            map = lines
        }
        // 1. The middle of the ＋.
        for film in films.prefix(6) { await press(film, dx: 0, dy: 0, how: "middle") }
        // 2. Off the middle: inside the disc near its edge, in its square's corners, just outside the disc.
        let offsets: [(CGFloat, CGFloat, String)] = [(7, 0, "edge"), (-7, 0, "edge"), (0, 7, "edge"), (0, -7, "edge"),
                                                     (8.5, 8.5, "corner"), (-8.5, 8.5, "corner"), (8.5, -8.5, "corner"), (-8.5, -8.5, "corner"),
                                                     (12, 0, "2 pt outside"), (0, -12, "2 pt outside"), (-12, 0, "2 pt outside"), (0, 12, "2 pt outside")]
        for (i, o) in offsets.enumerated() { await press(films[i % films.count], dx: o.0, dy: o.1, how: o.2) }
        // 3. While the cards' pictures are being made again (the photograph a third of a stop brighter): the card under
        // the ＋ is drawn again as its picture arrives.
        s.change { $0.params.exposureCompensationEV += 0.33 }
        var busy = 0
        for _ in 0..<4 {
            _ = await until(3, every: 10) { films.contains { f in strip.filmCards.first { $0.film == f }.map { strip.state($0).isRendering } ?? false } }
            guard let film = films.first(where: { f in strip.filmCards.first { $0.film == f }.map { strip.state($0).isRendering } ?? false }) else { break }
            busy += 1
            await press(film, dx: 0, dy: 0, how: "while made", busy: true)
        }
        await MacMasksCheck.settle(model)
        // 4. No ＋ on the card (its hover not on, as when the wheel has just brought it under a pointer that did not move).
        for film in films.prefix(4) { await press(film, dx: 0, dy: 0, how: "no ＋ shown", shown: false) }
        // The whole corner is the ＋'s: the zone's every point, and nothing but the card past it.
        let inside = map.joined().filter { $0 == "+" }.count
        check(map.count == 11 && inside >= 80, "every press in the ＋'s corner puts the film in (\(inside) of the map's points; none chose the card inside it)")
        check(counts["middle"]?["added"] == 6, "the ＋ pressed at its middle puts the film in, six cards of six (\(counts["middle"] ?? [:]))")
        check((counts["edge"]?["added"] ?? 0) == 4, "pressed 7 pt off its middle (\(counts["edge"] ?? [:]))")
        check((counts["corner"]?["added"] ?? 0) == 4, "pressed in its square's corners (\(counts["corner"] ?? [:]))")
        check((counts["2 pt outside"]?["added"] ?? 0) == 4, "pressed 2 pt outside its disc, the film goes in and the photograph's is not changed (\(counts["2 pt outside"] ?? [:]))")
        check(busy == 0 || (counts["while made"]?["added"] ?? 0) == busy, "pressed while the cards' pictures are made again (\(counts["while made"] ?? [:]) of \(busy))")
        facts_note = "no ＋ shown: \(counts["no ＋ shown"] ?? [:])"
        print("\(tag): \(facts_note)")
        return ["presses": rows, "counts": counts, "note": facts_note, "map": map]
    }
}
#endif
