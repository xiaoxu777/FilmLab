//  auto_level_selftest.swift — Auto Level (自动校平, 2026-12-22), checked on this Mac.
//
//      tools/gate.py selftest --only auto_level_selftest
//      "$out/auto_level_selftest" --self-test     # each broken rule below must be caught
//
//  What `AutoLevel` and `AutoLevelPicture` promise, none of which a screenshot can show:
//
//  - **The angle.** Pictures drawn with their lines at a known lean — a horizon over a sea, a building's uprights
//    and courses, both among clutter, landscape and upright — give that lean back within 0.2°, in
//    `Geometry.angle`'s convention (the ⌘-line's: `Geometry.straightenAngle`).
//  - **Nothing to level by is nothing.** Noise and short strokes in every direction answer nil, not a guess.
//  - **The frame it measures in.** Under a perspective (`Geometry.horizontal`), lines level in the *corrected*
//    frame answer 0 — and answer something else without the perspective, so the map is what makes it right.
//    The answer does not depend on the crop's angle, turns or flips: pressing it twice changes nothing.
//  - **The two witnesses.** A horizon picks the peak of the lines nearest it; with no lines it decides alone.
//    Uprights that agree outvote level lines going away; a horizon that stands by the level lines turns it back.
//    Vision's horizon is read with the right sign (where Vision sees one on the drawn sea; it says so if not).
//  - **The crop it leaves** (`AutoLevel.applied`): through `straightened`, so every corner has picture under it,
//    it is the largest of its shape that fits, and the angle back at 0 is the whole frame again.
//  - **The fixtures** (`SampleSources/overscan`): the Bund and the street, turned by known angles, answer their
//    own answer moved by exactly that turn, and the same at two analysis sizes.
//
//  AGENTS.md: a check that cannot fire is not a check. `--self-test` puts a broken rule in place of each, one at a
//  time, and requires the run to fail.

import CoreGraphics
import CoreImage
import ImageIO
import Foundation

struct Rules {
    var name = "the app's"
    var answer: (CGImage, CGSize, Geometry) -> AutoLevel.Answer? = { AutoLevelPicture.answer($0, imageSize: $1, geometry: $2) }
    var applied: (AutoLevel.Answer, Geometry, CGSize) -> Geometry = { AutoLevel.applied($0, to: $1, in: $2) }
    var agree: ([AutoLevel.Vote], Double?) -> (angle: Double, support: Double)? = { AutoLevel.agree($0, near: $1) }
    var decide: ([AutoLevel.Vote], Double?) -> (angle: Double, support: Double)? = { AutoLevel.decide($0, horizon: $1) }
}

var failures = 0
var checks = 0
var quietRun = false
func expect(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok { failures += 1; if !quietRun { print("  FAIL \(what())") } }
}

// MARK: - drawing

/// A grey picture drawn y down by `draw`, as a CGImage.
func picture(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    return ctx.makeImage()!
}

/// A seeded generator, so a run is the run before.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Short strokes every which way and speckle: what a picture has besides its lines.
func clutter(_ ctx: CGContext, _ w: Double, _ h: Double, _ rng: inout Seeded, strokes: Int = 160) {
    for _ in 0..<strokes {
        let x = Double.random(in: 0..<w, using: &rng), y = Double.random(in: 0..<h, using: &rng)
        let a = Double.random(in: 0..<(2 * .pi), using: &rng), l = Double.random(in: 4...(0.025 * max(w, h)), using: &rng)
        ctx.setStrokeColor(gray: Double.random(in: 0...1, using: &rng), alpha: 1)
        ctx.setLineWidth(Double.random(in: 1...3, using: &rng))
        ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + l * cos(a), y: y + l * sin(a)))
        ctx.strokePath()
    }
    for _ in 0..<Int(w * h / 400) {
        ctx.setFillColor(gray: Double.random(in: 0...1, using: &rng), alpha: 0.5)
        ctx.fill(CGRect(x: Double.random(in: 0..<w, using: &rng), y: Double.random(in: 0..<h, using: &rng), width: 2, height: 2))
    }
}

