//  film_edge_steps_selftest.swift — the Film Edge flow's steps and what greys its options, on this Mac.
//
//      tools/selftest.sh                # with the other checks
//      tools/selftest.sh --self-test    # the checks' own check: each broken rule must be caught
//
//  A tester (2026-10-18): Frame, Edge and Date opened only after *Next* had been pressed as far as
//  them. The owner (2026-10-19): one journey, but the user is not held to it; options a choice makes
//  meaningless are greyed instead. `Features/FilmEdge/FilmEdgeJourney.swift` holds both, and here:
//
//  - **the steps** — from a fresh open at any entry every step can be tapped; the date alone is one
//    step; Next and Back walk in order;
//  - **the film edge when jumping** — the page's moves made as the page makes them (`make`): a tap
//    from Film or Frame to Edge or Date puts the film edge on, with the host's body and the cut the
//    guide shows, exactly as Next × n would; back to the guide writes nothing; a format changed there
//    goes on with the next jump forward, the body kept; the date alone never puts a film edge on;
//  - **the frame number** — greyed where the edge print is not in the scan, held against the app's
//    port of the engine's own layout (`FilmLayout`): for every stock it has an edge look for, every
//    format and both views, the number is greyed exactly where 3 and 13 print the same marks on the
//    canvas;
//  - **the holes and the date** — holes on perforated film only; a date's faces, corner and size
//    while it is on and where the camera's back printed them.
//
//  Compiled with the model, the film edge's layout and the journey. No engine, no page.
//
//  AGENTS.md: a check that cannot fire is not a check. `--self-test` runs the same checks against a rule
//  broken on purpose, one at a time, and requires each run to fail.

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SwiftUI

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

/// The app's rules, or one broken on purpose.
struct Rules {
    var name = "the app's"
    var isOpen: (FilmEdgeJourney, FilmEdgeStep) -> Bool = { $0.isOpen($1) }
    var go: (FilmEdgeJourney, FilmEdgeStep) -> FilmEdgeJourney.Move = { $0.go(to: $1) }
    var written: (FrameEdit, Int, Geometry?) -> FrameEdit = { FilmEdgeJourney.written($0, bodySeed: $1, framing: $2) }
    var frameNumber: (FilmEdgeSettings, String) -> Bool = { FilmEdgeOptions.frameNumber($0, stockID: $1) }
    var face: (DateBackFace, DateBackSettings, FilmEdgeSettings) -> Bool = { FilmEdgeOptions.face($0, $1, $2) }
    var holesRow: (FilmEdgeSettings) -> FilmEdgeOptions.HolesRow = { FilmEdgeOptions.holesRow($0) }
    var view: (FilmEdgeSettings) -> Bool = { FilmEdgeOptions.view($0) }

    static var broken: [Rules] {
        var gated = Rules(name: "a step waits for Next (the tester's report)")
        gated.isOpen = { j, s in s.rawValue <= j.step.rawValue }
        var silent = Rules(name: "a jump forward writes no film edge")
        silent.go = { j, s in
            if case .to(let t, _) = j.go(to: s) { return .to(t, writes: false) }
            return .stay
        }
        var bodiless = Rules(name: "the film edge goes on with no body")
        bodiless.written = { d, _, g in
            var e = d
            e.filmEdge.active = true
            if let g { e.filmEdge.framing = g }
            return e
        }
        var reseeded = Rules(name: "a second write gives the frame a new body")
        reseeded.written = { d, seed, g in
            var e = FilmEdgeJourney.written(d, bodySeed: seed, framing: g)
            e.filmEdge.cameraSeed = seed
            return e
        }
        var numbered = Rules(name: "the frame number is open everywhere")
        numbered.frameNumber = { _, _ in true }
        var unnumbered = Rules(name: "the frame number is greyed in Filed on 120 too")
        unnumbered.frameNumber = { e, s in FilmEdgeOptions.frameNumber(e, stockID: s) && e.mode == .strip }
        var faces = Rules(name: "a face is open while the date is off")
        faces.face = { f, b, e in var on = b; on.active = true; return FilmEdgeOptions.face(f, on, e) }
        var colourOff = Rules(name: "120's hole colour shown with the keyholes off")
        colourOff.holesRow = { e in
            if case .perforations = FilmEdgeOptions.holesRow(e) { return .perforations(showsColour: true) }
            return FilmEdgeOptions.holesRow(e)
        }
        var switched135 = Rules(name: "135 given the keyholes' switch")
        switched135.holesRow = { e in e.format.isPerforated ? .perforations(showsColour: true) : FilmEdgeOptions.holesRow(e) }
        var viewOpen = Rules(name: "View open on 135 Full Width (the owner, 2026-11-11)")
        viewOpen.view = { _ in true }
        var viewShut = Rules(name: "View greyed on every panoramic format")
        viewShut.view = { e in e.format.group != .panoramic }
        return [gated, silent, bodiless, reseeded, numbered, unnumbered, faces, colourOff, switched135, viewOpen, viewShut]
    }
}

/// The page, as far as the film edge goes: its journey and its draft, and its `make`.
struct Page {
    var journey: FilmEdgeJourney
    var draft: FrameEdit
    /// The cut the guide shows for the draft as it is.
    var guide: Geometry
    var bodySeed: Int
    var writes = 0
    var ended = false
    let rules: Rules

    init(entry: FilmEdgeStep, draft: FrameEdit, guide: Geometry, bodySeed: Int, rules: Rules) {
        let alone = entry == .date && !draft.filmEdge.active
        journey = FilmEdgeJourney(entry: entry, dateAlone: alone)
        self.draft = draft
        self.guide = guide
        self.bodySeed = bodySeed
        self.rules = rules
    }

    mutating func make(_ move: FilmEdgeJourney.Move) {
        switch move {
        case .stay: return
        case .to(_, let w):
            if w { write() }
            journey.arrive(move)
        case .develop(let w):
            if w { write() }
            ended = true
        }
    }

    mutating func write() {
        guard !journey.dateAlone else { return }
        draft = rules.written(draft, bodySeed, guide)
        writes += 1
    }

    mutating func tap(_ s: FilmEdgeStep) { make(rules.go(journey, s)) }
    mutating func next() { make(journey.next(filmEdgeOn: draft.filmEdge.active)) }
    mutating func back() { make(journey.back()) }
}

func framing(_ x: Double) -> Geometry {
    var g = Geometry.default
    g.crop = CropRect(x: x, y: 0.1, width: 0.6, height: 0.4)
    return g
}

/// A frame whose film edge was never on: no body yet, no cut.
func fresh() -> FrameEdit {
    FrameEdit.default
}

// MARK: - the steps

func stepChecks(_ c: inout Checker, _ r: Rules) {
    for entry in FilmEdgeStep.allCases {
        let j = FilmEdgeJourney(entry: entry, dateAlone: false)
        c.expect(j.step == entry, "opened at \(entry), the journey is at \(j.step)")
        for s in FilmEdgeStep.allCases {
            c.expect(r.isOpen(j, s), "a fresh open at \(entry): \(s) cannot be tapped")
            let move = r.go(j, s)
            if s == entry {
                c.expect(move == .stay, "a tap on the step shown (\(s)) moves: \(move)")
            } else if case .to(let t, _) = move {
                c.expect(t == s, "a tap on \(s) from \(entry) goes to \(t)")
            } else {
                c.expect(false, "a tap on \(s) from a fresh open at \(entry) goes nowhere")
            }
        }
    }
    // The date alone: one step, and nowhere else to go.
    let alone = FilmEdgeJourney(entry: .date, dateAlone: true)
    c.expect(alone.step == .date, "the date alone is not at Date")
    for s in FilmEdgeStep.allCases where s != .date {
        c.expect(!r.isOpen(alone, s), "the date alone opens \(s)")
        c.expect(r.go(alone, s) == .stay, "the date alone goes to \(s)")
    }
    c.expect(alone.back() == .stay, "the date alone goes back")
    c.expect(alone.next(filmEdgeOn: false) == .develop(writes: false), "the date alone's Develop writes a film edge")

    // Next and Back walk in order, and only leaving the guide writes.
    var j = FilmEdgeJourney(entry: .film, dateAlone: false)
    let expected: [(FilmEdgeStep, Bool)] = [(.frame, false), (.edge, true), (.date, false)]
    for (s, w) in expected {
        let move = j.next(filmEdgeOn: j.step.rawValue >= FilmEdgeStep.edge.rawValue)
        c.expect(move == .to(s, writes: w), "Next from \(j.step) is \(move), not to \(s) writing \(w)")
        j.arrive(move)
    }
    c.expect(j.next(filmEdgeOn: true) == .develop(writes: false), "Develop with the film edge on writes it again")
    c.expect(j.next(filmEdgeOn: false) == .develop(writes: true), "Develop with the film edge outstanding does not write it")
    for s in [FilmEdgeStep.edge, .frame, .film] {
        let move = j.back()
        c.expect(move == .to(s, writes: false), "Back from \(j.step) is \(move)")
        j.arrive(move)
    }
    c.expect(j.back() == .stay, "Back from Film goes somewhere")

    // Every tap: written exactly when it leaves the guide for the developed film.
    for from in FilmEdgeStep.allCases {
        for to in FilmEdgeStep.allCases where to != from {
            let move = r.go(FilmEdgeJourney(entry: from, dateAlone: false), to)
            let want = from.showsGuide && !to.showsGuide
            c.expect(move == .to(to, writes: want), "a tap \(from) → \(to) is \(move), should write: \(want)")
        }
    }
}

