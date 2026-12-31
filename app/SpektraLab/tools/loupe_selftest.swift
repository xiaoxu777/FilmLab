//  loupe_selftest.swift — 图库's loupe (`MacLoupeGeometry`): where the lens sits, what of the photograph it shows, what
//  a click and a drag do.
//
//      tools/gate.py selftest --only loupe_selftest
//
//  1. The picture fitted in the viewer, and a view point as a spot on it and back (held onto the picture).
//  2. The lens beside the spot, its corner on it, turned left and up at the viewer's edges, held inside a small one.
//  3. 100 %: one of the original's pixels to one of the screen's, whatever the picture's own scale; a turn or a flip
//     of the picture kept; the lens's centre on the spot's pixel; the stand-in drawn as much larger as the lens is.
//  4. The source pixels the lens covers, the tiles they touch (the middle first, cut at the source's edges).
//  5. Click and drag: Bridge's (open, move, put away), and the wheel's steps of magnification.

import CoreGraphics
import Foundation

@main struct LoupeSelftest {
    static var passed = 0, failed = 0
    static func expect(_ ok: Bool, _ what: String) {
        if ok { passed += 1; print("ok    \(what)") } else { failed += 1; print("FAIL  \(what)") }
    }
    static func near(_ a: CGFloat, _ b: CGFloat, _ e: CGFloat = 1e-6) -> Bool { abs(a - b) <= e }
    static func near(_ a: CGPoint, _ b: CGPoint, _ e: CGFloat = 1e-6) -> Bool { near(a.x, b.x, e) && near(a.y, b.y, e) }
    static func near(_ a: CGRect, _ b: CGRect, _ e: CGFloat = 1e-6) -> Bool {
        near(a.origin, b.origin, e) && near(a.width, b.width, e) && near(a.height, b.height, e)
    }

    typealias G = MacLoupeGeometry

