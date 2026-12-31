//  held_edge_selftest.swift — `HeldEdgePlace`: Edit's crop on a picture without its film edge, against the finished one.
//
//      tools/selftest.sh       # with the other checks
//
//  Everything is measured where it matters, on the photograph: a point of what a page shows and the same point of what is
//  exported are taken to the original's pixels, each by its own way (the page's picture through its cut, the finished one
//  through `MaskFrame.finished`, which Edit's pass and the masks are held to by their own tests), and have to be one
//  point. The scan's tilt is the film's and is not carried over (`HeldEdgePlace`), so with a tilt the two may be that
//  tilt × the distance from the crop's middle apart, and not a hair more; without one, they are the same.
//
//  Films of six shapes; the gate cut about the photograph's middle, placed off it, straightened, turned and flipped, and a
//  photograph with a cut of its own; crops level, straightened, turned and flipped, over the film and off the photograph.

import CoreGraphics
import Foundation

@main struct HeldEdgeSelftest {
    static var passed = 0, failed = 0
    static func expect(_ ok: Bool, _ what: String, _ detail: String = "") {
        if ok { passed += 1; print("ok    \(what)\(detail.isEmpty ? "" : " (\(detail))")") } else { failed += 1; print("FAIL  \(what) (\(detail))") }
    }