// MARK: - the film edge when jumping

func jumpChecks(_ c: inout Checker, _ r: Rules) {
    let g1 = framing(0.2)
    // Straight to Edge or Date from a fresh open: on, the host's body, the guide's cut.
    for target in [FilmEdgeStep.edge, .date] {
        for entry in [FilmEdgeStep.film, .frame] {
            var p = Page(entry: entry, draft: fresh(), guide: g1, bodySeed: 42, rules: r)
            p.tap(target)
            c.expect(p.journey.step == target, "\(entry) → \(target): at \(p.journey.step)")
            c.expect(p.draft.filmEdge.active, "\(entry) → \(target): the film edge is not on")
            c.expect(p.draft.filmEdge.cameraSeed == 42, "\(entry) → \(target): body \(p.draft.filmEdge.cameraSeed), not the host's 42")
            c.expect(p.draft.filmEdge.framing == g1, "\(entry) → \(target): the cut is not the guide's")
            c.expect(p.writes == 1, "\(entry) → \(target): written \(p.writes) times")
        }
    }
    // A jump is the walk: the same frame either way.
    var walked = Page(entry: .film, draft: fresh(), guide: g1, bodySeed: 42, rules: r)
    walked.next(); walked.next(); walked.next()
    var jumped = Page(entry: .film, draft: fresh(), guide: g1, bodySeed: 42, rules: r)
    jumped.tap(.date)
    c.expect(walked.journey.step == .date && jumped.journey.step == .date, "the walk or the jump is not at Date")
    c.expect(walked.draft == jumped.draft, "Film → Date by a tap is not the frame Next × 3 makes")

    // Back to the guide writes nothing; a format changed there goes on with the next jump, the body kept.
    var p = Page(entry: .film, draft: fresh(), guide: g1, bodySeed: 42, rules: r)
    p.tap(.date)
    let onFrame = p.draft
    p.tap(.film)
    c.expect(p.journey.step == .film && p.writes == 1 && p.draft == onFrame, "back to Film from Date wrote")
    p.draft.filmEdge.format = .f6x7
    p.draft.filmEdge.framing = nil
    let g2 = framing(0.3)
    p.guide = g2
    p.bodySeed = 77                       // another host's body: a frame keeps its own
    p.tap(.edge)
    c.expect(p.draft.filmEdge.format == .f6x7, "the format changed on Film did not go on")
    c.expect(p.draft.filmEdge.framing == g2, "the cut after the format changed is not the guide's")
    c.expect(p.draft.filmEdge.cameraSeed == 42, "the frame's body became \(p.draft.filmEdge.cameraSeed) on a second write")
    c.expect(p.writes == 2, "Film → Edge after Back wrote \(p.writes - 1) times")
    // Edge ↔ Date, and Frame → Film, write nothing.
    p.tap(.date); p.tap(.edge); p.tap(.frame); p.tap(.film)
    c.expect(p.writes == 2, "moves between Edge and Date, or within the guide, wrote")
    // A body given before is kept.
    var seeded = fresh()
    seeded.filmEdge.cameraSeed = 19
    var q = Page(entry: .film, draft: seeded, guide: g1, bodySeed: 42, rules: r)
    q.tap(.edge)
    c.expect(q.draft.filmEdge.cameraSeed == 19, "the frame's body 19 became \(q.draft.filmEdge.cameraSeed)")
    // A film edge already on, entered at Date: every step, and nothing written by the opening.
    var on = fresh()
    on.filmEdge.active = true
    on.filmEdge.cameraSeed = 19
    var d = Page(entry: .date, draft: on, guide: g1, bodySeed: 42, rules: r)
    c.expect(!d.journey.dateAlone, "a film edge on, entered at Date, is the date alone")
    d.tap(.film)
    c.expect(d.journey.step == .film && d.writes == 0, "Date → Film with the film edge on wrote, or did not go")
    // The date alone: Develop never puts a film edge on.
    var alone = Page(entry: .date, draft: fresh(), guide: g1, bodySeed: 42, rules: r)
    alone.tap(.edge)
    alone.next()
    c.expect(alone.ended && alone.writes == 0 && !alone.draft.filmEdge.active, "the date alone put a film edge on")
}

// MARK: - the frame number, against the layout

/// The edge print's marks on the canvas: those whose outline reaches inside it.
func shownEdge(_ g: FilmGeometry) -> [FilmMark] {
    let canvas = CGRect(x: g.sLo, y: g.tLo, width: g.sHi - g.sLo, height: g.tHi - g.tLo)
    return g.edge.filter {
        let box = FilmGeometry.outline([$0]).boundingRect
        return !box.isEmpty && box.intersects(canvas)
    }
}

func layout(_ format: FilmEdgeFormat, _ mode: FilmEdgeView, stock: String, number: Int) -> FilmGeometry? {
    var r = FilmEdgeRequest()
    r.format = format
    r.mode = mode
    r.cameraSeed = 19
    r.frameSeed = 5
    r.frameNumber = number
    r.stockID = stock
    r.edgeText = "KODAK GB 200-7"
    let long = 3600.0
    let w = Int(long), h = Int((long * format.acrossMM / format.alongMM).rounded())
    r.frame = PixelSize(width: w, height: h)
    guard let first = FilmLayout.layout(r) else { return nil }
    r.turn = first.vertical ? 1 : 0
    return FilmLayout.layout(r)
}

func frameNumberChecks(_ c: inout Checker, _ r: Rules) {
    var cases = 0
    for stock in EdgeLook.table.keys.sorted() {
        for format in FilmEdgeFormat.allCases {
            for mode in FilmEdgeView.allCases {
                // Two numbers of one parity: a motion-picture print has no numbers, but where its
                // dash and name fall follows the frame's parity, which is no number to choose.
                guard let a = layout(format, mode, stock: stock, number: 3),
                      let b = layout(format, mode, stock: stock, number: 13) else {
                    c.expect(false, "\(stock) \(format.label) \(mode): no layout")
                    continue
                }
                let seen = shownEdge(a) != shownEdge(b)
                var edge = FilmEdgeSettings()
                edge.active = true
                edge.format = format
                edge.mode = mode
                let open = r.frameNumber(edge, stock)
                c.expect(open == seen, "\(stock) \(format.label) \(mode.label): the frame number is "
                         + (open ? "open" : "greyed") + " but " + (seen ? "moves the edge print" : "moves nothing on the canvas"))
                let reason = FilmEdgeOptions.frameNumberReason(edge, stockID: stock)
                c.expect((reason == nil) == FilmEdgeOptions.frameNumber(edge, stockID: stock),
                         "\(stock) \(format.label) \(mode.label): a reason given where the number shows, or none where greyed")
                cases += 1
            }
        }
    }
    c.expect(cases >= 200, "only \(cases) layouts held the frame number")
}

// MARK: - View

/// View (Strip · Filed) is open exactly where the View kept changes what the engine is told and what is laid out:
/// greyed on 135 Full Width, whose picture is the film's whole width (the owner, 2026-11-11), open on every other.
func viewChecks(_ c: inout Checker, _ r: Rules) {
    for format in FilmEdgeFormat.allCases {
        var strip = FilmEdgeSettings(); strip.active = true; strip.format = format
        var filed = strip; filed.mode = .filed
        func sent(_ e: FilmEdgeSettings) -> String? {
            e.wire(edgeText: "", frameSeed: 1, fNumber: 0).first { $0.name == "overscan_mode" }.map { "\($0.value)" }
        }
        func canvas(_ e: FilmEdgeSettings) -> PixelSize? {
            var q = FilmEdgeRequest(); q.format = format; q.mode = e.view; q.cameraSeed = 19; q.frameSeed = 5
            q.frame = PixelSize(width: 3600, height: Int((3600 * format.acrossMM / format.alongMM).rounded()))
            return FilmLayout.layout(q)?.canvas
        }
        let changes = sent(strip) != sent(filed) || canvas(strip) != canvas(filed)
        c.expect(r.view(strip) == changes && r.view(filed) == changes,
                 "\(format.label): View is " + (r.view(filed) ? "open" : "greyed") + " but the View kept " + (changes ? "changes" : "changes nothing"))
    }
}

