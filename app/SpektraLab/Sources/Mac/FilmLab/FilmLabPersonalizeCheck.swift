//  FilmLabPersonalizeCheck.swift — screenshot launch arguments, in Debug and Release.
//
//  With --develop --frame NAME --filmlab-mode personalize:
//    --filmlab-edge "format=135;turn=across;numbers=reroll;camera=reroll;mode=strip"
//    --filmlab-edge off
//      format: FilmEdgeFormat.rawValue (135, 120_645, 8_super, 135_xpan, ...).
//      turn: across | upright | auto (forget the explicit orientation; follow the photo).
//      mode: strip | thin. Unknown keys/values are ignored; omitted fields stay as kept.
//      scan: clean | natural | strong (also writes that preset's fog and spool leaks).
//    --filmlab-open edge | edge-detail | date | mark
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
//  Edge/text edits use the ordinary session history and persistence: launch in a scratch home/catalog.
//  No argument means no action. Each edit/presentation is consumed once per process, never once per view.

import CoreGraphics
import Foundation

@MainActor
enum FilmLabPersonalizeCheck {
    enum Section: String { case edge, edgeDetail = "edge-detail", date, mark }
    enum Action: Hashable { case edge, mark, scroll, signature, fontPicker, signatureUse }
    private static var consumed: Set<Action> = []

    static let edge = FilmLabCheckArgs.value("--filmlab-edge")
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
        if markControls, mark?.text.isEmpty != true { return "watermark-controls" }
        // A pad must have its section in view even when no --filmlab-open was given.
        if signaturePad || fontPicker != nil || mark != nil { return "watermark" }
        switch open {
        case .edge, .edgeDetail: return "film-edge"
        case .date: return "date-back"
        case .mark: return "watermark"
        case nil: return nil
        }
    }

    static func expands(_ id: String) -> Bool {
        if signaturePad || fontPicker != nil || mark != nil || markControls, id == "watermark" { return true }
        switch open {
        case .edge, .edgeDetail: return id == "film-edge"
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
        if markControls, mark != nil, waitForMark {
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
        guard edge != nil, await settle(session, frameID: frame.id),
              session.edit.appliesFilm, frame.pair == nil, session.pair == nil, consume(.edge) else { return }
        let aspect = frame.originalSize.aspect
        let shownAspect = session.edit.geometry.quarterTurns % 2 == 0 ? aspect : 1 / max(aspect, 0.0001)
        session.change { edit in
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
            if let scan = edgeFields["scan"].flatMap(FilmEdgeScan.init(rawValue:)) { edit.filmEdge.chooseScan(scan) }
            switch edgeFields["mode"] {
            case "strip": edit.filmEdge.mode = .strip
            case "thin": edit.filmEdge.mode = .filed
            default: break
            }
        }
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