    /// Repeatable numbers, 0..<1.
    struct Dice { var s: UInt64 = 20261227; mutating func roll() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) }
        mutating func roll(_ a: Double, _ b: Double) -> Double { a + (b - a) * roll() } }

    struct Film { var name: String, canvas: CGSize, gate: CGSize, off: CGSize }
    static let films = [Film(name: "135", canvas: CGSize(width: 40.4, height: 37), gate: CGSize(width: 36, height: 24), off: CGSize(width: 0.08, height: -0.05)),
                        Film(name: "135 upright", canvas: CGSize(width: 37, height: 40.4), gate: CGSize(width: 24, height: 36), off: CGSize(width: -0.06, height: 0.1)),
                        Film(name: "half", canvas: CGSize(width: 22, height: 37), gate: CGSize(width: 18, height: 24), off: .zero),
                        Film(name: "6x6", canvas: CGSize(width: 62, height: 63), gate: CGSize(width: 56, height: 56), off: CGSize(width: 0.1, height: 0.2)),
                        Film(name: "6x7", canvas: CGSize(width: 76, height: 63), gate: CGSize(width: 69.5, height: 56), off: CGSize(width: 0, height: -0.3)),
                        Film(name: "xpan", canvas: CGSize(width: 70, height: 37), gate: CGSize(width: 65, height: 24), off: CGSize(width: -0.2, height: 0))]

    static func box(_ f: Film, tilt: Double) -> MaskFrame.FilmBox {
        let r = CGRect(x: (f.canvas.width - f.gate.width) / 2 + f.off.width, y: (f.canvas.height - f.gate.height) / 2 + f.off.height, width: f.gate.width, height: f.gate.height)
        return MaskFrame.FilmBox(canvasMM: f.canvas, box: r, tilt: tilt, centre: CGPoint(x: r.midX, y: r.midY))
    }

    /// The gate's shape cut out of the photograph: the largest, made smaller and moved (as `FilmFraming.largest` and a
    /// placed one), under the photograph's own straighten, turns and flips.
    static func framing(_ f: Film, source s: CGSize, photo: Geometry, zoom: Double = 1, moved: CGSize = .zero) -> Geometry {
        var g = Geometry()
        g.quarterTurns = photo.quarterTurns; g.flipH = photo.flipH; g.flipV = photo.flipV
        let seen = f.gate.width / f.gate.height, ratio = g.quarterTurns % 2 == 0 ? seen : 1 / seen
        var w = s.width, h = s.width / ratio
        if h > s.height { h = s.height; w = h * ratio }
        w /= zoom; h /= zoom
        g.crop = CropRect(x: (1 - w / s.width) / 2 * (1 + moved.width), y: (1 - h / s.height) / 2 * (1 + moved.height), width: w / s.width, height: h / s.height)
        return photo.angle == 0 ? g : g.straightened(to: photo.angle, in: s)
    }

    /// A point of a picture cut by `crop` (its output, 0…1), in the picture.
    static func inPicture(_ p: CGPoint, _ crop: Geometry, _ size: CGSize) -> CGPoint { crop.isIdentity ? p : crop.sourcePoint(forOutput: p, imageSize: size) }

    /// What a case is made of, and the two ways to the original.
    struct Setup {
        var name: String, film: MaskFrame.FilmBox, framing: Geometry, bare: Geometry, source: CGSize
        var place: HeldEdgePlace { HeldEdgePlace(film: film, framing: framing, bare: bare, source: source)! }
        var bareSize: CGSize { bare.outputSize(for: source) }
        /// The export's point `p` in the original, in pixels.
        func exported(_ p: CGPoint, _ stored: Geometry) -> CGPoint {
            let q = MaskFrame.finished(picture: framing, source: source, film: film).apply(inPicture(p, stored.onFinished(film.canvasMM), film.canvasMM))
            return CGPoint(x: q.x * source.width, y: q.y * source.height)
        }
        /// The page's point `p`, its picture cut by `crop`.
        func shown(_ p: CGPoint, _ crop: Geometry) -> CGPoint {
            let q = bare.originalPoint(forOutput: inPicture(p, crop, bareSize), imageSize: source)
            return CGPoint(x: q.x * source.width, y: q.y * source.height)
        }
        /// How far apart the two are at the worst of the corners and the middle, less what the tilt accounts for.
        func apart(_ stored: Geometry, _ crop: Geometry) -> Double {
            let points = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0.5, y: 0.5)]
            let middle = shown(CGPoint(x: 0.5, y: 0.5), crop)
            return points.map { p in
                let a = exported(p, stored), b = shown(p, crop)
                return hypot(a.x - b.x, a.y - b.y) - hypot(b.x - middle.x, b.y - middle.y) * abs(film.tilt) * .pi / 180
            }.max()!
        }
    }

    static func setups(tilt: Double) -> [Setup] {
        let wide = CGSize(width: 6000, height: 4000), tall = CGSize(width: 4000, height: 6000)
        var turned = Geometry(); turned.quarterTurns = 1
        var flipped = Geometry(); flipped.flipH = true; flipped.quarterTurns = 2
        var level = Geometry(); level.angle = 5
        level = level.straightened(to: 5, in: wide)
        var out: [Setup] = []
        for f in films {
            for (word, source, photo) in [("lying", wide, Geometry()), ("standing", tall, Geometry()), ("turned", wide, turned), ("flipped", wide, flipped)] {
                out.append(Setup(name: "\(f.name), \(word)", film: box(f, tilt: tilt), framing: framing(f, source: source, photo: photo), bare: photo, source: source))
            }
            out.append(Setup(name: "\(f.name), placed", film: box(f, tilt: tilt), framing: framing(f, source: wide, photo: Geometry(), zoom: 1.4, moved: CGSize(width: 0.4, height: -0.6)), bare: Geometry(), source: wide))
            // Straightened, or with a cut of its own: the page develops what is in the gate (`OpenFrameSession.shownEdit`).
            let g = framing(f, source: wide, photo: level)
            out.append(Setup(name: "\(f.name), straightened", film: box(f, tilt: tilt), framing: g, bare: g, source: wide))
        }
        return out
    }

    static func main() {
        var dice = Dice()
        for tilt in [0.0, 0.31, -0.2] {
            var inside = (n: 0, worst: -Double.infinity, name: ""), box = inside, back = inside, film = inside
            var past = (n: 0, worst: -Double.infinity, name: "")
            var blank = 0, sliver = 0, kept = 0, old = 0, none = 0, noneKept = 0, shaped = 0, shapeKept = 0
            for s in setups(tilt: tilt) {
                let p = s.place, gate = s.film.box, c = s.film.canvasMM
                for _ in 0..<60 {
                    // A crop inside the gate, clear of the tilt's sliver.
                    var g = Geometry()
                    let angle = dice.roll() < 0.4 ? dice.roll(-20, 20) : 0
                    let w = dice.roll(0.15, angle == 0 ? 0.9 : 0.45) * gate.width, h = dice.roll(0.15, angle == 0 ? 0.9 : 0.45) * gate.height
                    let r = angle == 0 ? CGSize(width: w / 2, height: h / 2) : CGSize(width: hypot(w, h) / 2, height: hypot(w, h) / 2)
                    let m = 0.4, x = gate.width / 2 - r.width - m, y = gate.height / 2 - r.height - m
                    guard x > 0, y > 0 else { continue }
                    let mid = CGPoint(x: gate.midX + dice.roll(-x, x), y: gate.midY + dice.roll(-y, y))
                    g.crop = CropRect(x: (mid.x - w / 2) / c.width, y: (mid.y - h / 2) / c.height, width: w / c.width, height: h / c.height)
                    g.angle = angle
                    g.quarterTurns = Int(dice.roll(0, 4)); g.flipH = dice.roll() < 0.3; g.flipV = dice.roll() < 0.3
                    let on = p.onBare(g), off = s.apart(g, on)
                    inside.n += 1
                    if off > inside.worst { inside.worst = off; inside.name = s.name }
                    // The way it was: the same share of the page's own picture.
                    if s.apart(g, g) > 100 { old += 1 }
                    // On the crop page: opened, it is the same part; left alone, it is the same crop.
                    let page = p.onPage(g)
                    if p.stored(page, was: g) == g { kept += 1 }
                    // A box drawn there, on what of the photograph the film has: what is in it is what is exported.
                    var drawn = page
                    let there = CropRect(x: dice.roll(0, 0.4), y: dice.roll(0, 0.4), width: dice.roll(0.2, 0.6), height: dice.roll(0.2, 0.6))
                    drawn.crop = CropRect(x: p.seen.minX + there.x * p.seen.width, y: p.seen.minY + there.y * p.seen.height,
                                          width: there.width * p.seen.width, height: there.height * p.seen.height)
                    let middle = drawn.centre, (dw, dh) = (drawn.crop.width, drawn.crop.height)
                    var k = 1.0
                    while drawn.corners(in: s.bareSize).contains(where: { !p.seen.insetBy(dx: -1e-9, dy: -1e-9).contains($0) }) {
                        k *= 0.98
                        drawn.crop = CropRect(x: middle.x - dw * k / 2, y: middle.y - dh * k / 2, width: dw * k, height: dh * k)
                    }
                    let made = p.stored(drawn, was: g)
                    let gap = s.apart(made, drawn)
                    if gap > box.worst { box.worst = gap; box.name = s.name }
                    let again = p.onPage(made)
                    let moved = max(abs(again.crop.x - drawn.crop.x), abs(again.crop.y - drawn.crop.y), abs(again.crop.width - drawn.crop.width), abs(again.crop.height - drawn.crop.height))
                    if moved > back.worst { back.worst = moved; back.name = s.name }
                    if made.crop != .full, made.corners(in: c).contains(where: { q in let b = p.map.apply(q); return !p.gate.insetBy(dx: -1e-6, dy: -1e-6).contains(b) }) { sliver += 1 }
                    // A box anywhere on the photograph, past the gate too: level, the part of it the film has; none, no change.
                    var any = Geometry()
                    any.crop = CropRect(x: dice.roll(0, 0.7), y: dice.roll(0, 0.7), width: dice.roll(0.1, 0.3), height: dice.roll(0.1, 0.3))
                    let r2 = any.crop.rect.intersection(p.seen)
                    if r2.isNull || r2.width * s.bareSize.width < 1 || r2.height * s.bareSize.height < 1 {
                        none += 1
                        if p.stored(any, was: g).crop == g.crop && p.stored(any, was: g).angle == g.angle { noneKept += 1 }
                    } else if r2.width > 0.03, r2.height > 0.03 {
                        var part = Geometry(); part.crop = CropRect(x: r2.minX, y: r2.minY, width: r2.width, height: r2.height)
                        past.n += 1
                        let gap = s.apart(p.stored(any, was: g), part)
                        if gap > past.worst { past.worst = gap; past.name = s.name }
                        // Held to a ratio, or straightened: inside the gate and inside the box, its ratio kept.
                        any.aspect = .square
                        any.angle = dice.roll() < 0.5 ? dice.roll(-12, 12) : 0
                        any.crop.height = any.crop.width * s.bareSize.width / s.bareSize.height
                        let q = p.stored(any, was: g)
                        if q.crop != g.crop {
                            shaped += 1
                            let ratio = q.crop.width * c.width / (q.crop.height * c.height)
                            let clear = q.corners(in: c).allSatisfy { p.gate.insetBy(dx: -1e-6, dy: -1e-6).contains(p.map.apply($0)) }
                            if abs(ratio - 1) < 1e-3, clear, q.crop.width > 0.001 { shapeKept += 1 }
                        }
                    }
                }
                // Crops that take in the film, any way round: never anything but photograph, and all of it that is in the crop.
                for _ in 0..<60 {
                    var g = Geometry()
                    g.crop = CropRect(x: dice.roll(0, 0.6), y: dice.roll(0, 0.6), width: dice.roll(0.1, 0.9), height: dice.roll(0.1, 0.9))
                    g.angle = dice.roll() < 0.5 ? dice.roll(-15, 15) : 0
                    g = g.fitted(in: c)
                    let on = p.onBare(g)
                    if on.corners(in: s.bareSize).contains(where: { !p.seen.insetBy(dx: -1e-6, dy: -1e-6).contains($0) }) || on.crop.width <= 0 { blank += 1 }
                    guard g.angle == 0 else { continue }
                    // Level: the rectangle the two share, as the file has it.
                    let r = g.crop.rect.applying(CGAffineTransform(scaleX: c.width, y: c.height)).intersection(gate)
                    guard !r.isNull, r.width > 1, r.height > 1 else { continue }
                    var part = Geometry(); part.crop = CropRect(x: r.minX / c.width, y: r.minY / c.height, width: r.width / c.width, height: r.height / c.height)
                    let gap = s.apart(part, on)
                    film.n += 1
                    if gap > film.worst { film.worst = gap; film.name = s.name }
                }
            }
            let word = String(format: "tilt %+.2f°", tilt)
            // The scan's tilt moves the shared rectangle's own middle too: by the tilt at the gate's half diagonal.
            let reach = tilt == 0 ? 0 : 6000 * abs(tilt) * .pi / 180
            expect(inside.worst < 2, "\(word): a crop on the page is the part of the photograph in the file", String(format: "%d crops, %.2f px past the tilt at worst, %@", inside.n, inside.worst, inside.name))
            expect(old * 10 > inside.n * 9, "\(word): the stored share itself is another part", "\(old) of \(inside.n) more than 100 px off")
            expect(kept == inside.n, "\(word): the crop page left alone keeps the crop to the last digit", "\(kept) of \(inside.n)")
            expect(box.worst < 2 + reach, "\(word): a box drawn on the page is what is exported", String(format: "%.2f px past the tilt at worst, %@", box.worst, box.name))
            expect(sliver == 0, "\(word): and has no film in it", "\(sliver) with some")
            expect(back.worst < 0.001 + reach / 2000, "\(word): and is where it was drawn when the page opens again", String(format: "%.5f of the picture at worst, %@", back.worst, back.name))
            expect(past.worst < 2 + reach, "\(word): of a box drawn past the gate, the part the film has is exported", String(format: "%d boxes, %.2f px past the tilt at worst, %@", past.n, past.worst, past.name))
            expect(none == noneKept && none > 0, "\(word): a box with nothing of it changes nothing", "\(noneKept) of \(none)")
            expect(shaped == shapeKept && shaped > 0, "\(word): and a square one stays square, clear of the film", "\(shapeKept) of \(shaped)")
            expect(blank == 0, "\(word): a crop with film in it shows photograph alone", "\(blank) with something else")
            expect(film.worst < 2 + reach, "\(word): and all of it that is in the crop", String(format: "%d crops, %.2f px past the tilt at worst, %@", film.n, film.worst, film.name))
        }
        rules()
        for tilt in [0.0, 0.31] { follows(tilt: tilt, &dice) }
        followRules()
        print("held_edge_selftest: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    // MARK: the edge switched, or another film taken

    /// The photographs a crop is carried on, each with the finished picture it has without an edge and with each film.
    static func rolls(tilt: Double) -> [(name: String, off: FinishedLayout, on: [(name: String, at: FinishedLayout)])] {
        let wide = CGSize(width: 6000, height: 4000), tall = CGSize(width: 4000, height: 6000)
        var turned = Geometry(); turned.quarterTurns = 1
        var flipped = Geometry(); flipped.flipH = true; flipped.quarterTurns = 2
        var level = Geometry(); level.angle = 5; level = level.straightened(to: 5, in: wide)
        return [("lying", wide, Geometry()), ("standing", tall, Geometry()), ("turned", wide, turned), ("flipped", wide, flipped), ("straightened", wide, level)].map { word, source, photo in
            (word, FinishedLayout(film: nil, framing: photo, source: source), films.enumerated().map { i, f in
                (f.name, FinishedLayout(film: box(f, tilt: i % 2 == 0 ? tilt : -tilt), framing: framing(f, source: source, photo: photo), source: source))
            })
        }
    }

    static func size(_ l: FinishedLayout) -> CGSize { l.film?.canvasMM ?? l.framing.outputSize(for: l.source) }

    /// A point of the finished picture `l` cut by `crop`, in the original's pixels.
    static func original(_ p: CGPoint, _ crop: Geometry, _ l: FinishedLayout) -> CGPoint {
        let q = inPicture(p, crop.onFinished(size(l)), size(l))
        let o = l.film.map { MaskFrame.finished(picture: l.framing, source: l.source, film: $0).apply(q) } ?? l.framing.originalPoint(forOutput: q, imageSize: l.source)
        return CGPoint(x: o.x * l.source.width, y: o.y * l.source.height)
    }

    /// How far apart the two pictures' photographs are at the worst of the corners and the middle, less the tilts' share.
    static func apart(_ a: Geometry, _ on: FinishedLayout, _ b: Geometry, _ at: FinishedLayout) -> Double {
        let middle = original(CGPoint(x: 0.5, y: 0.5), a, on), tilt = abs((on.film?.tilt ?? 0) - (at.film?.tilt ?? 0)) * .pi / 180
        return [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0.5, y: 0.5)].map { p in
            let x = original(p, a, on), y = original(p, b, at)
            return hypot(x.x - y.x, x.y - y.y) - hypot(x.x - middle.x, x.y - middle.y) * tilt
        }.max()!
    }

    /// Whether a crop of a finished picture has nothing but photograph in it, to the gate's hair.
    static func clear(_ g: Geometry, _ l: FinishedLayout) -> Bool {
        guard let f = l.film else { return true }
        let p = HeldEdgePlace(film: f, framing: l.framing, bare: l.framing, source: l.source)!
        return g.corners(in: f.canvasMM).allSatisfy { p.gate.insetBy(dx: -1e-6, dy: -1e-6).contains(p.map.apply($0)) }
    }

    static func follows(tilt: Double, _ dice: inout Dice) {
        var off = (n: 0, worst: -Double.infinity, name: ""), on = off, other = off, past = off
        var share = 0, film = 0, crops = 0, back = 0, chain = 0, chained = 0, turns = 0, lies = 0
        for roll in rolls(tilt: tilt) {
            for _ in 0..<80 {
                // Somewhere every gate has (an XPan's across an upright photograph is a quarter of its height), any way round.
                var g = Geometry()
                g.angle = dice.roll() < 0.4 ? dice.roll(-20, 20) : 0
                g.quarterTurns = Int(dice.roll(0, 4)); g.flipH = dice.roll() < 0.3; g.flipV = dice.roll() < 0.3
                let w = dice.roll(0.06, 0.12), h = dice.roll(0.06, 0.12)
                g.crop = CropRect(x: 0.5 + dice.roll(-0.04, 0.04) - w / 2, y: 0.5 + dice.roll(-0.04, 0.04) - h / 2, width: w, height: h)
                for (name, at) in roll.on {
                    crops += 1
                    let made = HeldEdgePlace.follow(g, from: roll.off, to: at)
                    let a = apart(g, roll.off, made, at)
                    on.n += 1; if a > on.worst { on.worst = a; on.name = "\(name), \(roll.name)" }
                    if apart(g, roll.off, g, at) > 20 { share += 1 }
                    if !clear(made, at) { film += 1 }
                    if made.quarterTurns == g.quarterTurns, made.flipH == g.flipH, made.flipV == g.flipV, made.angle == g.angle { turns += 1 }
                    let b = apart(made, at, HeldEdgePlace.follow(made, from: at, to: roll.off), roll.off)
                    off.n += 1; if b > off.worst { off.worst = b; off.name = "\(name), \(roll.name)" }
                    for (n2, at2) in roll.on where n2 != name {
                        let c = apart(made, at, HeldEdgePlace.follow(made, from: at, to: at2), at2)
                        other.n += 1; if c > other.worst { other.worst = c; other.name = "\(name) to \(n2), \(roll.name)" }
                    }
                }
                // Any crop, with film in it or past a gate: the edge off and on, and film after film, and back.
                var any = Geometry()
                any.crop = CropRect(x: dice.roll(0, 0.5), y: dice.roll(0, 0.5), width: dice.roll(0.2, 0.5), height: dice.roll(0.2, 0.5))
                any.angle = dice.roll() < 0.4 ? dice.roll(-9, 9) : 0
                let start = roll.on[Int(dice.roll(0, Double(films.count)))].at
                any = any.fitted(in: size(start))
                var kept: FollowedCrop?, crop = any, at = start
                for next in [roll.off, start] { kept = FollowedCrop(crop, from: at, to: next, develop: "a", last: kept); crop = kept!.crop; at = next }
                if crop == any { back += 1 }
                for (_, next) in roll.on + [("off", roll.off), ("start", start)] where next != at {
                    // On the picture the page still has, it lies where it lay.
                    let before = crop, was = at
                    kept = FollowedCrop(crop, from: at, to: next, develop: "a", last: kept); crop = kept!.crop; at = next
                    chained += 1
                    if at == start || crop == HeldEdgePlace.follow(any, from: start, to: at) { chain += 1 }
                    if kept!.laid(crop, from: at, on: was) == before, kept!.onDevelop == any { lies += 1 }
                }
                if crop != any { back -= 1 }
                // Some of the film in it, on another film: as far past the photograph as it was.
                for (name, next) in roll.on where next != start && !clear(any, start) && any.angle == 0 {
                    let c = HeldEdgePlace.follow(any, from: start, to: next)
                    guard c.crop != .full, c.crop.x > 1e-5, c.crop.y > 1e-5, c.crop.x + c.crop.width < 1 - 1e-5, c.crop.y + c.crop.height < 1 - 1e-5 else { continue }
                    let d = apart(any, start, c, next)
                    past.n += 1; if d > past.worst { past.worst = d; past.name = "\(name), \(roll.name)" }
                }
            }
        }
        let word = String(format: "tilt %.2f°", tilt), reach = tilt == 0 ? 0 : 6000 * 2 * tilt * .pi / 180
        func said(_ r: (n: Int, worst: Double, name: String)) -> String { String(format: "%d crops, %.2f px past the tilt at worst, %@", r.n, r.worst, r.name) }
        expect(on.worst < 2, "\(word): the edge switched on, the file is of the same part of the photograph", said(on))
        expect(share * 10 > crops * 9, "\(word): the share left as it was is another part", "\(share) of \(crops) more than 20 px off")
        expect(film == 0, "\(word): and no film came into it", "\(film) with some")
        expect(turns == crops, "\(word): its turns, flips and straighten are its own", "\(turns) of \(crops)")
        expect(off.worst < 2, "\(word): switched off, the same part", said(off))
        expect(other.worst < 2, "\(word): another film, the same part", said(other))
        expect(past.n > 0 && past.worst < 2 + reach, "\(word): a crop with some of the film in it goes as far past the photograph on another", said(past))
        expect(back == 400, "\(word): off and on, and through every film, it is the crop it was, to the last digit", "\(back) of 400")
        expect(chain == chained, "\(word): each film's is made of the crop somebody made, not of the last film's", "\(chain) of \(chained)")
        expect(lies == chained, "\(word): on the picture the page still has it lies where it lay", "\(lies) of \(chained)")
    }

    static func followRules() {
        let roll = rolls(tilt: 0.15)[0], off = roll.off, on = roll.on[0].at, six = roll.on[3].at
        var turned = Geometry(); turned.quarterTurns = 1; turned.flipV = true
        expect(HeldEdgePlace.follow(turned, from: off, to: on) == turned && HeldEdgePlace.follow(.default, from: on, to: off) == .default,
               "the edge switched under no crop, or a turn alone: as it is")
        // An end of a wide photograph, which a square gate has nothing of.
        var end = Geometry(); end.crop = CropRect(x: 0.01, y: 0.2, width: 0.12, height: 0.4); end.quarterTurns = 1
        let none = HeldEdgePlace.follow(end, from: off, to: six)
        expect(none.crop == .full && none.quarterTurns == 1, "a crop the gate has nothing of is none, its turn kept", "\(none.crop.rect)")
        expect(FollowedCrop(none, from: six, to: off, develop: nil, last: FollowedCrop(end, from: off, to: six, develop: nil, last: nil)).crop == end,
               "and is there again with the edge off")
        // A square crop: square on the film, and with some of it past the gate still.
        var square = Geometry(); square.aspect = .square; square.crop = CropRect(x: 0.1, y: 0.2, width: 0.4, height: 0.6)
        for (word, at) in [("135", on), ("6x6", six)] {
            let g = HeldEdgePlace.follow(square, from: off, to: at), c = size(at), r = g.crop.width * c.width / (g.crop.height * c.height)
            expect(g.aspect == .square && abs(r - 1) < 0.003 && clear(g, at) && g.onFinished(c) == g, "a square crop stays square on \(word)", String(format: "%.4f", r))
        }
        // A side on the film's own edge.
        var strip = Geometry(); strip.crop = CropRect(x: 0, y: 0.1, width: 0.6, height: 0.8)
        let s6 = HeldEdgePlace.follow(strip, from: on, to: six)
        expect(s6.crop.x == 0 && s6.crop.x + s6.crop.width < 1, "a side on the film's edge is on the new film's", "\(s6.crop.rect)")
        expect(HeldEdgePlace.follow(strip, from: on, to: off).crop.x == 0, "and on the photograph's with the edge off")
        // Changed by hand after it was carried: that is the crop now.
        let first = FollowedCrop(square, from: off, to: on, develop: "a", last: nil)
        var moved = first.crop; moved.crop.x += 0.05
        let second = FollowedCrop(moved, from: on, to: off, develop: "b", last: first)
        expect(second.made == moved && second.onDevelop == moved && second.crop != square, "a crop moved since is the one that is carried")
        expect(second.laid(square, from: off, on: on) == nil, "and another crop is not this one's to lay")
    }

    static func rules() {
        let s = setups(tilt: 0.15)[0], p = s.place
        var turned = Geometry(); turned.quarterTurns = 1; turned.flipV = true
        expect(p.onBare(turned) == turned && p.onPage(turned) == turned, "turned and flipped, not cut: as it is")
        expect(p.onBare(.default) == .default && p.stored(.default, was: .default) == .default, "no crop: none")
        // The film trimmed off, all of the photograph kept.
        var trim = Geometry(); trim.crop = CropRect(x: 0.02, y: 0.1, width: 0.96, height: 0.8)
        expect(p.onBare(trim).crop.isFull, "a crop round the whole photograph shows the whole photograph", "\(p.onBare(trim).crop.rect)")
        var flip = p.onPage(trim); flip.flipH = true
        expect(p.stored(flip, was: trim).crop == trim.crop && p.stored(flip, was: trim).flipH, "flipped on the page, the crop round it stays")
        // Taken back to the whole: no crop is kept.
        var cut = Geometry(); cut.crop = CropRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3)
        expect(p.stored(.default, was: cut) == .default, "Reset on the page: no crop is stored")
        // The film alone.
        var strip = Geometry(); strip.crop = CropRect(x: 0, y: 0, width: 1, height: 0.1)
        expect(p.onBare(strip).crop.isFull, "a crop of the film alone shows the photograph")
        // Ratios.
        var square = Geometry(); square.aspect = .square
        square.crop = CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4 * 40.4 / 37)
        let on = p.onPage(square), px = CGSize(width: on.crop.width * p.bare.width, height: on.crop.height * p.bare.height)
        expect(on.aspect == .square && abs(px.width / px.height - 1) < 0.003, "a square stays one on the page", "\(px)")
        var drawn = on; drawn.crop.x += 0.05
        expect(p.stored(drawn, was: square).aspect == .square, "and in what is stored")
        var original = Geometry(); original.aspect = .original; original.crop = CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4)
        expect(p.onPage(original).aspect == .free && p.stored(p.onPage(original), was: original) == original, "the finished picture's own ratio is free on the page, and kept where nothing moved")
        var page = Geometry(); page.aspect = .original; page.crop = CropRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        expect(p.stored(page, was: .default).aspect == .r3x2, "the photograph's own ratio, drawn on the page, is stored as the ratio it is", p.stored(page, was: .default).aspect.rawValue)
        let six = setups(tilt: 0.15).first { $0.name == "6x6, lying" }!.place
        expect(abs(six.seen.width - 2.0 / 3) < 0.001 && six.seen.height == 1, "a square gate has the photograph's middle", "\(six.seen)")
        expect(p.seen == CGRect(x: 0, y: 0, width: 1, height: 1), "a 3:2 gate has all of a 3:2 photograph")
        var own = Geometry(); own.crop = CropRect(x: 0.3, y: 0.1, width: 0.6, height: 0.8)
        expect(!HeldEdgePlace.holds(s.framing, in: own, source: s.source) && HeldEdgePlace.holds(s.framing, in: s.framing, source: s.source)
               && HeldEdgePlace.holds(s.framing, in: Geometry(), source: s.source), "what the photo's own cut leaves out of the gate is seen to be left out")
    }
}
