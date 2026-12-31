//  stock_compare_selftest.swift — 胶片对比's rules (`Sources/Services/StockPreviewCompare.swift`) and what a candidate is
//  rendered with (`StockPreviewRules.edit` for a `.compare` card).
//
//      tools/selftest.sh                # the checks
//      tools/selftest.sh --self-test    # each broken rule below must be caught
//
//  What it holds:
//
//  - **two to four films**: a fifth is refused and nothing moves; the numbers are the order they went in, and a film
//    taken out moves the later ones up; the page opens from two and closes under two;
//  - **each view on a candidate**: the split's two sides are two films whatever is put in or taken out, a film put on
//    the side the other holds swaps them, the frame's own film opens on the left and alone; a film taken out is
//    replaced by its neighbour, never by the list's first; ← → go round;
//  - **the side-by-side's grid shows each picture largest**: upright pictures in one row, wide ones two by two, two
//    wide ones side by side in a wide room, a fifth row never;
//  - **the linked zoom keeps the point under the pointer**, holds 1…4×, and never shows past the picture's edge;
//  - **the films are a photograph's** (the owner, 2026-12-26): another photograph starts with none, the same one again
//    keeps them, the page gone and back on the same photograph keeps them; what the photograph before had in is
//    kept beside, to take in one click, and only where it was enough to compare;
//  - **saved sets**: two to four films under a cleaned name, a name another set has replaces that set, 24 at the most;
//    renamed (never onto another's name), deleted, written and read back whole (and nonsense read as none); applied,
//    a film the catalogue no longer has is named and the others are put in, in the set's order;
//  - **a candidate is what keeping it gives**: another film is the frame loaded as a tap on its card loads it (its
//    own paper, DI off, a slide scanned); the frame's own film is the frame as it stands (a paper picked since, No
//    Paper); a compare card has its own slot and is never a film card's id.

import Foundation
import SwiftUI

// `Stock.color` is the app's (`Theme.swift`, which is not compiled here). Nothing below looks at a colour.
extension Color {
    init(hexString: String) { self = .gray }
}

struct Checker {
    var passed = 0
    var failed: [String] = []
    let quiet: Bool
    mutating func expect(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed.append(what); if !quiet { print("  FAIL  \(what)") } }
    }
}

enum Broken: String, CaseIterable {
    case none
    case fifthSwapsFirst = "a fifth film takes the first one's place"
    case splitOneFilm = "the split's two sides can be one film"
    case removedGoesToFirst = "a film taken out is replaced by the list's first"
    case opensAnywhere = "the compare opens on the list's first, not the frame's film"
    case gridOneRow = "the side-by-side is always one row"
    case zoomAboutMiddle = "the wheel zooms about the middle, not the pointer"
    case zoomPastEdge = "a zoomed picture can be moved past its edge"
    case currentReloaded = "the frame's own film is shown on its own paper, not as the frame stands"
    case keepsPaper = "another film keeps the frame's paper"
    case fullAtFit = "the render at full size is asked for at the fit"
    case fullDetailStuck = "a detail stays where it was made while the picture moves"
    case fullOverEdge = "a film edge's photograph is rendered at full size under its card"
    case filmsFollowPhoto = "another photograph keeps the last one's films"
    case sameNameTwice = "a set saved under a name another has is a second set of that name"
    case missingDropped = "a saved film the catalogue no longer has is dropped without a word"
    case setsForgotten = "the saved sets do not come back from what was kept"
    case renameOntoAnother = "a set can be renamed to another set's name"
}