// MARK: - the holes and the date

/// 齿孔, one row (the owner, 2026-11-11): 135 and its wide formats keep their colour row with no switch; a 120 format
/// on an engine with the keyholes has the switch, with the colour under it only while it is on; without such an
/// engine, 120 has nothing to choose.
func holesRowChecks(_ c: inout Checker, _ r: Rules) {
    EngineFeatures.publish(Set(EngineFeatures.Feature.allCases.map(\.rawValue)))
    for format in FilmEdgeFormat.allCases {
        var e = FilmEdgeSettings()
        e.format = format
        for p in FilmEdgePerforation.allCases {
            e.perforation = p
            let want: FilmEdgeOptions.HolesRow = format.isPerforated || format.isCine ? .colour
                : .perforations(showsColour: p == .ks65)
            c.expect(r.holesRow(e) == want, "\(format.label), keyholes \(p.rawValue): the holes row is \(r.holesRow(e)), not \(want)")
        }
    }
    EngineFeatures.publish([])
    var e = FilmEdgeSettings()
    e.format = .f6x7
    e.perforation = .ks65
    c.expect(r.holesRow(e) == .none, "120 on an engine without the keyholes has nothing to choose")
    e.format = .f135
    c.expect(r.holesRow(e) == .colour, "135 keeps its colour on any engine")
}

func optionChecks(_ c: inout Checker, _ r: Rules) {
    for format in FilmEdgeFormat.allCases {
        var e = FilmEdgeSettings()
        e.format = format
        c.expect(FilmEdgeOptions.holes(e) == (format == .f135 || format == .half || format == .xpan || format == .sprocket135
                                              || format.isCine),
                 "holes on \(format.label) are " + (FilmEdgeOptions.holes(e) ? "open" : "greyed"))
        // 120 with the keyholes has holes to see through (PRD-D §3.2); 135's own are the format's.
        e.perforation = .ks65
        c.expect(FilmEdgeOptions.holes(e) == (format.isPerforated || format.is120 || format.isCine),
                 "holes on \(format.label) with the keyholes are " + (FilmEdgeOptions.holes(e) ? "open" : "greyed"))
    }

    var edge = FilmEdgeSettings()
    edge.active = true
    var back = DateBackSettings()
    // Off: every face, the corner and the size wait for the switch.
    for f in DateBackFace.allCases { c.expect(!r.face(f, back, edge), "\(f.label) is open with the date off") }
    c.expect(!FilmEdgeOptions.corner(back, edge), "the corner is open with the date off")
    c.expect(!FilmEdgeOptions.size(back, edge), "the size is open with the date off")
    // On, on 135 with a film edge: every face, the corner, the size.
    back.active = true
    // (Perforation Data waits for an engine that draws it, which this check has none of: tools/lens_edge_selftest.swift.)
    for f in DateBackFace.dateFaces { c.expect(r.face(f, back, edge), "\(f.label) is greyed on 135 with the date on") }
    c.expect(!r.face(.perfs, back, edge), "Perforation Data is open on an engine without it")
    c.expect(FilmEdgeOptions.corner(back, edge) && FilmEdgeOptions.size(back, edge), "the corner or the size is greyed on 135")
    // The data face goes beside the frame: no corner, a size.
    back.style = .data
    c.expect(!FilmEdgeOptions.corner(back, edge), "the corner is open for the data face")
    c.expect(FilmEdgeOptions.size(back, edge), "the size is greyed for the data face")
    back.style = .lcd
    // The bare frame: no film edge to print data between frames.
    var bare = FilmEdgeSettings()
    bare.active = false
    c.expect(!r.face(.data, back, bare) && r.face(.lcd, back, bare) && r.face(.dots, back, bare), "the bare frame's faces")
    // 645 printed data in its margin only; 6×7 and the panoramic formats nothing at all.
    edge.format = .f645
    c.expect(r.face(.data, back, edge) && !r.face(.lcd, back, edge) && !r.face(.dots, back, edge), "645's faces")
    // (and no cine camera printed a date, API-SPEC §24)
    for format in [FilmEdgeFormat.f6x6, .f6x7, .f6x8, .f6x9, .xpan, .f6x12, .f6x17, .super8, .cine16, .cine35, .cine65,
                   .cine65x15] {
        edge.format = format
        c.expect(FilmEdgeOptions.printsNothing(back, edge), "\(format.label) prints a date")
        for f in DateBackFace.allCases { c.expect(!r.face(f, back, edge), "\(f.label) is open on \(format.label)") }
        c.expect(!FilmEdgeOptions.corner(back, edge) && !FilmEdgeOptions.size(back, edge), "the corner or size is open on \(format.label)")
    }
}

// MARK: - 电影, the cine gauges (API-SPEC §24, 2026-11-15)

