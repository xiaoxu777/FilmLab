//  FilmLabPersonalizeCheck.swift — screenshot launch arguments, in Debug and Release.
//
//  With --develop --frame NAME --filmlab-mode personalize:
//    --filmlab-edge "format=135;turn=across;numbers=reroll;camera=reroll;mode=strip"
//    --filmlab-edge off
//      format: FilmEdgeFormat.rawValue (135, 120_645, 8_super, 135_xpan, ...).
//      turn: across | upright | auto (forget the explicit orientation; follow the photo).
//      mode: strip | thin. Unknown keys/values are ignored; omitted fields stay as kept.
//      scan: clean | natural | strong (also writes that preset's fog and spool leaks).
//    --filmlab-open edge | edge-detail | edge-roll | date | mark   (edge-roll: 普通版's hole colour and edge number card)
//    --filmlab-edge also takes holes=white|black, tint=#RRGGBB, number=0|N and film=off (N brought into the roll's range)
//      Expand and scroll to the section without changing its switch. edge-detail opens More details in 专业.
//    --filmlab-mark "text=Your name;style=print;face=Baskerville;shadow=on"
//      style: hand | print (default print); face: any installed PostScript name; shadow: on | off.
//      Add show=controls to scroll to placement and shadow controls after the mark is ready.
//    --filmlab-mark "style=hand;text=" opens an empty handwriting draft (neutral samples; no PNG saved).
//    --filmlab-font-picker "签名"   (open the preview list with these words)
//    --filmlab-signature-image /path/to/signature.jpg [--filmlab-signature-use]
//      Load the picture into Signature; optionally save it through the ordinary watermark library.
//    --filmlab-signature-pad opens the empty import sheet (legacy spelling).
//  With --develop --frame NAME --filmlab-mode grade, in 专业 (filmlab.showAdvanced):
//    --filmlab-grade-tab effects --filmlab-grade-open format
//  With --develop --frame NAME --filmlab-mode personalize:
//    --filmlab-personalize-toggle ID:ON_AT[:OFF_AT]
//      ID: edge | date | mark. Times are finite seconds after the column appears: 0 <= ON_AT < OFF_AT.
//      OFF_AT is optional. Sets the header switch's actual Binding on, then optionally off; once per process.
//      No --filmlab-edge is needed. An empty watermark library opens typing, just like clicking its switch.
//      Keep the column visible and the frame open. Omit --filmlab-open/walk to see the body unfold and fold.
//    --filmlab-personalize-walk ROW,WAIT,GAP,COUNT
//      ROW: view | scan | filter | holes | textstyle; WAIT >= 0, GAP > 0.1, COUNT > 0.
//      Starts when that row is mounted, waits WAIT seconds, then cycles its actual segmented Binding.
//      Use --filmlab-edge "format=135;mode=thin" for view/scan; add --filmlab-open edge-detail in 专业 for holes.
//      For textstyle use --filmlab-mark "text=Walk;style=print" --filmlab-open mark.
//      Keep the column visible and the frame open; one row/walk per process, in Debug and Release.
//      Buffers all measurements; writes ~/Library/Logs/FilmLab-personalize-walk.txt only after the last window.
//      Preview completion is not sampled: the control's Binding has no per-request completion token.
//  Edge/text edits use the ordinary session history and persistence: launch in a scratch home/catalog.
//  No argument means no action. Each edit/presentation is consumed once per process, never once per view.

import CoreGraphics
import Foundation
import SwiftUI
import UIKit