func run(_ broken: Broken, catalog: StockCatalog, quiet: Bool) -> Checker {
    var c = Checker(quiet: quiet)

    // MARK: the list
    func add(_ l: inout StockCompareList, _ f: String) -> Bool {
        if broken == .fifthSwapsFirst, l.isFull {
            let first = l.films[0]; l.remove(first); return l.add(f)
        }
        return l.add(f)
    }
    var l = StockCompareList()
    c.expect(!l.canOpen, "nothing to compare: the page cannot open")
    c.expect(add(&l, "a") && !l.canOpen, "one film: not yet")
    c.expect(add(&l, "b") && l.canOpen, "two films: the page opens")
    c.expect(!add(&l, "b") && l.count == 2, "a film already in is not put in twice")
    c.expect(add(&l, "c") && add(&l, "d") && l.isFull, "four films: full")
    c.expect(!add(&l, "e") && l.films == ["a", "b", "c", "d"], "a fifth is refused, and nothing moves")
    c.expect(l.number(of: "c") == 3 && l.number(of: "e") == nil, "numbers are the order they went in")
    var t = l
    c.expect(t.toggle("b") == .removed && t.number(of: "c") == 2, "a film taken out moves the later ones up")
    c.expect(t.toggle("e") == .added(4), "toggled in, it is numbered last")
    c.expect(l.toggle("e") == .full && l.count == 4, "toggled in when full: refused")
    var two = StockCompareList(); _ = two.add("a"); _ = two.add("b"); two.remove("a")
    c.expect(!two.canOpen, "taken under two, the page closes")

    // MARK: the views
    /// The split's two sides after a film is put on one of them.
    func sides(_ l: StockCompareList, _ f: String, _ side: StockCompareSide) -> (left: String?, right: String?) {
        if broken == .splitOneFilm { return side == .left ? (f, l.right) : (l.left, f) }
        var m = l
        m.put(f, on: side)
        return (m.left, m.right)
    }
    var v = StockCompareList()
    for f in ["a", "b", "c"] { _ = v.add(f) }
    if broken == .opensAnywhere { v.open(on: "") } else { v.open(on: "b") }
    c.expect(v.left == "b" && v.right == "a" && v.showing == "b", "opened on the frame's film: on the left, and alone")
    let swapped = sides(v, "a", .left)
    c.expect(swapped.left == "a" && swapped.right == "b", "a film put on the side the other holds swaps them")
    let other = sides(v, "c", .right)
    c.expect(other.left == "b" && other.right == "c", "the right side put on another film")
    let same = sides(v, "b", .right)
    c.expect(same.left != same.right && same.right == "b", "the split's two sides are two films")
    var r = StockCompareList()
    for f in ["a", "b", "c", "d"] { _ = r.add(f) }
    r.open(on: "c")
    if broken == .removedGoesToFirst { r.remove("c"); r.show("a") } else { r.remove("c") }
    c.expect(r.showing == "d", "the film shown taken out: its neighbour is shown, not the first")
    c.expect(r.left != nil && r.right != nil && r.left != r.right, "the split still shows two films")
    r.step(1)
    c.expect(r.showing == "a", "→ from the last goes round to the first")
    r.step(-1)
    c.expect(r.showing == "d", "← from the first goes round to the last")
    c.expect(r.show(number: 2) && r.showing == "b", "2 shows the second")
    c.expect(!r.show(number: 4) && r.showing == "b", "a number with no film changes nothing")

    // MARK: whose films: a photograph's
    var choice = StockCompareChoice()
    c.expect(!choice.belongs(to: "p1") && choice.photo == "p1", "the first photograph opened: nothing to empty")
    for f in ["a", "b", "c"] { _ = choice.list.add(f) }
    c.expect(!choice.belongs(to: "p1") && choice.list.films == ["a", "b", "c"], "the same photograph again keeps its films")
    c.expect(!choice.belongs(to: nil) && choice.list.count == 3, "the develop page gone: the films wait for it")
    c.expect(!choice.belongs(to: "p1") && choice.list.count == 3, "and back on the same photograph they are still chosen")
    let changed: Bool = {
        if broken == .filmsFollowPhoto { var keep = choice; _ = keep.belongs(to: "p2"); choice = StockCompareChoice(); _ = choice.belongs(to: "p2"); choice.list = { var l = StockCompareList(); for f in ["a", "b", "c"] { _ = l.add(f) }; return l }(); _ = keep; return true }
        return choice.belongs(to: "p2")
    }()
    c.expect(changed && choice.list.films.isEmpty && !choice.list.canOpen, "another photograph starts with no films chosen")
    if broken != .filmsFollowPhoto {
        c.expect(choice.before == ["a", "b", "c"], "what the photograph before had in is kept beside")
        _ = choice.list.add("z")
        c.expect(choice.belongs(to: "p3") && choice.before == ["a", "b", "c"] && choice.list.films.isEmpty,
                 "one film is no comparison: the next photograph still offers the last whole one")
        choice.takeBefore()
        c.expect(choice.list.films == ["a", "b", "c"] && choice.list.left != choice.list.right, "taken in one click, in their order")
        _ = choice.belongs(to: "p4")
        c.expect(choice.list.films.isEmpty && choice.before == ["a", "b", "c"], "and the photograph after that starts empty again")
    }
    var swap = StockCompareList()
    for f in ["a", "b"] { _ = swap.add(f) }
    swap.replace(with: ["x", "y", "x", "z", "w", "v"])
    c.expect(swap.films == ["x", "y", "z", "w"] && swap.left == "x" && swap.right == "y", "a set's films replace the ones in: four at the most, none twice")

    // MARK: the saved sets
    func film(_ id: String) -> StockCompareSet.Film { .init(id: id, name: id.uppercased()) }
    var sets = StockCompareSets()
    c.expect(sets.save(name: "  Evening\nthree  ", films: [film("a"), film("b"), film("c")], id: "1") == .added("1")
             && sets.sets.first?.name == "Evening three", "a set is kept under its name, on one line with no space round it")
    c.expect(sets.save(name: "   ", films: [film("a"), film("b")]) == .refused && sets.save(name: "One", films: [film("a")]) == .refused
             && sets.sets.count == 1, "no name, or one film: not kept")
    c.expect(sets.save(name: "Five", films: ["a", "b", "c", "d", "e", "a"].map(film), id: "2") == .added("2")
             && sets.set("2")?.films.map(\.id) == ["a", "b", "c", "d"], "four films at the most, none twice")
    let again: StockCompareSets.Saved = {
        if broken == .sameNameTwice { return sets.save(name: "EVENING three (2)", films: [film("x"), film("y")], id: "3") }
        return sets.save(name: "EVENING three", films: [film("x"), film("y")], id: "3")
    }()
    c.expect(again == .replaced("1") && sets.sets.count == 2 && sets.set("1")?.films.map(\.id) == ["x", "y"],
             "a name a set has already, whatever its capitals, replaces that set's films")
    c.expect(sets.freeName("Compare") == "Compare 1", "the first free name")
    _ = sets.save(name: "Compare 1", films: [film("a"), film("b")], id: "4")
    c.expect(sets.freeName("Compare") == "Compare 2", "and the next one")
    let renamed: Bool = {
        if broken == .renameOntoAnother { return sets.rename("4", to: "Five (again)") }
        return sets.rename("4", to: "Five")
    }()
    c.expect(!renamed && sets.set("4")?.name == "Compare 1", "a set is not renamed to another set's name")
    c.expect(sets.rename("4", to: " Night ") && sets.set("4")?.name == "Night" && !sets.rename("4", to: " "), "renamed; never to nothing")
    c.expect(sets.rename("4", to: "night"), "its own name in other capitals is its own")
    // Kept and read back.
    let back: StockCompareSets = broken == .setsForgotten ? StockCompareSets(data: Data("[]".utf8)) : StockCompareSets(data: sets.data)
    c.expect(back == sets && back.sets.map(\.id) == ["1", "2", "4"], "the sets come back whole, in their order")
    c.expect(StockCompareSets(data: Data("nonsense".utf8)).sets.isEmpty && StockCompareSets(data: nil).sets.isEmpty, "what cannot be read is no sets")
    // Applied: what the catalogue has, and by name what it has not.
    var mixed = StockCompareSets()
    _ = mixed.save(name: "Old", films: [film("a"), .init(id: "gone", name: "Agfa Ultra 50"), film("c")], id: "9")
    let applied: StockCompareSets.Applied? = {
        let a = mixed.applied("9") { $0 != "gone" }
        if broken == .missingDropped { return a.map { .init(films: $0.films, missing: []) } }
        return a
    }()
    c.expect(applied?.films == ["a", "c"] && applied?.missing == ["Agfa Ultra 50"], "a film that is gone is named; the others are put in, in the set's order")
    c.expect(mixed.applied("9") { _ in true }?.missing.isEmpty == true && mixed.applied("none") { _ in true } == nil, "nothing is said where nothing is gone")
    mixed.delete("9")
    c.expect(mixed.sets.isEmpty, "deleted")
    var many = StockCompareSets()
    for n in 0..<StockCompareSets.most { _ = many.save(name: "Set \(n)", films: [film("a"), film("b")]) }
    c.expect(many.save(name: "One more", films: [film("a"), film("b")]) == .refused && many.sets.count == StockCompareSets.most,
             "\(StockCompareSets.most) sets at the most")
    c.expect(many.save(name: "set 3", films: [film("x"), film("y")]) != .refused, "but a set it has can still be replaced")

    // MARK: the grid
    func plan(_ n: Int, _ a: Double, _ w: Double, _ h: Double) -> StockCompareGrid.Plan {
        if broken == .gridOneRow {
            let wTile = (w - 18 * Double(n - 1)) / Double(n), hTile = h - 46
            let pw = min(wTile, hTile * a)
            return .init(columns: n, rows: 1, width: pw, height: pw / a)
        }
        return StockCompareGrid.plan(count: n, aspect: a, width: w, height: h, gap: 18, label: 46)
    }
    let upright = plan(3, 2.0 / 3.0, 1226, 832)
    c.expect(upright.columns == 3 && upright.rows == 1, "three upright pictures: one row")
    let wide = plan(4, 1.5, 1226, 832)
    c.expect(wide.columns == 2 && wide.rows == 2, "four wide pictures: two by two")
    let twoWide = plan(2, 1.5, 1226, 832)
    c.expect(twoWide.columns == 2 && twoWide.rows == 1, "two wide pictures in a wide room: side by side")
    let threeWide = plan(3, 1.5, 1226, 832)
    c.expect(threeWide.rows == 2 && threeWide.columns == 2, "three wide pictures: two rows, the largest")
    c.expect(abs(upright.width / upright.height - 2.0 / 3.0) < 1e-9, "a tile's picture keeps the photograph's shape")
    c.expect(upright.width * 3 + 36 <= 1226 + 1e-6 && upright.height + 46 <= 832 + 1e-6, "the tiles fit the room")

    // MARK: the zoom
    func zoom(_ v: StockCompareViewport, _ s: Double, _ px: Double, _ py: Double) -> StockCompareViewport {
        if broken == .zoomAboutMiddle { return StockCompareViewport(scale: s, x: v.x, y: v.y).clamped() }
        return v.zoomed(to: s, aboutX: px, y: py, width: 400, height: 600)
    }
    func under(_ v: StockCompareViewport, _ px: Double, _ py: Double) -> (Double, Double) {
        (v.x + (px - 200) / (400 * v.scale), v.y + (py - 300) / (600 * v.scale))
    }
    let z = zoom(.fit, 2, 300, 150)
    let before = under(.fit, 300, 150), after = under(z, 300, 150)
    c.expect(abs(before.0 - after.0) < 1e-9 && abs(before.1 - after.1) < 1e-9, "the point under the pointer stays under it")
    c.expect(zoom(.fit, 99, 200, 300).scale == StockCompareViewport.most && StockCompareViewport.most == 8, "the zoom stops at 8×")
    c.expect(zoom(z, 0.2, 200, 300) == .fit, "zoomed out past the fit: the fit, centred")
    let far: StockCompareViewport = {
        if broken == .zoomPastEdge { return StockCompareViewport(scale: 2, x: 0.5 + 900 / 800, y: 0.5) }
        return StockCompareViewport.panned(StockCompareViewport(scale: 2), dx: -900, dy: 0, width: 400, height: 600)
    }()
    c.expect(far.x <= 0.75 + 1e-9 && far.x >= 0.25 - 1e-9, "a drag never shows past the picture's edge")
    let o = StockCompareViewport(scale: 2, x: 0.25, y: 0.5).offset(width: 400, height: 600)
    c.expect(abs(o.x - 200) < 1e-9 && abs(o.y) < 1e-9, "the left half's middle in the middle: the picture moved right by half its zoomed width's quarter")

    // MARK: past the card's pixels: the render at full size
    func needs(_ v: StockCompareViewport, _ width: Double, _ scale: Double, _ pixels: Double) -> Bool {
        if broken == .fullAtFit { return pixels > 0 }
        return v.needsFull(width: width, screenScale: scale, pixels: pixels)
    }
    let fitSeen = StockCompareViewport.fit.visible
    c.expect(fitSeen == (0, 0, 1, 1), "at the fit the whole picture is seen")
    let halfSeen = StockCompareViewport(scale: 2).visible
    c.expect(halfSeen == (0.25, 0.25, 0.5, 0.5), "at 2× in the middle, its middle half")
    c.expect(!needs(.fit, 400, 2, 1600), "a 1,600 px picture in a tile 400 pt wide on a Retina screen: no render at full size at the fit")
    c.expect(!needs(StockCompareViewport(scale: 2.2), 400, 2, 1600), "nor a tenth past its pixels")
    c.expect(needs(StockCompareViewport(scale: 3), 400, 2, 1600), "at 3×: the render at full size")
    c.expect(!needs(StockCompareViewport(scale: 8), 400, 2, 0), "a picture not made yet asks for nothing")
    func placed(_ v: StockCompareViewport, _ r: (x: Double, y: Double, width: Double, height: Double)) -> (x: Double, y: Double, width: Double, height: Double) {
        if broken == .fullDetailStuck { return (0, 0, 400, 600) }
        return v.placed(r, width: 400, height: 600)
    }
    let made = StockCompareViewport(scale: 4, x: 0.4, y: 0.6)
    let atMade = placed(made, made.visible)
    c.expect(abs(atMade.x) < 1e-9 && abs(atMade.y) < 1e-9 && abs(atMade.width - 400) < 1e-9 && abs(atMade.height - 600) < 1e-9,
             "a detail of what is seen fills its frame")
    let moved = StockCompareViewport.panned(made, dx: 40, dy: -30, width: 400, height: 600)
    let atMoved = placed(moved, made.visible)
    c.expect(abs(atMoved.x - 40) < 1e-9 && abs(atMoved.y + 30) < 1e-9, "the picture dragged 40 pt right and 30 up: its detail with it")

    // MARK: what a candidate is rendered with
    let films = catalog.films
    guard let colour = films.first(where: { !$0.isPositive && !$0.isMonochrome && catalog.ownPaper(of: $0.id) != nil }),
          let slide = films.first(where: \.isPositive) else {
        c.expect(false, "the catalogue has a colour negative and a slide")
        return c
    }
    var frame = FrameEdit.default
    frame.params.load(film: colour.id, catalog: catalog)
    // A paper picked since, not the film's own.
    if let picked = catalog.papers.first(where: { $0.id != frame.params.printStock && catalog.canPrint(film: colour.id, on: $0.id) }) {
        frame.params.print(on: picked.id, catalog: catalog)
    }
    // Another colour negative whose own paper is not the one the frame is printed on: keeping the frame's paper shows.
    guard let other = films.first(where: { f in
        !f.isPositive && !f.isMonochrome && f.id != colour.id
            && catalog.ownPaper(of: f.id).map { $0 != frame.params.printStock } == true
    }) else {
        c.expect(false, "the catalogue has a colour negative whose own paper is not the frame's")
        return c
    }
    func edit(_ film: String, _ from: FrameEdit) -> FrameEdit {
        let e = StockPreviewRules.edit(StockPreviewRules.compareCard(film), from: from, catalog)
        if broken == .currentReloaded, film == from.params.filmStock { var r = from; r.params.load(film: film, catalog: catalog); return r }
        if broken == .keepsPaper, film != from.params.filmStock { var k = e; k.params.printStock = from.params.printStock; return k }
        return e
    }
    c.expect(edit(colour.id, frame) == frame, "the frame's own film is the frame as it stands, its paper picked since")
    var scanned = frame; scanned.params.scanFilm = true
    c.expect(edit(colour.id, scanned) == scanned, "…and as it stands with No Paper")
    var loaded = frame.params; loaded.load(film: other.id, catalog: catalog)
    c.expect(edit(other.id, frame).params == loaded, "another film is the frame loaded as a tap on its card loads it")
    c.expect(edit(other.id, frame).params.printStock == catalog.ownPaper(of: other.id), "…on its own paper")
    var di = frame; di.params.digitalIntermediate = true
    c.expect(!edit(other.id, di).params.digitalIntermediate, "…with the DI off")
    c.expect(edit(slide.id, frame).params.scanFilm, "a slide is scanned")
    var rest = edit(other.id, frame); rest.params = frame.params
    c.expect(rest == frame, "nothing but the film and its paper changes")
    let card = StockPreviewRules.compareCard(colour.id)
    let filmCard = StockPreviewRules.filmStrip(catalog).first { $0.film == colour.id }!
    c.expect(card.id != filmCard.id && card.slot != filmCard.slot && card.stock == colour.id,
             "a compare card is the film's, with its own id and slot")
    c.expect(StockPreviewRules.pick(card, film: other.id, paper: "") == .film(colour.id)
             && StockPreviewRules.pick(card, film: colour.id, paper: "") == nil, "keeping a candidate chooses its film; the film in use, nothing")

    // The render at full size: the candidate's edit, of the card's picture.
    func fullEdit(_ film: String, _ from: FrameEdit) -> FrameEdit? {
        if broken == .fullOverEdge { var e = edit(film, from); e.dateBack.active = false; return e }
        return StockPreviewRules.compareFullEdit(film, from: from, catalog)
    }
    var dated = frame; dated.dateBack.active = true
    let fullOther = fullEdit(other.id, dated)
    var bare = edit(other.id, dated); bare.dateBack.active = false
    c.expect(fullOther == bare, "at full size: the candidate's own edit, with no date back drawn on it")
    var edged = frame; edged.filmEdge.active = true
    c.expect(!edged.appliesFilm || fullEdit(other.id, edged) == nil, "a film edge's photograph keeps the card's pixels: its full render is another picture")
    return c
}

@main
struct StockCompareSelfTest {
    static func main() {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let catalog = StockCatalog(contentsOf: root.appendingPathComponent("Resources/StockCatalog.json")) else {
            print("stock compare checks: no catalogue at Resources/StockCatalog.json")
            exit(1)
        }
        let result = run(.none, catalog: catalog, quiet: false)
        print("stock compare checks: \(result.passed) passed, \(result.failed.count) failed")
        var status: Int32 = result.failed.isEmpty ? 0 : 1
        if CommandLine.arguments.contains("--self-test") {
            let broken = Broken.allCases.filter { $0 != .none }
            var caught = 0
            for b in broken {
                let r = run(b, catalog: catalog, quiet: true)
                if r.failed.isEmpty { print("  NOT CAUGHT  \(b.rawValue)") } else {
                    caught += 1
                    print("  caught  \(b.rawValue): \(r.failed.count) check(s) failed, e.g. \(r.failed[0])")
                }
            }
            print("stock compare self-test: \(caught) of \(broken.count) broken rules caught")
            if caught != broken.count { status = 1 }
        }
        exit(status)
    }
}