/// The 片幅 filter's 电影 chip and its five cards, and the rule the port must never keep a copy of: whether a gauge
/// shows its neighbours is the engine's table's (`EngineGauges`, read from `spk_overscan_formats`). The table here is
/// the engine's own reply, kept in `tools/overscan_formats.json` (`tools/film_edge_parity.py` holds it to the live
/// engine's, so it cannot drift unseen).
func cineChecks(_ c: inout Checker) {
    let cine: [FilmEdgeFormat] = [.super8, .cine16, .cine35, .cine65, .cine65x15]
    // No engine table read: no 电影 chip, no card, no layout (the develop still draws it: the engine is the film).
    EngineGauges.publish(json: Data(#"{"formats":[]}"#.utf8))
    c.expect(!FilmEdgeFormat.offered.contains(where: \.isCine) && !FilmEdgeFormat.Filter.offered().contains(.cine),
             "no 电影 without an engine that has the cine gauges")
    var q = FilmEdgeRequest(); q.format = .cine16; q.frame = PixelSize(width: 3705, height: 2250)
    c.expect(FilmLayout.layout(q) == nil, "no cine layout without the engine's table")
    guard let table = FileManager.default.contents(atPath: "tools/overscan_formats.json"), EngineGauges.publish(json: table)
    else { c.expect(false, "the engine's table (tools/overscan_formats.json) reads"); return }
    c.expect(FilmEdgeFormat.Filter.offered() == [.all, .film135, .film120, .panoramic, .cine],
             "片幅: All · 135 · 120 · Wide · Cine, \(FilmEdgeFormat.Filter.offered().map(\.rawValue))")
    c.expect(FilmEdgeFormat.Filter.cine.formats() == cine, "电影's cards: Super 8 · 16mm · 35mm · 70mm · 70mm 15-perf")
    c.expect(cine.map(\.cardTitle) == ["Super 8", "16mm", "35mm", "70mm", "70mm"]
             && cine.map(\.cardDetail) == ["1.44", "1.65", L("Cine"), L("Cine"), L("15-perf")],
             "the cards' names and captions, \(cine.map(\.cardDetail))")
    c.expect(FilmEdgeFormat.Filter.film135.formats().allSatisfy { !$0.isCine }
             && FilmEdgeFormat.Filter.all.formats() == FilmEdgeFormat.offered && FilmEdgeFormat.offered.filter(\.isCine) == cine,
             "the other chips show no cine card; All shows every format")
    // Every film has every cine gauge (the owner's decision, 2026-11-12): none is greyed for the stock.
    for id in ["kodak_portra_400", "fujifilm_c200", "kodak_vision3_250d", "kodak_tri_x_400", "kodak_ultramax_400"] {
        let s = Stock(id: id, name: id, shortName: id, kind: "colour negative", stage: "filming",
                      use: id.contains("vision3") ? "cine" : "still")
        c.expect(cine.allSatisfy { s.isMade(in: $0, keyholes: true) }, "\(id) is made in every cine gauge")
    }
    // A card picked: on, white holes, no keyholes, a strip; nothing printed, no date.
    for f in cine {
        var e = FilmEdgeSettings(); e.format = .f6x7; e.perforation = .ks65; e.holes = .black; e.mode = .filed
        e.take(format: f, stockID: "kodak_vision3_250d")
        e.active = true
        c.expect(e.holes == .white && e.perforation == .none && e.view == .strip && !FilmEdgeOptions.view(e),
                 "\(f.label) starts with white holes, no keyholes, as a strip")
        c.expect(FilmEdgeOptions.frameNumberReason(e, stockID: "kodak_portra_400") == f.edgePrintReason && f.edgePrintReason != nil,
                 "\(f.label): the frame number says no edge text is printed")
        c.expect(!f.drawsAnyDate, "\(f.label) prints no date")
        // 70mm 巨幕 alone carries Kodak's edge code (the engine's, API-SPEC §24.1): its line says so, and the
        // number it is given is still sent, since it places the frame on the code's 120 perforations.
        c.expect((f == .cine65x15) == (f.edgePrintReason != FilmEdgeFormat.cine35.edgePrintReason),
                 "\(f.label): only 15-perf 70mm says it carries Kodak's edge code")
        let wire = Dictionary(e.wire(edgeText: "", frameSeed: 1, fNumber: 0).map { ($0.name, "\($0.value)") }, uniquingKeysWith: { a, _ in a })
        c.expect(wire["overscan_format"]?.contains(f.rawValue) == true && wire["overscan_mode"]?.contains("strip") == true,
                 "\(f.label) is sent as \(f.rawValue), strip")
        if f == .cine65x15 {
            var n = e; n.frameNumber = 3
            let sent = Dictionary(n.wire(edgeText: "PORTRA 400", frameSeed: 7, fNumber: 0).map { ($0.name, "\($0.value)") }, uniquingKeysWith: { a, _ in a })
            c.expect(sent["overscan_frame_number"]?.contains("3") == true && sent["overscan_edge_text"]?.contains("PORTRA 400") == true
                     && sent["overscan_frame_seed"]?.contains("7") == true,
                     "15-perf 70mm: the frame's number, its seed and the film's words reach the engine's edge code")
        }
    }
    // The neighbours are the engine's table's, never the port's: Super 8 and 16 mm show them, the others do not, and
    // a table that says otherwise is followed.
    func laid(_ f: FilmEdgeFormat) -> FilmGeometry? {
        var r = FilmEdgeRequest(); r.format = f; r.cameraSeed = 19; r.frameSeed = 5
        let long = 3600, short = Int((3600 * min(f.alongMM, f.acrossMM) / max(f.alongMM, f.acrossMM)).rounded())
        r.frame = PixelSize(width: long, height: short)   // a landscape picture: Super 8 … 70mm down, 15-perf across
        return FilmLayout.layout(r)
    }
    for f in cine {
        let g = laid(f)
        let shows = (g?.neighbourPrev ?? 0) > 0 && (g?.neighbourNext ?? 0) > 0
        c.expect(g != nil && shows == (f == .super8 || f == .cine16) && shows == (EngineGauges.cine(f)?.neighbours ?? false),
                 "\(f.label): neighbours " + (shows ? "shown" : "none") + ", as the engine's table says")
        let rows = Set((g?.holes ?? []).map { $0.minY < (g?.filmW ?? 0) / 2 ? 1 : 2 })
        let want: Set<Int> = f == .super8 ? [1] : f == .cine16 ? [2] : [1, 2]
        c.expect(rows == want, "\(f.label): holes on rows \(rows.sorted()), the table's \(want.sorted())")
    }
    if let g16 = laid(.cine16) {
        let along = Double(g16.vertical ? g16.canvas.height : g16.canvas.width) * g16.px
        c.expect(abs(along - 15.95 * 9 / 16) < 3 * g16.px, "16mm's canvas is 16:9 of the film: \(along) mm along")
        c.expect(g16.holes.count >= 2 && abs((g16.holes[1].midX - g16.holes[0].midX) - 7.605) < 1e-9,
                 "16mm: one hole a frame, 7.605 mm apart")
    }
    var flipped = String(decoding: table, as: UTF8.self)
    flipped = flipped.replacingOccurrences(of: "\"neighbours\": true", with: "\"neighbours\": false")
    EngineGauges.publish(json: Data(flipped.utf8))
    if let g = laid(.super8) {
        let along = Double(g.vertical ? g.canvas.height : g.canvas.width) * g.px
        c.expect(g.neighbourPrev == 0 && g.neighbourNext == 0 && abs(along - 4.234) < 3 * g.px,
                 "a table that gives Super 8 no neighbours is followed: one advance, none drawn (\(along) mm)")
    }
    EngineGauges.publish(json: table)
}

/// Offline geometry checks. The engine reports unturned, normalized corners in film order.
/// Round 9, item 8: the numbers a roll carries, and a batch counting on along it.
func rollChecks(_ c: inout Checker) {
    let want: [FilmEdgeFormat: ClosedRange<Int>?] = [.f135: 1...36, .half: 1...72, .xpan: 1...36, .sprocket135: 1...36,
        .f645: 1...16, .f6x6: 1...12, .f6x7: 1...10, .f6x8: 1...9, .f6x9: 1...8, .f6x12: 1...6, .f6x17: 1...4, .cine35: nil]
    for (f, r) in want { c.expect(f.rollFrames == r, "roll of \(f)") }
    c.expect(FilmEdgeSettings.kept(0, on: .f6x6) == 0, "auto stays auto")
    c.expect(FilmEdgeSettings.kept(20, on: .f6x6) == 12, "20 on 6x6 comes to 12")
    c.expect(FilmEdgeSettings.kept(5, on: .cine16) == 0, "cine has no number")
    var e = FilmEdgeSettings(); e.format = .f135; e.frameNumber = 35
    var roll = e.roll(edgeText: "KODAK GB 200-7")
    c.expect(roll.counted(e, by: 1).frameNumber == 36 && roll.counted(e, by: 2).frameNumber == 1 && roll.counted(e, by: -35).frameNumber == 36,
             "135 counts on and wraps")
    e.format = .half; e.frameNumber = 12
    roll = e.roll(edgeText: "KODAK GB 200-7")
    let a = roll.counted(e, by: 1)
    c.expect(roll.position(for: "12A") == 24 && roll.position(for: "36a") == 72 && roll.position(for: "37") == nil, "half position entry")
    let positions = (0..<72).map { roll.text(roll.counted(e, by: $0)) }
    c.expect(Set(positions).count == 72 && roll.counted(e, by: 72) == e, "a half roll visits every position once")
    var old = FilmEdgeSettings()
    old.format = .f6x6; old.frameNumber = 50
    c.expect(old.roll(edgeText: "").text(old) == "50" && old.roll(edgeText: "").position(for: "50") == nil, "an old number is displayed but cannot be newly entered")
    c.expect(roll.text(a) == "12A" && roll.text(roll.counted(a, by: 1)) == "13", "half frames advance by exposure")
    c.expect(roll.text(roll.counted(e, by: 49)) == "36A" && roll.text(roll.counted(e, by: 50)) == "1", "half roll wraps after 36A")
    c.expect(a.engineNumber(edgeText: "KODAK GB 200-7") == 13 && a.engineNumber(edgeText: "RVP100") == 12,
             "half A respects each stock's printed phase")
    c.expect(e.engineNumber(edgeText: "KODAK GB 200-7") == 12, "old numeric half frame keeps its wire number")
    c.expect((try? JSONDecoder().decode(FilmEdgeSettings.self, from: JSONEncoder().encode(a))) == a, "half A survives a save")
    for words in ["ILFORD HP5 PLUS", "S-400", "PRO400H", "RVP100", "FUJI RDPIII", "FUJI 100 ACROS II", "CINESTILL 800T"] {
        let integers = a.roll(edgeText: words)
        c.expect(integers.range == 1...36 && integers.text(a) == "12" && integers.position(a) == 12
                 && integers.position(for: "12A") == nil && integers.position(for: "36") == 36,
                 "\(words) offers whole numbers and displays a saved A as its printed number")
        let next = integers.counted(a, by: 1)
        c.expect(!next.halfA && next.engineNumber(edgeText: words) == 13 && integers.counted(a, by: 25).frameNumber == 1,
                 "\(words) counts printed numbers and wraps")
    }
    e.format = .f6x9; e.frameNumber = 8
    roll = e.roll(edgeText: "KODAK GB 200-7")
    c.expect(roll.counted(e, by: 1).frameNumber == 1 && roll.counted(e, by: -1).frameNumber == 7, "6x9 wraps after 8")
    e.frameNumber = 0
    c.expect(roll.counted(e, by: 3).frameNumber == 0, "auto is the same on every picture")
    var m = FilmEdgeSettings(); m.format = .f135; m.frameNumber = 30
    m.take(format: .f6x6, stockID: "kodak_portra_400")
    c.expect(m.frameNumber == 12, "a new format brings the number into its roll")
}

func edgeOnlyChecks(_ c: inout Checker) {
    for format in [FilmEdgeFormat.f135, .f6x6, .f6x8, .sprocket135, .super8] {
        for turn in 0..<4 {
            let size = PixelSize(width: turn.isMultiple(of: 2) ? 601 : 403, height: turn.isMultiple(of: 2) ? 403 : 601)
            var r = FilmEdgeRequest(format: format, cameraSeed: 19, frameSeed: 701, turn: turn)
            if format == .f6x8 { r.gate = .shouldered }
            if format == .f135 { r.mode = .filed; r.gate = .eared }
            guard let fill = EdgeOnlyComposite.plan(r, picture: size) else { c.expect(false, "missing Fill \(format) \(turn)"); continue }
            let whole = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            let aspect = format.gateSize(turn: turn)
            c.expect(whole.contains(fill.sourceCrop) && abs(fill.sourceCrop.height - fill.sourceCrop.width * aspect.height / aspect.width) <= 1,
                     "Fill crops to gate aspect inside source")
            c.expect(abs(fill.sourceCrop.midX - whole.midX) <= 0.5 && abs(fill.sourceCrop.midY - whole.midY) <= 0.5, "default Fill centred")
            c.expect(fill.gateRect.contains(fill.rect) && fill.sourceCrop.contains(fill.exactSourceRect)
                     && fill.rect.size == fill.exactSourceRect.size && fill.gateRect.size == fill.sourceCrop.size, "Fill preserves native density")
            let fg = fill.geometry
            for corner in EdgeOnlyComposite.points(fill.rect) {
                let point = CGPoint(x: corner.x * fg.px, y: corner.y * fg.px).applying(fg.filmToCanvas.inverted())
                c.expect(EdgeOnlyComposite.interior(fg).contains(point), "Fill exact rectangle is inside the physical opening")
            }
            let inputCentre = CGPoint(x: CGFloat(fill.standIn.width) / 2, y: CGFloat(fill.standIn.height) / 2)
                .applying(fill.exposureToCrop)
            c.expect(abs(inputCentre.x - fill.sourceCrop.width / 2) <= 0.51 && abs(inputCentre.y - fill.sourceCrop.height / 2) <= 0.51,
                     "engine exposure is registered with the digital crop")
            r.edgeOnlyFit = .whole
            guard let p = EdgeOnlyComposite.plan(r, picture: size) else { c.expect(false, "missing \(format) \(turn)"); continue }
            let g = p.geometry
            c.expect(p.rect.size == CGSize(width: size.width, height: size.height) && g.pictureBox.tilt == 0,
                     "whole upright digital picture on \(format) \(turn)")
            c.expect(g.digitalBox == p.rect && p.rect.origin == p.rect.integral.origin, "whole-pixel insertion")
            let inv = g.filmToCanvas.inverted()
            for point in EdgeOnlyComposite.points(p.rect) {
                let film = CGPoint(x: point.x*g.px, y: point.y*g.px).applying(inv)
                c.expect(g.gateOpening.contains(film), "corner in the cut gate")
                c.expect(!g.holes.contains(where: { $0.contains(film) }), "corner outside the holes")
            }
            if format == .sprocket135 {
                let band = EdgeOnlyComposite.interior(g)
                c.expect(band.minY > g.perf.edge + g.perf.across && band.maxY < g.filmW - g.perf.edge - g.perf.across,
                         "full-width gate clears both punch rows between corners too")
            }
            // An independent engine-space geometry report: remove the host turn before projecting.
            for candidate in [fill, p] {
                let g = candidate.geometry
                var unturned = g
                unturned.extraTurns = 0
                let corners = EdgeOnlyComposite.points(CGRect(x: g.gateS0, y: g.gateT0, width: g.gateAlong, height: g.gateAcross))
                let quad = corners.map { $0.applying(unturned.filmToCanvas) }.flatMap { point in
                    [point.x / (g.px * Double(g.canvas.width)), point.y / (g.px * Double(g.canvas.height))]
                }
                func report(_ q: [Double]) -> String {
                    "{\"valid\":true,\"canvas_w\":\(g.canvas.width),\"canvas_h\":\(g.canvas.height),\"mm_per_px\":\(g.px),\"gates\":[\(q)]}"
                }
                c.expect(candidate.verifiedRect(report(quad)) == candidate.rect, "reported gate agrees after \(turn) turns")
                var wrong = quad
                wrong[2] += 2 / Double(g.canvas.width)
                c.expect(candidate.verifiedRect(report(wrong)) == nil, "a displaced gate corner refuses insertion")
            }
            let x = Int(p.rect.minX), y = Int(p.rect.maxY)-1
            var (ex, ey) = EdgeOnlyComposite.enginePixel(x: x, y: y, turns: g.extraTurns, canvas: g.canvas)
            var w = g.canvas.width, h = g.canvas.height
            for _ in 0..<g.extraTurns { (ex, ey) = (h - 1 - ey, ex); swap(&w, &h) }
            c.expect(ex == x && ey == y, "downstream turn restores the digital pixel")
        }
    }
    // The Personalize column bottoms out at 280 pt; two equal targets share its width
    // after 32 pt of column inset, 6 pt of control inset and the 4 pt gap.
    let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 14, "ja" as CFString)!
    let text = NSAttributedString(string: "写真全体", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
    c.expect(width <= (280 - 32 - 6 - 4) / 2, "Japanese Whole fits the narrowest column (\(width) pt)")
    let source = PixelSize(width: 8001, height: 1201)
    let r = FilmEdgeRequest(format: .f6x6)
    var moved = r
    moved.edgeOnlyWindow = CGRect(x: 0.7, y: 0, width: 0.3, height: 1)
    let left = EdgeOnlyComposite.plan(r, picture: source), right = EdgeOnlyComposite.plan(moved, picture: source)
    c.expect(left != nil && right != nil && right!.sourceCrop.minX > left!.sourceCrop.minX, "Fill uses saved framing")
    if let fill = left {
        let safe = EdgeOnlyComposite.interior(fill.geometry)
        let w = CGFloat(source.width), h = CGFloat(source.height)
        let original = CGSize(width: w, height: h)
        var photo = Geometry()
        photo.crop = CropRect(x: 0.04, y: 0.07, width: 0.9, height: 0.84)
        photo.angle = 2
        for q in 0..<4 {
            photo.quarterTurns = q
            photo.flipH = q.isMultiple(of: 2)
            photo.flipV = q > 1
            let big = photo.outputSize(for: original)
            let cut = PixelSize(width: Int(big.width), height: Int(big.height))
            guard let p = EdgeOnlyComposite.plan(moved, picture: cut) else { c.expect(false, "missing moved Fill"); continue }
            let placed = p.framing(on: photo, original: original)
            let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
            for point in EdgeOnlyComposite.points(unit) {
                let sub = CGPoint(x: (p.sourceCrop.minX + p.sourceCrop.width * point.x) / big.width,
                                  y: (p.sourceCrop.minY + p.sourceCrop.height * point.y) / big.height)
                let expected = photo.sourcePoint(forOutput: sub, imageSize: original)
                let seen = placed.sourcePoint(forOutput: point, imageSize: original)
                c.expect(hypot(seen.x - expected.x, seen.y - expected.y) < 1e-9, "guide and working crop agree under corrections")
            }
        }
        c.expect(fill.rect.width * fill.geometry.px > safe.width * 0.97 && fill.rect.height * fill.geometry.px > safe.height * 0.97,
                 "Fill exact region spans the safe gate interior")
    }
    c.expect(EdgeOnlyComposite.plan(r, picture: source)?.picture == source, "Full preserves panoramic dimensions")
    let preview = EdgeOnlyComposite.fitting(r, picture: source, standInLimit: 3400)
    c.expect(preview != nil && preview!.standIn.longEdge <= 3400, "preview fits the engine tier")
    c.expect(EdgeOnlyComposite.plan(r, picture: .init(width: 0, height: 3)) == nil, "empty input refused")
    do {
        var e = FrameEdit()
        let defaultData = try JSONEncoder().encode(e.filmEdge)
        let defaultKeys = try JSONSerialization.jsonObject(with: defaultData) as! [String: Any]
        let read = try JSONDecoder().decode(FilmEdgeSettings.self, from: defaultData)
        c.expect(defaultKeys["edgeOnlyFit"] == nil && read.edgeOnlyFit == .fill, "Fill absent in old and default saves")
        e.filmEdge.edgeOnlyFit = .whole
        let whole = try JSONDecoder().decode(FilmEdgeSettings.self, from: JSONEncoder().encode(e.filmEdge))
        c.expect(whole.edgeOnlyFit == .whole, "Whole survives save")
        e.filmEdge.active = true; e.dateBack.active = true; e.setAppliesFilm(false)
        c.expect(!e.filmEdge.active && !e.dateBack.active, "film off suspends both switches")
        e.setFilmEdgeActive(true)
        let live = try JSONDecoder().decode(FrameEdit.self, from: JSONEncoder().encode(e))
        c.expect(live.filmEdge.active && live.filmOff?.liveEdgeVersion == 1, "explicit edge-only survives reopening")
        e.setFilmEdgeActive(false)
        let data = try JSONEncoder().encode(e)
        var reopened = try JSONDecoder().decode(FrameEdit.self, from: data)
        reopened.setAppliesFilm(true)
        c.expect(!reopened.filmEdge.active && reopened.dateBack.active, "new live off survives reopening")
        var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        legacy["filmOff"] = ["filmEdgeActive": true, "dateBackActive": true]
        var migrated = try JSONDecoder().decode(FrameEdit.self, from: JSONSerialization.data(withJSONObject: legacy))
        migrated.resolveFilmOffEdge(eligible: true)
        c.expect(!migrated.filmEdge.active && !migrated.appliesFilm, "old saved film-off photo reopens and exports borderless")
        var restored = migrated
        restored.setAppliesFilm(true)
        c.expect(restored.filmEdge.active && restored.dateBack.active, "film on restores suspended choices")
        migrated.setFilmEdgeActive(true)
        c.expect(migrated.filmOff?.liveEdgeVersion == 1 && migrated.filmEdge.active, "explicit switch releases legacy edge")
        var raw = migrated
        raw.resolveFilmOffEdge(eligible: false)
        c.expect(!raw.filmEdge.active, "unsupported original suspends the legacy edge")
        raw.setAppliesFilm(true)
        c.expect(raw.filmEdge.active && raw.dateBack.active, "film on restores both on that original")
    } catch { c.expect(false, "edge-only persistence: \(error)") }
}

/// A P3 green outside sRGB, at Full in an sRGB-recipe canvas and reduced on a P3 page.
func edgeColourChecks(_ c: inout Checker) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
    catch { c.expect(false, "fixture directory: \(error)"); return }
    defer { try? FileManager.default.removeItem(at: dir) }
    jpegFillChecks(&c, in: dir)
    let file = dir.appendingPathComponent("green.tif")
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!, srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
    func image(_ w: Int, _ h: Int, _ space: CGColorSpace, green: Bool = false) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: 0,
                                  space: space, bitmapInfo: info),
              let ink = CGColor(colorSpace: space, components: [0, green ? 1 : 0, 0, 1]) else { return nil }
        ctx.setFillColor(ink)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
    guard let src = image(12, 8, p3, green: true), let dst = CGImageDestinationCreateWithURL(file as CFURL, "public.tiff" as CFString, 1, nil),
          let page = image(20, 20, p3), let recipe = image(20, 20, srgb) else { c.expect(false, "P3 fixture"); return }
    CGImageDestinationAddImage(dst, src, [kCGImagePropertyOrientation: 6] as CFDictionary)
    let fullRect = CGRect(x: 2, y: 3, width: 8, height: 12)
    let small = CGRect(x: 2, y: 3, width: 4, height: 6)
    guard CGImageDestinationFinalize(dst), let source = EdgeOnlyComposite.Source(file) else { c.expect(false, "write P3 TIFF"); return }
    c.expect(source.matches(fullRect), "orientation 6 swaps metadata dimensions before decode")
    c.expect((try? EdgeOnlyComposite.originalInEdge(recipe, rect: small, source: file)) == nil, "Full refuses a reduced rect")
    guard let exact = try? EdgeOnlyComposite.originalInEdge(recipe, rect: fullRect, source: file),
          let preview = try? EdgeOnlyComposite.originalInEdge(page, rect: small, source: file, preview: true) else {
        c.expect(false, "source composited at full and preview sizes"); return
    }
    let sourceICC = source.rgb?.copyICCData() as Data?
    c.expect(sourceICC != nil && exact.colorSpace?.copyICCData() as Data? == sourceICC, "sRGB recipe preserves source ICC")
    for (picture, rect) in [(exact, fullRect), (preview, small)] {
        guard let ctx = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 16, bytesPerRow: 160,
                                  space: p3, bitmapInfo: info), let data = ctx.data else { c.expect(false, "P3 readback"); return }
        ctx.draw(picture, in: CGRect(x: 0, y: 0, width: 20, height: 20))
        let rgb = data.assumingMemoryBound(to: UInt16.self)
        var correct = picture.bitsPerComponent == 16
        for y in 0..<20 {
            for x in 0..<20 {
                let inside = rect.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
                let i = 4 * (20 * y + x)
                correct = correct && rgb[i] == 0 && rgb[i + 1] == (inside ? UInt16.max : 0) && rgb[i + 2] == 0
            }
        }
        c.expect(correct, "saturated source patch and border at \(rect) in Display P3")
    }
    // One saturated patch at fit size, at detail size and in the file. Include sRGB → Display P3.
    for space in [srgb, p3] {
        let swatch = dir.appendingPathComponent(space == srgb ? "sRGB-patch.tif" : "P3-patch.tif")
        let size = PixelSize(width: 120, height: 80)
        var r = FilmEdgeRequest(format: .f135, cameraSeed: 17, frameSeed: 70)
        r.edgeOnlyFit = .whole
        guard let patch = image(size.width, size.height, space, green: true),
              let writer = CGImageDestinationCreateWithURL(swatch as CFURL, "public.tiff" as CFString, 1, nil),
              let full = EdgeOnlyComposite.plan(r, picture: size),
              let fit = EdgeOnlyComposite.plan(r, picture: size.scaled(toLongEdge: 48)),
              let page = image(fit.geometry.out.width, fit.geometry.out.height, p3),
              let base = image(full.geometry.out.width, full.geometry.out.height, srgb) else {
            c.expect(false, "make three-size patch"); continue
        }
        CGImageDestinationAddImage(writer, patch, nil)
        guard CGImageDestinationFinalize(writer),
              let small = try? fit.originalInEdge(page, source: swatch, preview: true),
              let file = try? full.originalInEdge(base, source: swatch),
              let source = try? full.originalPicture(source: swatch, bits: 16, preview: false),
              let tile = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 16, bytesPerRow: 32,
                                   space: p3, bitmapInfo: info) else { c.expect(false, "render three-size patch"); continue }
        func sample(_ picture: CGImage, at point: CGPoint) -> [UInt16]? {
            guard let read = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 16, bytesPerRow: 8,
                                       space: p3, bitmapInfo: info), let bytes = read.data else { return nil }
            let x = floor(point.x), y = floor(point.y)
            read.draw(picture, in: CGRect(x: -x, y: y + 1 - CGFloat(picture.height), width: CGFloat(picture.width), height: CGFloat(picture.height)))
            return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt16.self), count: 3))
        }
        let centre = CGPoint(x: full.rect.midX, y: full.rect.midY)
        let expected = sample(file, at: centre)
        let fitted = sample(small, at: CGPoint(x: fit.rect.midX, y: fit.rect.midY))
        for step in [CGFloat(1), 1.5] {
            source.draw(in: tile, origin: centre, step: step)
            let zoom = tile.makeImage().flatMap { sample($0, at: CGPoint(x: 1, y: 2)) }
            c.expect(expected != nil && zoom == expected && fitted == expected, "fit, zoom and Full patch agree in Display P3 at step \(step)")
        }
    }
    // A rotated TIFF with low bits and distinct corners catches an 8-bit thumbnail used as the Full source.
    guard let patch = CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 16, bytesPerRow: 24, space: p3,
                                bitmapInfo: info), let bytes = patch.data?.assumingMemoryBound(to: UInt16.self) else {
        c.expect(false, "16-bit patch"); return
    }
    let values: [UInt16] = [1234, 2345, 3456, 4567, 5678, 6789]
    for (i, value) in values.enumerated() { bytes[4 * i] = value }
    guard let patchImage = patch.makeImage() else { c.expect(false, "16-bit patch image"); return }
    let rotations = [values, [3456,2345,1234,6789,5678,4567], Array(values.reversed()),
                     [4567,5678,6789,1234,2345,3456], [1234,4567,2345,5678,3456,6789],
                     [4567,1234,5678,2345,6789,3456], [6789,3456,5678,2345,4567,1234], [3456,6789,2345,5678,1234,4567]]
    for (i, expected) in rotations.enumerated() {
        let url = dir.appendingPathComponent("orientation-\(i + 1).tif")
        guard let tiff = CGImageDestinationCreateWithURL(url as CFURL, "public.tiff" as CFString, 1, nil) else {
            c.expect(false, "16-bit TIFF destination"); return
        }
        CGImageDestinationAddImage(tiff, patchImage, [kCGImagePropertyOrientation: i + 1] as CFDictionary)
        let w = i < 4 ? 3 : 2, h = i < 4 ? 2 : 3
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        guard CGImageDestinationFinalize(tiff), let canvas = image(w, h, srgb),
              let made = try? EdgeOnlyComposite.originalInEdge(canvas, rect: rect, source: url),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: p3, bitmapInfo: info),
              let output = ctx.data?.assumingMemoryBound(to: UInt16.self) else { c.expect(false, "oriented Full TIFF"); continue }
        ctx.draw(made, in: rect)
        c.expect((0..<6).map { output[4 * $0] } == expected, "Full keeps low bits for orientation \(i + 1)")
    }
    // Off-centre, asymmetric RGB samples detect a flipped crop, resampling or a swapped channel.
    let size = PixelSize(width: 151, height: 81)
    var request = FilmEdgeRequest(format: .f6x6, cameraSeed: 19, frameSeed: 701, turn: 1)
    request.edgeOnlyWindow = CGRect(x: 0.45, y: 0.1, width: 0.5, height: 0.8)
    guard let fill = EdgeOnlyComposite.plan(request, picture: size),
          let canvas = image(fill.geometry.out.width, fill.geometry.out.height, srgb) else {
        c.expect(false, "Fill pixel proof plan"); return
    }
    for (uti, bits) in [("public.png", 8), ("public.tiff", 16)] {
        let file = dir.appendingPathComponent(uti)
        let flags = bits == 16 ? info : CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: bits,
                                  bytesPerRow: size.width * 4 * bits / 8, space: p3, bitmapInfo: flags),
              let data = ctx.data, let writer = CGImageDestinationCreateWithURL(file as CFURL, uti as CFString, 1, nil)
        else { c.expect(false, "make Fill source"); continue }
        func sample(_ x: Int, _ y: Int, _ ch: Int) -> UInt16 {
            let v = (x * 113 + y * 947 + ch * 3571) % (bits == 16 ? 65536 : 256)
            return UInt16(bits == 16 ? v : v * 257)
        }
        for y in 0..<size.height {
            for x in 0..<size.width {
                for ch in 0..<3 {
                    let v = sample(x, y, ch), offset = (y * size.width + x) * 4 + ch
                    if bits == 16 { data.assumingMemoryBound(to: UInt16.self)[offset] = v }
                    else { data.assumingMemoryBound(to: UInt8.self)[offset] = UInt8(v / 257) }
                }
            }
        }
        CGImageDestinationAddImage(writer, ctx.makeImage()!, nil)
        guard CGImageDestinationFinalize(writer), let made = try? fill.originalInEdge(canvas, source: file),
              let read = CGContext(data: nil, width: canvas.width, height: canvas.height, bitsPerComponent: 16,
                                   bytesPerRow: canvas.width * 8, space: p3, bitmapInfo: info),
              let pixels = read.data?.assumingMemoryBound(to: UInt16.self) else { c.expect(false, "compose Fill \(uti)"); continue }
        let output = dir.appendingPathComponent(uti + "-edge.tif")
        guard let tiff = CGImageDestinationCreateWithURL(output as CFURL, "public.tiff" as CFString, 1, nil)
        else { c.expect(false, "write Fill TIFF"); continue }
        CGImageDestinationAddImage(tiff, made, nil)
        guard CGImageDestinationFinalize(tiff), let encoded = EdgeOnlyComposite.Source(output),
              let decoded = CGImageSourceCreateImageAtIndex(encoded.image, 0, nil) else { c.expect(false, "read Fill TIFF"); continue }
        read.draw(decoded, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        var maxDiff = 0
        for y in 0..<Int(fill.rect.height) {
            for x in 0..<Int(fill.rect.width) {
                let index = (Int(fill.rect.minY + CGFloat(y)) * canvas.width + Int(fill.rect.minX) + x) * 4
                for ch in 0..<3 {
                    let expected = sample(Int(fill.exactSourceRect.minX) + x, Int(fill.exactSourceRect.minY) + y, ch)
                    maxDiff = max(maxDiff, abs(Int(pixels[index + ch]) - Int(expected)))
                }
            }
        }
        c.expect(maxDiff == 0, "Fill \(uti) compares every inner sample at its original coordinate; max diff \(maxDiff)")
        c.expect(decoded.bitsPerComponent == 16 && decoded.colorSpace?.copyICCData() as Data? == p3.copyICCData() as Data?,
                 "Fill TIFF preserves source ICC and depth")
        // The same off-centre, turned gate as the TIFF. Read a 1:1 zoom tile in Display P3.
        let tileOrigin = CGPoint(x: fill.rect.minX - 3, y: fill.rect.minY - 2)
        guard let original = try? fill.originalPicture(source: file, bits: 16, preview: false),
              let tile = CGContext(data: nil, width: 13, height: 11, bitsPerComponent: 16, bytesPerRow: 104,
                                   space: p3, bitmapInfo: info), let tileBytes = tile.data?.assumingMemoryBound(to: UInt16.self) else {
            c.expect(false, "prepare full-detail P3 tile"); continue
        }
        original.draw(in: tile, origin: tileOrigin)
        var tileMatches = true
        for y in 2..<11 {
            for x in 3..<13 {
                let i = ((Int(tileOrigin.y) + y) * canvas.width + Int(tileOrigin.x) + x) * 4
                tileMatches = tileMatches && (0..<3).allSatisfy { tileBytes[(y * 13 + x) * 4 + $0] == pixels[i + $0] }
            }
        }
        c.expect(tileMatches, "P3 detail tile matches the same original samples in the Full TIFF")
        if bits == 8 {
            let punched = FilmEdgeRequest(format: .sprocket135, cameraSeed: 19, frameSeed: 701)
            guard let p = EdgeOnlyComposite.plan(punched, picture: size), let base = image(p.geometry.out.width, p.geometry.out.height, srgb),
                  let proof = try? p.originalInEdge(base, source: file),
                  let holes = CGContext(data: nil, width: proof.width, height: proof.height, bitsPerComponent: 16,
                                        bytesPerRow: proof.width * 8, space: p3, bitmapInfo: info),
                  let values = holes.data?.assumingMemoryBound(to: UInt16.self) else { c.expect(false, "Full width hole proof"); continue }
            holes.draw(proof, in: CGRect(x: 0, y: 0, width: proof.width, height: proof.height))
            var punchedPixels = 0, intact = true
            for hole in p.geometry.holes {
                let centre = CGPoint(x: hole.midX, y: hole.midY).applying(p.geometry.filmToCanvas)
                let x = Int(floor(centre.x / p.geometry.px)), y = Int(floor(centre.y / p.geometry.px))
                if (0..<proof.width).contains(x), (0..<proof.height).contains(y),
                   p.gateRect.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) {
                    punchedPixels += 1
                    intact = intact && (0..<3).allSatisfy { values[(y * proof.width + x) * 4 + $0] == 0 }
                }
            }
            c.expect(punchedPixels > 0 && intact, "the exposed picture leaves the engine's holes intact")
        }
        if bits == 8, let preview = try? fill.originalInEdge(canvas, source: file, preview: true) {
            read.draw(preview, in: CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
            let x = Int(fill.rect.midX), y = Int(fill.rect.midY)
            let sx = x - Int(fill.rect.minX) + Int(fill.exactSourceRect.minX)
            let sy = y - Int(fill.rect.minY) + Int(fill.exactSourceRect.minY)
            c.expect((0..<3).allSatisfy { pixels[(y * canvas.width + x) * 4 + $0] == sample(sx, sy, $0) },
                     "P3 preview uses the same off-centre source crop")
        } else if bits == 8 { c.expect(false, "Fill preview without a source image") }
    }

}