// The app's no-argument entry forwards to its ordinary launch, so the proof can observe
// the opened session in any Develop mode, including frames without a personalization panel.
extension AppServices {
    static func launch() -> AppServices {
        var args = CommandLine.arguments
        let flags = ["--filmlab-edge-batch-proof", "--filmlab-edge-only-proof"]
        guard FilmLabCheckCopy.isOne, let flag = flags.first(where: args.contains) else { return launch(arguments: args) }
        FilmLabPersonalizeEdgeOnlyProof.guardExit()
        guard let dir = FilmLabCheckArgs.value(flag), !dir.isEmpty, !dir.hasPrefix("--") else {
            FileHandle.standardError.write(Data(("Supply an output directory for " + flag + ".\n").utf8))
            exit(EXIT_FAILURE)
        }
        let output = FilmLabPersonalizeEdgeOnlyProof.output(dir)
        // Only the proof opens a frame, after checking where that catalog keeps its previews.
        args.removeAll { $0 == "--develop" }
        if let i = args.firstIndex(of: "--frame") { args.removeSubrange(i..<min(args.count, i + 2)) }
        let model = launch(arguments: args)
        if flag == "--filmlab-edge-batch-proof" { FilmLabPersonalizeEdgeBatchProof.start(model, output: output) }
        else { FilmLabPersonalizeEdgeOnlyProof.start(model, output: output) }
        return model
    }
}

@MainActor
enum FilmLabPersonalizeCheck {
    enum Section: String { case edge, edgeDetail = "edge-detail", edgeRoll = "edge-roll", date, mark }
    enum Action: Hashable { case edge, mark, scroll, signature, fontPicker, signatureUse }
    private static var consumed: Set<Action> = []

    static let edge = FilmLabCheckCopy.isOne ? FilmLabCheckArgs.value("--filmlab-edge") : nil
    static let edgeFields = fields(edge)
    static let open = FilmLabCheckArgs.value("--filmlab-open").flatMap(Section.init(rawValue:))
    static let markFields = fields(FilmLabCheckArgs.value("--filmlab-mark"))
    static let markControls = markFields["show"] == "controls"
    static var markReady = false
    static let mark: FilmLabTextRecipe? = {
        let f = markFields
        guard let text = f["text"] else { return nil }
        let style = f["style"].flatMap(FilmLabTextStyle.init(rawValue:)) ?? .print
        return FilmLabTextRecipe(text: text, style: style,
                                 postScriptName: f["face"] ?? (style == .hand ? FilmLabHandwriting.faces[0].id : nil))
    }()
    static let fontPicker = FilmLabCheckArgs.value("--filmlab-font-picker")
    static let markShadow: Bool? = markFields["shadow"].flatMap {
        $0 == "on" ? true : ($0 == "off" ? false : nil)
    }
    static let signatureImage = FilmLabCheckArgs.value("--filmlab-signature-image")
    static let signatureUse = CommandLine.arguments.contains("--filmlab-signature-use")
    static let signaturePad = signatureImage != nil || CommandLine.arguments.contains("--filmlab-signature-pad")
    static let gradeTab = FilmLabCheckArgs.value("--filmlab-grade-tab") == "effects" ? FilmLabGradeTab.effects : nil
    static let gradeFormat = FilmLabCheckArgs.value("--filmlab-grade-open") == "format"

    static var scrollTarget: String? {
        if let walk { return "filmlab.personalize.walk." + walk.row }
        if markControls, mark?.text.isEmpty != true { return "watermark-controls" }
        // A pad must have its section in view even when no --filmlab-open was given.
        if signaturePad || fontPicker != nil || mark != nil { return "watermark" }
        switch open {
        case .edgeRoll: return "filmlab.personalize.edge.roll"
        case .edge, .edgeDetail: return "film-edge"
        case .date: return "date-back"
        case .mark: return "watermark"
        case nil: return nil
        }
    }

    static func expands(_ id: String) -> Bool {
        if let walk, id == (walk.row == "textstyle" ? "watermark" : "film-edge") { return true }
        if signaturePad || fontPicker != nil || mark != nil || markControls, id == "watermark" { return true }
        switch open {
        case .edge, .edgeDetail, .edgeRoll: return id == "film-edge"
        case .date: return id == "date-back"
        case .mark: return id == "watermark"
        case nil: return false
        }
    }

    static func consume(_ action: Action) -> Bool { consumed.insert(action).inserted }