/// A sea under a sky, its horizon at `tilt` degrees (y down, clockwise) through a point a little off the middle.
func seascape(_ w: Int, _ h: Int, tilt: Double, seed: UInt64) -> CGImage {
    picture(w, h) { ctx in
        let W = Double(w), H = Double(h)
        var rng = Seeded(state: seed)
        ctx.setFillColor(gray: 0.78, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let t = tilt * .pi / 180, cx = W * 0.47, cy = H * 0.55
        // The sea: everything under the horizon, a big quadrilateral.
        let far = 4 * max(W, H)
        ctx.setFillColor(gray: 0.32, alpha: 1)
        ctx.move(to: CGPoint(x: cx - far * cos(t), y: cy - far * sin(t)))
        ctx.addLine(to: CGPoint(x: cx + far * cos(t), y: cy + far * sin(t)))
        ctx.addLine(to: CGPoint(x: cx + far * cos(t) - far * sin(t), y: cy + far * sin(t) + far * cos(t)))
        ctx.addLine(to: CGPoint(x: cx - far * cos(t) - far * sin(t), y: cy - far * sin(t) + far * cos(t)))
        ctx.closePath(); ctx.fillPath()
        clutter(ctx, W, H, &rng)
        // A diagonal or two that are not level: a mast's stay.
        ctx.setStrokeColor(gray: 0.1, alpha: 1); ctx.setLineWidth(2)
        ctx.move(to: CGPoint(x: W * 0.15, y: H * 0.2)); ctx.addLine(to: CGPoint(x: W * 0.4, y: H * 0.45)); ctx.strokePath()
    }
}

/// A building's front: uprights near the middle and courses across it, all leaning by `tilt`, among clutter.
func facade(_ w: Int, _ h: Int, tilt: Double, seed: UInt64) -> CGImage {
    picture(w, h) { ctx in
        let W = Double(w), H = Double(h)
        var rng = Seeded(state: seed)
        ctx.setFillColor(gray: 0.6, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let t = tilt * .pi / 180, c = CGPoint(x: W / 2, y: H / 2)
        func p(_ x: Double, _ y: Double) -> CGPoint {   // a point of the upright building, leaned about the middle
            let dx = x - Double(c.x), dy = y - Double(c.y)
            return CGPoint(x: Double(c.x) + dx * cos(t) - dy * sin(t), y: Double(c.y) + dx * sin(t) + dy * cos(t))
        }
        ctx.setLineWidth(3)
        for i in 0..<5 {   // uprights: windows' edges, near the middle
            let x = W * (0.38 + 0.06 * Double(i))
            ctx.setStrokeColor(gray: 0.15, alpha: 1)
            ctx.move(to: p(x, H * 0.1)); ctx.addLine(to: p(x, H * 0.9)); ctx.strokePath()
        }
        for j in 0..<4 {   // courses
            let y = H * (0.25 + 0.15 * Double(j))
            ctx.setStrokeColor(gray: 0.9, alpha: 1)
            ctx.move(to: p(W * 0.2, y)); ctx.addLine(to: p(W * 0.8, y)); ctx.strokePath()
        }
        clutter(ctx, W, H, &rng)
    }
}

func noise(_ w: Int, _ h: Int, seed: UInt64) -> CGImage {
    picture(w, h) { ctx in
        var rng = Seeded(state: seed)
        ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        clutter(ctx, Double(w), Double(h), &rng, strokes: 900)
    }
}

/// `image` turned by `degrees` counter-clockwise as Core Image turns (y up), cut to the largest middle of its shape
/// with picture everywhere: its lines then lean `degrees` less, y down.
func turned(_ image: CGImage, _ degrees: Double) -> CGImage {
    let w = Double(image.width), h = Double(image.height), t = abs(degrees) * .pi / 180
    let k = 0.98 * min(w / (w * cos(t) + h * sin(t)), h / (w * sin(t) + h * cos(t)))
    let centre = CGAffineTransform(translationX: w / 2, y: h / 2)
    let turn = CGAffineTransform(translationX: -w / 2, y: -h / 2).concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        .concatenating(centre)
    let cut = CGRect(x: w / 2 - k * w / 2, y: h / 2 - k * h / 2, width: k * w, height: k * h).integral
    let out = CIImage(cgImage: image).transformed(by: turn).cropped(to: cut)
    return CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(out, from: cut)!
}

func load(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

// MARK: - the run

func run(_ r: Rules, quiet: Bool) -> Int {
    failures = 0; checks = 0; quietRun = quiet
    func say(_ s: String) { if !quiet { print(s) } }

    // The angle, on drawn pictures: landscape and upright, a horizon and a building.
    for (i, tilt) in [-7.3, -2.0, 0.0, 0.6, 1.5, 4.2, 11.0].enumerated() {
        for (w, h) in [(1200, 800), (800, 1200)] {
            let size = CGSize(width: w * 5, height: h * 5)   // the source is larger than what is analysed
            let sea = seascape(w, h, tilt: tilt, seed: UInt64(10 + i))
            let a = r.answer(sea, size, Geometry())
            say(String(format: "  sea %4d×%-4d tilt %6.2f° → %@", w, h, tilt, a.map { String(format: "%.2f° (%@)", $0.angle, $0.witness.rawValue) } ?? "none"))
            expect(a.map { abs($0.angle - tilt) <= 0.2 } ?? false, "sea \(w)×\(h) at \(tilt)°: \(String(describing: a?.angle))")
            let wall = facade(w, h, tilt: tilt, seed: UInt64(40 + i))
            let b = r.answer(wall, size, Geometry())
            say(String(format: "  facade %4d×%-4d tilt %6.2f° → %@", w, h, tilt, b.map { String(format: "%.2f° (%@)", $0.angle, $0.witness.rawValue) } ?? "none"))
            expect(b.map { abs($0.angle - tilt) <= 0.2 } ?? false, "facade \(w)×\(h) at \(tilt)°: \(String(describing: b?.angle))")
        }
    }

    // Nothing to level by.
    for seed in [3, 4, 5] as [UInt64] {
        let a = r.answer(noise(1000, 700, seed: seed), CGSize(width: 6000, height: 4200), Geometry())
        say("  noise \(seed) → \(a.map { String(format: "%.2f°", $0.angle) } ?? "none")")
        expect(a == nil, "noise \(seed) answered \(String(describing: a?.angle))")
    }

    // The crop's angle, turns and flips do not move the answer; pressing twice changes nothing.
    do {
        let size = CGSize(width: 6000, height: 4000)
        let sea = seascape(1200, 800, tilt: 3.1, seed: 77)
        var g = Geometry()
        g.angle = -8; g.quarterTurns = 1; g.flipH = true
        let base = r.answer(sea, size, Geometry())?.angle
        let turnedAnswer = r.answer(sea, size, g)
        expect(turnedAnswer?.angle == base, "the crop's angle, turns or flips moved the answer: \(String(describing: base)) → \(String(describing: turnedAnswer?.angle))")
        if let first = r.answer(sea, size, Geometry()) {
            let once = r.applied(first, Geometry(), size)
            let again = r.answer(sea, size, once).map { r.applied($0, once, size) }
            expect(again == once, "a second press changed the crop: \(once.angle)° → \(String(describing: again?.angle))")
        }
    }

    // The perspective: lines level (and leaning 2°) in the corrected frame, drawn on the source through the keystone.
    do {
        let w = 1200, h = 800, size = CGSize(width: 6000, height: 4000)
        var g = Geometry()
        g.horizontal = 12; g.vertical = -4
        let ks = g.keystone(in: size)
        let lean = 2.0 * .pi / 180
        let img = picture(w, h) { ctx in
            ctx.setFillColor(gray: 0.55, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setStrokeColor(gray: 0.95, alpha: 1); ctx.setLineWidth(3)
            for y in stride(from: 0.1, through: 0.36, by: 0.06) {   // the upper part: Horizontal leans its lines one way
                // Two ends in the corrected frame (source pixels), back to the source, down to the drawing.
                let mid = CGPoint(x: 3000, y: 4000 * y), half = 1800.0
                let a = ks.source(CGPoint(x: Double(mid.x) - half * cos(lean), y: Double(mid.y) - half * sin(lean)))
                let b = ks.source(CGPoint(x: Double(mid.x) + half * cos(lean), y: Double(mid.y) + half * sin(lean)))
                ctx.move(to: CGPoint(x: a.x / 5, y: a.y / 5)); ctx.addLine(to: CGPoint(x: b.x / 5, y: b.y / 5)); ctx.strokePath()
            }
            var rng = Seeded(state: 9)
            clutter(ctx, Double(w), Double(h), &rng)
        }
        let with = r.answer(img, size, g), without = r.answer(img, size, Geometry())
        say("  perspective: with it \(with.map { String(format: "%.2f°", $0.angle) } ?? "none"), without \(without.map { String(format: "%.2f°", $0.angle) } ?? "none")")
        expect(with.map { abs($0.angle - 2) <= 0.2 } ?? false, "under the perspective the lines' 2° came back as \(String(describing: with?.angle))")
        expect(without.map { abs($0.angle - 2) > 0.5 } ?? true, "the perspective made no difference: the check cannot tell a map from none")
    }

    // The two witnesses, as votes: two peaks, the horizon picks the nearer; no lines, the horizon alone.
    do {
        let votes = [AutoLevel.Vote(tilt: -6, weight: 0.9, length: 0.9), AutoLevel.Vote(tilt: 3, weight: 0.45, length: 0.45)]
        let tallest = r.agree(votes, nil), nearHorizon = r.agree(votes, 3.3)
        expect(tallest.map { abs($0.angle + 6) < 0.05 } ?? false, "two peaks: not the tallest without a horizon (\(String(describing: tallest?.angle)))")
        expect(nearHorizon.map { abs($0.angle - 3) < 0.05 } ?? false, "two peaks: not the one by the horizon (\(String(describing: nearHorizon?.angle)))")
        // Uprights that agree decide over a crowd of level lines going away (a railing, a kerb); the level lines
        // decide where the uprights do not agree, and where the horizon stands by them and not by the uprights.
        var street = [AutoLevel.Vote(tilt: 0.1, weight: 0.5, length: 0.35, upright: true),
                      AutoLevel.Vote(tilt: -0.1, weight: 0.4, length: 0.3, upright: true)]
        street += [-2.3, -2.4, -2.2, -2.3].map { AutoLevel.Vote(tilt: $0, weight: 0.6, length: 0.6) }
        let uprightsWin = r.decide(street, nil)
        expect(uprightsWin.map { abs($0.angle) < 0.15 } ?? false, "receding level lines outvoted agreeing uprights (\(String(describing: uprightsWin?.angle)))")
        let seaWithMast = r.decide(street, -2.2)
        expect(seaWithMast.map { abs($0.angle + 2.3) < 0.15 } ?? false, "the horizon did not side with its level lines (\(String(describing: seaWithMast?.angle)))")
        let few = r.agree([AutoLevel.Vote(tilt: 1, weight: 0.1, length: 0.1)], nil)
        expect(few == nil, "a tenth of the frame's lines decided alone")
        let alone = AutoLevel.answer(segments: [], analysed: CGSize(width: 100, height: 100),
                                     imageSize: CGSize(width: 100, height: 100), geometry: Geometry(), horizon: 2.04)
        expect(alone == AutoLevel.Answer(angle: 2.0, witness: .horizon, support: 0), "no lines: the horizon did not decide (\(String(describing: alone)))")
    }

    // Vision's horizon, its sign: on a soft sea with no hard lines (blurred), where Vision sees it.
    do {
        var seen = 0
        for tilt in [-5.0, 4.0] {
            let sharp = seascape(1200, 800, tilt: tilt, seed: 21)
            let soft = CIImage(cgImage: sharp).clampedToExtent().applyingGaussianBlur(sigma: 6).cropped(to: CGRect(x: 0, y: 0, width: 1200, height: 800))
            let img = CIContext().createCGImage(soft, from: soft.extent)!
            guard let line = AutoLevelPicture.horizon(img) else { continue }
            seen += 1
            let s = AutoLevel.Segment(a: CGPoint(x: line.a.x * 1200, y: (1 - line.a.y) * 800), b: CGPoint(x: line.b.x * 1200, y: (1 - line.b.y) * 800))
            let a = AutoLevel.straighten(s, analysed: CGSize(width: 1200, height: 800), imageSize: CGSize(width: 6000, height: 4000), geometry: Geometry())
            say(String(format: "  Vision's horizon at %.1f° → %@", tilt, a.map { String(format: "%.2f°", $0) } ?? "none"))
            expect(a.map { abs($0 - tilt) <= 1.5 } ?? false, "Vision's horizon at \(tilt)° read as \(String(describing: a))")
        }
        if seen == 0 { say("  Vision's horizon: Vision saw none on the drawn sea — its sign NOT checked here") }
    }

    // The crop it leaves.
    do {
        let size = CGSize(width: 6000, height: 4000)
        let ans = AutoLevel.Answer(angle: 6.3, witness: .lines, support: 1)
        let g = r.applied(ans, Geometry(), size)
        expect(g.angle == 6.3, "the crop's angle is not the answer's: \(g.angle)")
        expect(g.fits(in: size), "a corner of the levelled crop has no picture under it")
        var bigger = g
        let k = 1.002
        bigger.crop = CropRect(x: g.centre.x - g.crop.width * k / 2, y: g.centre.y - g.crop.height * k / 2,
                               width: g.crop.width * k, height: g.crop.height * k)
        expect(!bigger.fits(in: size), "the levelled crop is not the largest that fits")
        expect(abs(g.crop.width * 6000 / (g.crop.height * 4000) - 1.5) < 1e-6, "the levelled crop changed shape")
        let back = g.straightened(to: 0, in: size)
        expect(back.crop.isFull || (abs(back.crop.width - 1) < 1e-9 && abs(back.crop.height - 1) < 1e-9),
               "the angle back at 0 is not the whole frame: \(back.crop)")
        // A crop the user sized keeps its size.
        var sized = Geometry()
        sized.crop = CropRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4); sized.intendedSize = CGSize(width: 0.4, height: 0.4)
        let small = r.applied(AutoLevel.Answer(angle: 2, witness: .lines, support: 1), sized, size)
        expect(abs(small.crop.width - 0.4) < 1e-9 && small.fits(in: size), "a sized crop did not keep its size: \(small.crop)")
    }

    // The fixtures, turned by known angles; and at two analysis sizes.
    let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let fixtures = ["SampleSources/overscan/plain_bund.jpg", "SampleSources/overscan/plain_street.jpg"]
    var read = 0
    for name in fixtures {
        guard let image = load(here.appendingPathComponent(name)) else { print("  MISSING fixture \(name)"); failures += 1; continue }
        read += 1
        let size = CGSize(width: image.width * 6, height: image.height * 6)
        let base = turned(image, 0)
        guard let a0 = r.answer(base, size, Geometry()) else { expect(false, "\(name): no answer"); continue }
        say(String(format: "  %@: %.2f° (%@, %.2f long edges)", name, a0.angle, a0.witness.rawValue, a0.support))
        expect(abs(a0.angle) <= 3, "\(name) wants \(a0.angle)°: a photograph this level should not")
        for d in [-4.0, 2.5, 6.0] {
            let t = turned(image, d)
            let ts = CGSize(width: t.width * 6, height: t.height * 6)
            let a = r.answer(t, ts, Geometry())
            say(String(format: "    turned %4.1f° → %@ (want %.2f°)", d, a.map { String(format: "%.2f°", $0.angle) } ?? "none", a0.angle - d))
            expect(a.map { abs($0.angle - (a0.angle - d)) <= 0.3 } ?? false, "\(name) turned \(d)°: \(String(describing: a?.angle)), want \(a0.angle - d)")
        }
        // The same picture analysed smaller: the angle is the frame's, not the analysis's.
        if let small = AutoLevel.Luma(image, longEdge: 700) {
            let found = AutoLevel.segments(in: small)
            let a = AutoLevel.answer(segments: found, analysed: CGSize(width: small.width, height: small.height),
                                     imageSize: size, geometry: Geometry(), horizon: nil)
            say(String(format: "    analysed at 700 px → %@", a.map { String(format: "%.2f°", $0.angle) } ?? "none"))
            expect(a.map { abs($0.angle - a0.angle) <= 0.3 } ?? false, "\(name) at 700 px: \(String(describing: a?.angle)) against \(a0.angle)")
        }
    }
    expect(read == fixtures.count, "fixtures read: \(read) of \(fixtures.count)")
    return failures
}

@main
enum Main {
    static func main() {
        let started = Date()
        if CommandLine.arguments.contains("--self-test") {
            var broken: [Rules] = []
            var r = Rules(); r.name = "a sign flipped"
            r.answer = { AutoLevelPicture.answer($0, imageSize: $1, geometry: $2).map { var a = $0; a.angle = -a.angle; return a } }
            broken.append(r)
            r = Rules(); r.name = "the perspective ignored"
            r.answer = { img, size, _ in AutoLevelPicture.answer(img, imageSize: size, geometry: Geometry()) }
            broken.append(r)
            r = Rules(); r.name = "always an answer"
            r.answer = { AutoLevelPicture.answer($0, imageSize: $1, geometry: $2) ?? AutoLevel.Answer(angle: 1.5, witness: .lines, support: 0) }
            broken.append(r)
            r = Rules(); r.name = "relative to the crop's angle"
            r.answer = { img, size, g in AutoLevelPicture.answer(img, imageSize: size, geometry: g).map { var a = $0; a.angle += g.angle; return a } }
            broken.append(r)
            r = Rules(); r.name = "the angle set without a fit"
            r.applied = { a, g, _ in var g = g; g.angle = a.angle; return g }
            broken.append(r)
            r = Rules(); r.name = "one pool of votes"
            r.decide = { votes, h in AutoLevel.agree(votes, near: h) }
            broken.append(r)
            r = Rules(); r.name = "the horizon not consulted"
            r.agree = { votes, _ in AutoLevel.agree(votes, near: nil) }
            broken.append(r)
            var missed = 0
            for b in broken {
                let f = run(b, quiet: true)
                print("  broken rule \"\(b.name)\": \(f > 0 ? "caught (\(f) failures)" : "NOT CAUGHT")")
                if f == 0 { missed += 1 }
            }
            print(missed == 0 ? "auto_level_selftest --self-test: every broken rule caught" : "auto_level_selftest --self-test: \(missed) broken rules NOT caught")
            exit(missed == 0 ? 0 : 1)
        }
        let f = run(Rules(), quiet: false)
        print(String(format: "auto_level_selftest: %d checks, %d failures (%.1f s)", checks, f, Date().timeIntervalSince(started)))
        exit(f == 0 ? 0 : 1)
    }
}