/// Compare the TIFF's stored samples to an independent, full-image JPEG decode. The native
/// 135 gate is 36.25 × 24.3 mm; a nominal 3:2 photo still loses eight pixels on either side.
private func jpegFillChecks(_ c: inout Checker, in dir: URL) {
    let w = 3000, h = 2000
    let jpeg = dir.appendingPathComponent("135-source.jpg"), tiff = dir.appendingPathComponent("135-edge.tif")
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let rgb8 = CGImageAlphaInfo.noneSkipLast.rawValue
    let rgb16 = rgb8 | CGBitmapInfo.byteOrder16Little.rawValue
    guard let pattern = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: space, bitmapInfo: rgb8), let data = pattern.data,
          let writer = CGImageDestinationCreateWithURL(jpeg as CFURL, "public.jpeg" as CFString, 1, nil)
    else { c.expect(false, "make 3:2 JPEG"); return }
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            bytes[i] = UInt8(truncatingIfNeeded: x / 9 + y)
            bytes[i+1] = (x + y) % 13 < 4 ? 255 : 0
            bytes[i+2] = UInt8(truncatingIfNeeded: x - 3 * y)
        }
    }
    CGImageDestinationAddImage(writer, pattern.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.92,
                               kCGImagePropertyOrientation: 1, kCGImagePropertyDPIWidth: 72, kCGImagePropertyDPIHeight: 72] as CFDictionary)
    guard CGImageDestinationFinalize(writer),
          let src = CGImageSourceCreateWithURL(jpeg as CFURL, nil),
          let raw = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
          let rgb = raw.colorSpace,
          let native = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8,
                                 space: rgb, bitmapInfo: rgb16),
          let plan = EdgeOnlyComposite.plan(.init(format: .f135), picture: .init(width: w, height: h)) else {
        c.expect(false, "decode and plan 135 JPEG"); return
    }
    native.setBlendMode(.copy)
    native.interpolationQuality = .none
    native.draw(raw, in: CGRect(x: 0, y: 0, width: w, height: h))
    c.expect(plan.sourceCrop == CGRect(x: 8, y: 0, width: 2984, height: h), "135 Fill uses the 3:2 JPEG's native crop")
    let out = plan.geometry.out
    guard let base = CGContext(data: nil, width: out.width, height: out.height, bitsPerComponent: 16, bytesPerRow: 0,
                               space: space, bitmapInfo: rgb16)?.makeImage(),
          let made = try? plan.originalInEdge(base, source: jpeg),
          let dest = CGImageDestinationCreateWithURL(tiff as CFURL, "public.tiff" as CFString, 1, nil) else {
        c.expect(false, "compose 135 JPEG"); return
    }
    CGImageDestinationAddImage(dest, made, nil)
    guard CGImageDestinationFinalize(dest), let written = CGImageSourceCreateWithURL(tiff as CFURL, nil),
          let file = CGImageSourceCreateImageAtIndex(written, 0, nil), file.bitsPerComponent == 16,
          let read = CGContext(data: nil, width: out.width, height: out.height, bitsPerComponent: 16, bytesPerRow: out.width * 8,
                               space: rgb, bitmapInfo: rgb16), let actual = read.data?.assumingMemoryBound(to: UInt16.self),
          let expected = native.data?.assumingMemoryBound(to: UInt16.self) else { c.expect(false, "read 135 JPEG TIFF"); return }
    read.draw(file, in: CGRect(x: 0, y: 0, width: out.width, height: out.height))
    var differences = 0, peak = 0
    for y in 0..<Int(plan.rect.height) {
        let a = actual + ((Int(plan.rect.minY) + y) * out.width + Int(plan.rect.minX)) * 4
        let e = expected + ((Int(plan.exactSourceRect.minY) + y) * w + Int(plan.exactSourceRect.minX)) * 4
        for x in 0..<Int(plan.rect.width) {
            for ch in 0..<3 {
                let d = abs(Int(a[4*x+ch]) - Int(e[4*x+ch]))
                if d != 0 { differences += 1; peak = max(peak, d) }
            }
        }
    }
    withExtendedLifetime((read, native)) {}
    c.expect(differences == 0, "135 JPEG Fill TIFF vs full decode: \(differences) differing RGB samples, max \(peak)")
    c.expect(file.colorSpace?.copyICCData() as Data? == rgb.copyICCData() as Data?, "135 JPEG Fill keeps source ICC")
}