    /// Split only the first '=': spaces, Unicode and '=' inside text survive shell quoting.
    private static func fields(_ argument: String?) -> [String: String] {
        var result: [String: String] = [:]
        for part in (argument ?? "").split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            result[String(pair[0]).trimmingCharacters(in: .whitespacesAndNewlines)] =
                String(pair[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    /// The column is installed with the frame's session; let the page's open() and first layout finish first.
    static func settle(_ session: OpenFrameSession, frameID: LibraryFrame.ID,
                       developedWith model: AppServices? = nil, waitForMark: Bool = true) async -> Bool {
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return false }
        // The column's scroll task can outrun font activation and the worker baking a text PNG. Wait for the
        // controls before its second layout settle; the watermark task itself opts out to avoid waiting on itself.
        if markControls || walk?.row == "textstyle", mark != nil, waitForMark {
            for _ in 0..<100 where !markReady {
                guard !Task.isCancelled, session.frame?.id == frameID, !session.exportHolds() else { return false }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            guard markReady else { return false }
        }
        guard let model else {
            return !Task.isCancelled && session.frame?.id == frameID && !session.exportHolds()
        }
        // Opt-in for timing probes: the same open-page condition as the other
        // checks, also held quiet across the session's film-side debounce. Keep
        // this helper available in Release; MacMasksCheck is DEBUG-only.
        let deadline = Date().addingTimeInterval(90)
        var quietSince: Date?
        while Date() < deadline {
            guard !Task.isCancelled, session.frame?.id == frameID, !session.exportHolds(),
                  model.openSession(frameID) === session else { return false }
            let current = !session.historyLoading && session.developed != nil && session.developedCGImage != nil
                && !session.isCatchingUp && model.scheduler.snapshot(frameID: frameID, where: { $0.kind.isCanvas }) == nil
            if current {
                if let quietSince, Date().timeIntervalSince(quietSince) >= 0.3 { return true }
                if quietSince == nil { quietSince = Date() }
            } else { quietSince = nil }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return false
    }

    static func applyEdge(_ session: OpenFrameSession, frame: LibraryFrame, body: Int) async {
        guard FilmLabCheckCopy.isOne, edge != nil else { return }
        walkTrace("edge setup start consumed=\(consumed.contains(.edge))")
        defer { walkTrace("edge setup end cancelled=\(Task.isCancelled) consumed=\(consumed.contains(.edge))") }
        guard await settle(session, frameID: frame.id),
              (session.edit.appliesFilm || frame.allowsEdgeOnly), frame.pair == nil, session.pair == nil, consume(.edge) else { return }
        let aspect = frame.originalSize.aspect
        let shownAspect = session.edit.geometry.quarterTurns % 2 == 0 ? aspect : 1 / max(aspect, 0.0001)
        session.change { edit in
            if edgeFields["film"] == "off", frame.allowsEdgeOnly { edit.setAppliesFilm(false) }
            FilmLabEdgeSection.setFilmEdge(edge != "off", in: &edit, pictureAspect: shownAspect, body: body)
            guard edge != "off" else { return }
            if let raw = edgeFields["format"], let format = FilmEdgeFormat(rawValue: raw) {
                FilmLabEdgeSection.pick(format, in: &edit, pictureAspect: shownAspect)
            }
            if let turn = edgeFields["turn"], turn == "auto" || FilmEdgeOrientation(rawValue: turn) != nil {
                edit = FilmLabEdgeSection.oriented(edit, to: FilmEdgeOrientation(rawValue: turn),
                                                  source: CGSize(width: frame.originalSize.width, height: frame.originalSize.height))
            }
            if edgeFields["numbers"] == "reroll" { FilmLabEdgeSection.rollNumbers(in: &edit) }
            if edgeFields["camera"] == "reroll" { FilmLabEdgeSection.rollBody(in: &edit) }
            // round 9: 普通版's hole colour and edge number (holes=white|black; number=0|N).
            if let holes = edgeFields["holes"].flatMap(FilmEdgeHoles.init(rawValue:)) { edit.filmEdge.holes = holes }
            if let fit = edgeFields["fit"].flatMap(EdgeOnlyFit.init(rawValue:)) { edit.filmEdge.edgeOnlyFit = fit }
            if let tint = edgeFields["tint"] { edit.filmEdge.holesTint = tint.isEmpty ? nil : tint.uppercased() }
            if let text = edgeFields["number"] {
                let roll = edit.filmEdge.roll(stockID: edit.params.filmStock)
                if let p = roll.position(for: text) { roll.set(p, on: &edit.filmEdge) }
                else if let n = Int(text) {
                    edit.filmEdge.frameNumber = FilmEdgeSettings.kept(n, on: edit.filmEdge.format)
                    edit.filmEdge.halfA = false
                }
            }
            if let scan = edgeFields["scan"].flatMap(FilmEdgeScan.init(rawValue:)) { edit.filmEdge.chooseScan(scan) }
            switch edgeFields["mode"] {
            case "strip": edit.filmEdge.mode = .strip
            case "thin": edit.filmEdge.mode = .filed
            default: break
            }
        }
    }
}

// Installed on the section, outside its folded body: the edge can start off. Assign the exact
// Binding handed to the header's SpkToggle, retaining its setter's animation/history and the
// header/column's value-scoped springs, without a second edit path or an extra transaction.
extension FilmLabPersonalizeCheck {
    private struct Toggle {
        let id: String
        let onAt: Double
        let offAt: Double?
    }
    private static let toggle: Toggle? = {
        guard let parts = FilmLabCheckArgs.value("--filmlab-personalize-toggle")?
            .split(separator: ":", omittingEmptySubsequences: false),
              parts.count == 2 || parts.count == 3,
              let id = ["edge": "film-edge", "date": "date-back", "mark": "watermark"][String(parts[0])],
              let onAt = Double(parts[1]), onAt.isFinite, onAt >= 0 else { return nil }
        var offAt: Double?
        if parts.count == 3 {
            guard let value = Double(parts[2]), value.isFinite, value > onAt else { return nil }
            offAt = value
        }
        return Toggle(id: id, onAt: onAt, offAt: offAt)
    }()
    private static var columnAppearedAt: Double?
    private static var toggled = false

    static func columnAppeared() {
        guard toggle != nil, columnAppearedAt == nil else { return }
        columnAppearedAt = CACurrentMediaTime()
    }

    static func runToggle(id: String, selection: Binding<Bool>, enabled: Bool) async {
        guard let toggle, toggle.id == id, !toggled, enabled else { return }
        toggled = true
        // A child's task can be scheduled before its column's onAppear. Keep the clock
        // anchored to the column, rather than silently losing the request in that order.
        while columnAppearedAt == nil {
            do { try await Task.sleep(for: .milliseconds(1)) } catch { return }
            guard !Task.isCancelled else { return }
        }
        guard let appearedAt = columnAppearedAt else { return }
        do { try await Task.sleep(for: .seconds(max(0, appearedAt + toggle.onAt - CACurrentMediaTime()))) }
        catch { return }
        guard !Task.isCancelled else { return }
        if !selection.wrappedValue { selection.wrappedValue = true }
        guard let offAt = toggle.offAt else { return }
        // Both deadlines refer to appearance; time spent in the on action does not extend OFF_AT.
        do { try await Task.sleep(for: .seconds(max(0, appearedAt + offAt - CACurrentMediaTime()))) }
        catch { return }
        guard !Task.isCancelled else { return }
        if selection.wrappedValue { selection.wrappedValue = false }
    }
}

// Task A's date checks are separate from the watermark argument parser above.
// --filmlab-date "face=dots;corner=bl;size=1.2;brightness=1.5" (stored camera corner)
// --filmlab-date-position: scroll to the large picker, enabling the date if supported.
// --filmlab-date-sweep size|brightness|size-direct|brightness-direct: 61 steps on stdout.
// Add --filmlab-open date for section screenshots; format remains --filmlab-edge "format=120_645".
// These edit the ordinary session: use a scratch catalog, as with the existing edge checks.
extension FilmLabPersonalizeCheck {
    static let dateFields = fields(FilmLabCheckArgs.value("--filmlab-date"))
    static let datePosition = CommandLine.arguments.contains("--filmlab-date-position")
    static let dateSweep = FilmLabCheckArgs.value("--filmlab-date-sweep")
    private static var dateApplied = false
    private static var dateSwept = false

    static func consumeDateSweep() -> Bool {
        guard !dateSwept else { return false }
        dateSwept = true
        return true
    }

    static func applyDate(_ session: OpenFrameSession, frame: LibraryFrame) async {
        guard !dateFields.isEmpty || datePosition || dateSweep != nil else { return }
        // Edge setup is another task on the column. Let its 300 ms settle and edit
        // complete before deciding what date face the newly chosen camera supports.
        guard await settle(session, frameID: frame.id), await settle(session, frameID: frame.id),
              !dateApplied, session.edit.appliesFilm, frame.pair == nil, session.pair == nil else { return }
        dateApplied = true
        session.change { edit in
            if let face = dateFields["face"].flatMap(DateBackFace.init(rawValue:)),
               DateBackFace.offered.contains(face), edit.dateBack.prints(face, filmEdge: edit.filmEdge) {
                edit.dateBack.style = face
            } else if !edit.dateBack.prints(edit.dateBack.style, filmEdge: edit.filmEdge),
                      let first = DateBackFace.offered.first(where: { edit.dateBack.prints($0, filmEdge: edit.filmEdge) }) {
                edit.dateBack.style = first
            }
            edit.dateBack.active = dateFields["active"] != "off" && edit.dateBack.prints(edit.dateBack.style, filmEdge: edit.filmEdge)
            if datePosition || dateFields["corner"] != nil { edit.dateBack.placement = .frame }
            if let corner = dateFields["corner"].flatMap(DateBackCorner.init(rawValue:)),
               FilmEdgeOptions.corner(edit.dateBack, edit.filmEdge) { edit.dateBack.corner = corner }
            if let size = dateFields["size"].flatMap(Double.init) { edit.dateBack.size = min(max(size, 0.4), 3) }
            if let brightness = dateFields["brightness"].flatMap(Double.init) { edit.dateBack.brightness = min(max(brightness, 1), 3) }
        }
    }
}

// The opt-in row lives on SegmentedSwitch, so the walk invokes its actual Binding (including
// draft writeback and text/font preparation), never a second implementation of a control's setter.
extension FilmLabPersonalizeCheck {
    private struct Walk {
        let row: String
        let wait: Double
        let gap: Double
        let count: Int
    }
    /// The walk is of the format filter, which stands with every format (`FilmLabEdgeSection.formats`).
    static var walksFilter: Bool { walk?.row == "filter" }
    private static let walk: Walk? = {
        guard let parts = FilmLabCheckArgs.value("--filmlab-personalize-walk")?.split(separator: ","),
              parts.count == 4, ["view", "scan", "filter", "holes", "textstyle"].contains(String(parts[0])),
              let wait = Double(parts[1]), wait.isFinite, wait >= 0,
              let gap = Double(parts[2]), gap.isFinite, gap > 0.1,
              let count = Int(parts[3]), count > 0 else { return nil }
        return Walk(row: String(parts[0]), wait: wait, gap: gap, count: count)
    }()
    private static var walked = false
    private static var walking = false

    /// Temporary lifecycle diagnostics, including malformed arguments that never produce a Walk.
    /// Do not log individual samples inside the measured windows.
    static func walkTrace(_ message: @autoclosure () -> String) {
        guard FilmLabCheckArgs.value("--filmlab-personalize-walk") != nil else { return }
        NSLog("[filmlab-walk-life] t=%.6f %@", CACurrentMediaTime(), message())
    }

    static func runWalk<Option: Hashable>(row: String, options: [Option], selection: Binding<Option>, reduce: Bool) async {
        walkTrace("walk task row=\(row) requested=\(walk?.row ?? "invalid") options=\(options.count) walking=\(walking) walked=\(walked) cancelled=\(Task.isCancelled)")
        guard let walk, walk.row == row, options.count > 1 else {
            walkTrace("walk skip row=\(row) reason=argument-or-options")
            return
        }
        // A remounted row can start BEFORE the cancelled predecessor resumes its defer.
        // Returning on the predecessor's reservation loses this sole appearance forever.
        // Wait with the new view-owned task; never detach a Binding from its row's lifetime.
        if walking { walkTrace("walk handoff wait row=\(row)") }
        while walking {
            do { try await Task.sleep(for: .milliseconds(1)) }
            catch { walkTrace("walk handoff cancelled row=\(row)"); return }
        }
        guard !Task.isCancelled, !walked else {
            walkTrace("walk skip row=\(row) reason=cancelled-or-completed")
            return
        }
        walking = true
        var finished = false
        var phase = "wait"
        defer {
            walking = false
            walkTrace("walk end row=\(row) phase=\(phase) finished=\(finished) cancelled=\(Task.isCancelled)")
        }
        walkTrace("walk acquired row=\(row) wait=\(walk.wait)")
        let meter = FilmLabPersonalizeWalkMeter()
        // Warm the display link before WAIT ends, as the mode probe does.
        meter.start()
        defer { meter.stop() }
        do { try await Task.sleep(for: .seconds(walk.wait)) } catch { return }
        walkTrace("walk ready row=\(row)")
        var lines: [String] = []
        for step in 1...walk.count {
            phase = "step-\(step)"
            guard !Task.isCancelled else { return }
            let old = selection.wrappedValue
            guard let index = options.firstIndex(of: old) else { return }
            let next = options[(index + 1) % options.count]
            let began = CACurrentMediaTime()
            let end = began + walk.gap - 0.1
            meter.begin(at: began, until: end)
            var setterMS = 0.0
            // Same spring as the segmented pill's value-scoped animation. Only the Binding
            // call is charged to setter_ms, not the transaction setup or subsequent layout.
            withAnimation(FilmLabSpring.select(reduce: reduce)) {
                let before = CACurrentMediaTime()
                selection.wrappedValue = next
                setterMS = (CACurrentMediaTime() - before) * 1000
            }
            do { try await Task.sleep(for: .seconds(max(0, end - CACurrentMediaTime()))) } catch { return }
            let sample = meter.finish()
            lines.append("step \(step) \(row) \(old)->\(next)"
                         + String(format: " setter_ms=%.3f longest_gap_ms=%.3f gaps_over_33=%d frames=%d window_ms=%.3f",
                                  setterMS, sample.longest, sample.over33, sample.frames, sample.window))
            if step < walk.count {
                do { try await Task.sleep(for: .seconds(max(0, began + walk.gap - CACurrentMediaTime()))) } catch { return }
            }
        }
        finished = true
        walked = true
        phase = "report"
        meter.stop()
        let report = lines.joined(separator: "\n") + "\n"
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/FilmLab-personalize-walk.txt")
        // No file creation, append, synchronize or NSLog inside a measured window.
        await Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try report.write(to: url, atomically: true, encoding: .utf8)
            } catch { NSLog("[filmlab-personalize-walk] log write failed: %@", String(describing: error)) }
        }.value
        walkTrace("walk report row=\(row) steps=\(lines.count)")
    }
}

/// Main-thread cadence only. As in the mode probe, clip the tail at the requested deadline:
/// even a window with no callback records the interval during which the main queue could not deliver one.
@MainActor
private final class FilmLabPersonalizeWalkMeter: NSObject {
    struct Sample { let longest: Double; let over33: Int; let frames: Int; let window: Double }
    private var link: CADisplayLink?
    private var began = 0.0
    private var ends = 0.0
    private var last = 0.0
    private var gaps: [Double] = []

    func start() {
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link = l
        l.add(to: .main, forMode: .common)
    }
    func stop() { link?.invalidate(); link = nil }
    func begin(at start: Double, until end: Double) {
        began = start; ends = end; last = start; gaps.removeAll(keepingCapacity: true)
    }
    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        guard began > 0, now <= ends else { return }
        gaps.append((now - last) * 1000)
        last = now
    }
    func finish() -> Sample {
        let intervals = gaps + [max(0, ends - last) * 1000]
        let sample = Sample(longest: intervals.max() ?? 0, over33: intervals.filter { $0 > 33 }.count,
                            frames: gaps.count, window: (ends - began) * 1000)
        began = 0
        return sample
    }
}