    static func main() {
        print("== the picture ==")
        let box = CGRect(x: 12, y: 12, width: 600, height: 800)
        let wide = G.fit(aspect: 1.5, in: box)
        expect(near(wide, CGRect(x: 12, y: 212, width: 600, height: 400)), "a 3:2 picture in a tall viewer: its width, centred")
        let tall = G.fit(aspect: 0.5, in: box)
        expect(near(tall, CGRect(x: 112, y: 12, width: 400, height: 800)), "a 1:2 picture: its height, centred")
        expect(G.fit(aspect: 0, in: box) == .zero && G.fit(aspect: .nan, in: box) == .zero, "no shape, no picture")
        let s = G.spot(CGPoint(x: 162, y: 312), in: wide)
        expect(near(s, CGPoint(x: 0.25, y: 0.25)), "a view point as a spot")
        expect(near(G.point(s, in: wide), CGPoint(x: 162, y: 312)), "and back")
        expect(near(G.spot(CGPoint(x: -50, y: 2000), in: wide), CGPoint(x: 0, y: 1)), "a point off the picture is held onto it")

        print("== the lens ==")
        let view = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let a = G.lens(at: CGPoint(x: 300, y: 300), side: 240, in: view)
        expect(a.corner == .topLeading && near(a.rect, CGRect(x: 300, y: 300, width: 240, height: 240)),
               "in the open: below and right of the spot, its top-left corner on it")
        let b = G.lens(at: CGPoint(x: 900, y: 300), side: 240, in: view)
        expect(b.corner == .topTrailing && near(b.rect.maxX, 900) && near(b.rect.minY, 300), "at the right edge: turned left")
        let c = G.lens(at: CGPoint(x: 300, y: 700), side: 240, in: view)
        expect(c.corner == .bottomLeading && near(c.rect.minX, 300) && near(c.rect.maxY, 700), "at the bottom: turned up")
        let d = G.lens(at: CGPoint(x: 950, y: 750), side: 240, in: view)
        expect(d.corner == .bottomTrailing && near(d.rect.maxX, 950) && near(d.rect.maxY, 750), "in the bottom-right corner: both")
        let small = CGRect(x: 0, y: 0, width: 300, height: 200)
        let e = G.lens(at: CGPoint(x: 150, y: 100), side: 240, in: small)
        expect(e.rect.minX >= 0 && e.rect.maxX <= 300 + 1e-9 && near(e.rect.minY, 0),
               "a viewer too small to turn it: held inside, as far as it goes")
        expect(G.side(for: CGSize(width: 600, height: 800)) == 240, "the lens: two fifths of the short side")
        expect(G.side(for: CGSize(width: 200, height: 200)) == 160 && G.side(for: CGSize(width: 2000, height: 2000)) == 320,
               "within 160…320 points")

        print("== 100 % ==")
        // A picture drawn at a tenth of its pixels: 10 source pixels to a view point.
        let local = CGAffineTransform(scaleX: 10, y: 10)
        let lin = G.lensLinear(local: local, displayScale: 2, magnification: 1)
        expect(near(lin.a, 2) && near(lin.d, 2) && near(lin.b, 0) && near(lin.c, 0),
               "at 100 % a lens point is the screen's two pixels: two of the original's")
        let lin2 = G.lensLinear(local: local, displayScale: 2, magnification: 2)
        expect(near(lin2.a, 1) && near(lin2.d, 1), "at 200 %: one")
        let other = G.lensLinear(local: CGAffineTransform(scaleX: 3.7, y: 3.7), displayScale: 2, magnification: 1)
        expect(near(other.a, 2) && near(other.d, 2), "whatever the picture's own scale")
        // A quarter turn and a flip of the picture: the lens shows the original turned and flipped as the picture is.
        let turned = CGAffineTransform(a: 0, b: 10, c: -10, d: 0, tx: 0, ty: 0)
        let lt = G.lensLinear(local: turned, displayScale: 2, magnification: 1)
        expect(near(lt.a, 0) && near(lt.b, 2) && near(lt.c, -2) && near(lt.d, 0), "a quarter turn kept")
        let flipped = G.lensLinear(local: CGAffineTransform(scaleX: -10, y: 10), displayScale: 2, magnification: 1)
        expect(near(flipped.a, -2) && near(flipped.d, 2), "a flip kept")
        let toSource = G.lensToSource(linear: lt, side: 240, spot: CGPoint(x: 4000, y: 3000))
        expect(near(CGPoint(x: 120, y: 120).applying(toSource), CGPoint(x: 4000, y: 3000)), "the lens's centre on the spot's pixel")
        expect(near(G.standInScale(local: local, displayScale: 2, magnification: 1), 5),
               "the stand-in: the viewer's picture drawn five times larger, as the lens is")
        expect(near(G.standInScale(local: local, displayScale: 2, magnification: 4), 20), "twenty at 400 %")

        print("== the source it covers ==")
        let extent = CGSize(width: 9504, height: 6336)
        let straight = G.lensToSource(linear: lin, side: 240, spot: CGPoint(x: 4000, y: 3000))
        let covered = G.sourceRect(toSource: straight, side: 240, margin: 0, extent: extent)
        expect(covered.map { near($0, CGRect(x: 3760, y: 2760, width: 480, height: 480)) } == true, "480 px about the spot")
        let atCorner = G.lensToSource(linear: lin, side: 240, spot: CGPoint(x: 10, y: 10))
        expect(G.sourceRect(toSource: atCorner, side: 240, margin: 64, extent: extent).map {
            near($0, CGRect(x: 0, y: 0, width: 314, height: 314)) } == true, "at the corner: cut at the source's edges")
        let off = G.lensToSource(linear: lin, side: 240, spot: CGPoint(x: -2000, y: 10))
        expect(G.sourceRect(toSource: off, side: 240, margin: 0, extent: extent) == nil, "off the source: nothing to read")

        print("== tiles ==")
        let t = G.tiles(covering: CGRect(x: 3760, y: 2760, width: 480, height: 480), extent: extent)
        expect(Set(t) == [G.Tile(x: 7, y: 5), G.Tile(x: 7, y: 6), G.Tile(x: 8, y: 5), G.Tile(x: 8, y: 6)],
               "480 px across a tile corner: four tiles")
        let mid = G.tiles(covering: CGRect(x: 1000, y: 1000, width: 1200, height: 600), extent: extent)
        expect(mid.first == G.Tile(x: 3, y: 2), "the one at the middle first")
        expect(G.tiles(covering: CGRect(x: 9400, y: 6300, width: 500, height: 500), extent: extent) == [G.Tile(x: 18, y: 12)],
               "at the source's corner: the last tile alone")
        expect(near(G.tileRect(G.Tile(x: 18, y: 12), extent: extent), CGRect(x: 9216, y: 6144, width: 288, height: 192)),
               "the last tile cut at the edges")
        expect(G.tiles(covering: .null, extent: extent).isEmpty && G.tiles(covering: CGRect(x: 0, y: 0, width: 10, height: 10), extent: .zero).isEmpty,
               "nothing to cover, no tiles")

        print("== click and drag ==")
        let lens = CGRect(x: 300, y: 300, width: 240, height: 240)
        expect(G.click(at: CGPoint(x: 162, y: 312), isOpen: false, lens: nil, picture: wide) == .open(CGPoint(x: 0.25, y: 0.25)),
               "a click on the picture opens the lens there")
        expect(G.click(at: CGPoint(x: 162, y: 312), isOpen: true, lens: lens, picture: wide) == .move(CGPoint(x: 0.25, y: 0.25)),
               "with it open, a click elsewhere on the picture moves it there")
        expect(G.click(at: CGPoint(x: 400, y: 400), isOpen: true, lens: lens, picture: wide) == .close, "a click on the lens puts it away")
        expect(G.click(at: CGPoint(x: 5, y: 5), isOpen: true, lens: lens, picture: wide) == .close, "a click off the picture puts it away")
        expect(G.click(at: CGPoint(x: 5, y: 5), isOpen: false, lens: nil, picture: wide) == .none, "and with it put away, does nothing")
        let carried = G.dragged(from: CGPoint(x: 400, y: 400), spotAtStart: CGPoint(x: 0.25, y: 0.25), by: CGSize(width: 60, height: 40),
                                startedOnLens: true, picture: wide)
        expect(near(carried, CGPoint(x: 0.35, y: 0.35)), "a drag on the lens carries it by as much as the pointer moves")
        let put = G.dragged(from: CGPoint(x: 162, y: 312), spotAtStart: CGPoint(x: 0.9, y: 0.9), by: CGSize(width: 60, height: 40),
                            startedOnLens: false, picture: wide)
        expect(near(put, CGPoint(x: 0.35, y: 0.35)), "a drag on the picture puts the spot under the pointer")
        let held = G.dragged(from: CGPoint(x: 400, y: 400), spotAtStart: CGPoint(x: 0.9, y: 0.5), by: CGSize(width: 5000, height: 0),
                             startedOnLens: true, picture: wide)
        expect(near(held, CGPoint(x: 1, y: 0.5)), "held on the picture")
        expect(G.magnification(from: 1, travel: 45) == 2 && G.magnification(from: 1, travel: 85) == 4, "the wheel: up a step each 40 points")
        expect(G.magnification(from: 4, travel: 500) == 4 && G.magnification(from: 2, travel: -500) == 1, "held at 100 % and 400 %")
        expect(G.magnification(from: 2, travel: 30) == 2, "less than a step: as it was")
        expect(G.label(1) == "100%" && G.label(4) == "400%", "its label")

        print("loupe: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