func edgePasteChecks(_ c: inout Checker) throws {
    var source = FrameEdit()
    source.setAppliesFilm(false)
    source.setFilmEdgeActive(true)
    source.filmEdge.edgeOnlyFit = .whole
    var clip = SettingsClip(groups: [.filmEdgeAndDateBack], settings: source, sourceName: "test")
    let size = PixelSize(width: 32, height: 24)
    let held = try JSONDecoder().decode(SettingsClip.self, from: JSONEncoder().encode(clip))
    var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(clip)) as! [String: Any]
    legacy.removeValue(forKey: "edgeOnly")
    let older = try JSONDecoder().decode(SettingsClip.self, from: JSONSerialization.data(withJSONObject: legacy))
    c.expect(older.edgeOnly, "old clipboard recovers only an explicitly live source edge")
    var off = FrameEdit.default
    off.setAppliesFilm(false)
    for (path, carried) in [("export", clip), ("clipboard", held), ("preset", clip.transferable)] {
        for target in [FrameEdit.default, off] {
            var pasted = carried.applied(to: target, picture: size)
            pasted.resolveFilmOffEdge(eligible: true)
            c.expect(carried.edgeOnly && !pasted.appliesFilm && pasted.filmEdge.active
                     && pasted.filmOff?.liveEdgeVersion == 1 && pasted.filmEdge.edgeOnlyFit == .whole,
                     "\(path) pastes explicit Whole onto either film state")
        }
    }
    for target in [FrameEdit.default, off] {
        let plain = SettingsClip(groups: [.filmEdgeAndDateBack], settings: source, sourceName: "").forRecipient(allowsEdgeOnly: false)
        let closedRAW = plain.applied(to: target, picture: size)
        var openRAW = clip.applied(to: target, picture: size)
        openRAW.resolveFilmOffEdge(eligible: false)
        c.expect(closedRAW == openRAW && openRAW.appliesFilm == target.appliesFilm && openRAW.filmOff == target.filmOff
                 && (openRAW.appliesFilm || !openRAW.filmEdge.active), "open and closed RAWs keep their film switch")
        let closedStill = clip.forRecipient(allowsEdgeOnly: true).applied(to: target, picture: size)
        c.expect(closedStill.filmOff?.liveEdgeVersion == 1 && closedStill.filmEdge.active && closedStill.filmEdge.edgeOnlyFit == .whole
                 && closedStill.filmBeforePaste == nil, "closed still receives a complete undoable edge-only edit")
    }
    let plain = SettingsClip(groups: [.filmEdgeAndDateBack], settings: .default, sourceName: "")
    let bytes = try JSONEncoder().encode(plain)
    c.expect(!String(decoding: bytes, as: UTF8.self).contains("\"edgeOnly\""), "ordinary clip keeps its encoding")
    clip.groups = [.filmAndPaper]
    c.expect(clip.applied(to: .default, picture: size).appliesFilm, "edge-only flag acts only with the edge group")

    // A JPEG (`FrameEdit.filmLocked`, 2026-12-27): the film can never be put on, whoever asks; the film edge can.
    var jpeg = FrameEdit.default
    jpeg.lockFilm()
    var asked = jpeg
    asked.setAppliesFilm(true)
    c.expect(asked == jpeg && asked.filmLocked && !asked.appliesFilm, "a JPEG's film stays off when it is switched on")
    let kept = try JSONDecoder().decode(FrameEdit.self, from: JSONEncoder().encode(jpeg))
    c.expect(kept == jpeg && kept.filmLocked, "a JPEG's lock survives a save")
    var edged = kept
    edged.setFilmEdgeActive(true)
    edged.resolveFilmOffEdge(eligible: true)
    c.expect(edged.filmEdge.active && edged.filmLocked && !edged.appliesFilm, "a JPEG takes a film edge with no film")
    var fromFilm = FrameEdit.default
    fromFilm.filmEdge.active = true; fromFilm.dateBack.active = true
    fromFilm.adjustments.exposure = 0.5
    let everything = SettingsClip(groups: Set(ClipboardGroup.offered), settings: fromFilm, sourceName: "")
    for clip in [everything, everything.forRecipient(allowsEdgeOnly: true)] {
        var pasted = clip.applied(to: jpeg, picture: size)
        pasted.resolveFilmOffEdge(eligible: true)
        c.expect(pasted.filmLocked && !pasted.appliesFilm && !pasted.dateBack.active, "a film photo's settings put no film on a JPEG")
        c.expect(pasted.filmEdge.active && pasted.adjustments.exposure == 0.5, "its film edge and its grade are taken")
    }
    let away = SettingsClip(groups: Set(ClipboardGroup.offered), settings: edged, sourceName: "").applied(to: .default, picture: size)
    c.expect(!away.filmLocked, "a JPEG's settings lock no other photo")
    var older2 = FrameEdit.default
    older2.setAppliesFilm(false); older2.setAppliesFilm(true)
    c.expect(older2.appliesFilm && !older2.filmLocked, "a photo from before the rule keeps its switch")
    let plainOff = try JSONEncoder().encode(off)
    c.expect(!String(decoding: plainOff, as: UTF8.self).contains("cameraDeveloped"), "a film switched off by hand keeps its encoding")
}

@main
enum Main {
    static func main() {
        // The engine's format table (API-SPEC §24), as the app reads it from its engine: every check below lays the
        // cine gauges out with it (`cineChecks` also takes it away, and puts it back).
        if let table = FileManager.default.contents(atPath: "tools/overscan_formats.json") { EngineGauges.publish(json: table) }
        func run(_ rules: Rules, quiet: Bool) -> Checker {
            var c = Checker(quiet: quiet)
            stepChecks(&c, rules)
            jumpChecks(&c, rules)
            frameNumberChecks(&c, rules)
            optionChecks(&c, rules)
            holesRowChecks(&c, rules)
            viewChecks(&c, rules)
            cineChecks(&c)
            if !quiet {
                edgeOnlyChecks(&c); rollChecks(&c); edgeColourChecks(&c)
                do { try edgePasteChecks(&c) } catch { c.expect(false, "clipboard round trip failed") }
            }
            return c
        }
        if CommandLine.arguments.contains("--self-test") {
            var caught = 0
            let rules = Rules.broken
            for rule in rules {
                if run(rule, quiet: true).failed == 0 { print("  NOT CAUGHT: \(rule.name)") } else { caught += 1 }
            }
            print("film edge steps self-test: \(caught) of \(rules.count) broken rules caught")
            exit(caught == rules.count ? 0 : 1)
        }
        let c = run(Rules(), quiet: false)
        print("film edge steps checks: \(c.passed) passed, \(c.failed) failed")
        exit(c.failed == 0 ? 0 : 1)
    }
}
