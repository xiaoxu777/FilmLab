//  HeldEdgePlace.swift — Edit's crop on a page that shows the photograph without its film edge (the owner, 2026-12-27:
//  "以导出为准，修").
//
//  Edit's crop (`FrameEdit.printCrop`) is a share of the **finished** picture: the film's whole canvas where a film edge
//  is on. The export cuts it last, and 个性化 and 导出 draw it so. 冲洗 and 二级调色 hold the edge back
//  (`FrameEdit.withoutPersonalize`), and until this they cut the same share out of the bare photograph, which is
//  another part of it: the pages before 个性化 and the file disagreed. What is stored keeps its meaning, so a file made
//  of an edit from before is the same file; a page with the bare photograph asks here where the crop lies on it.
//
//  **The map** is the frame's own: the gate's box on the film's canvas (`FilmGeometry.pictureBox`, the numbers the
//  guide, the masks and the watermarks use — it moves with the camera's body and the frame's seed), the cut that is in
//  the gate (`FilmFraming.resolved`), and the cut the page's picture is of. No ratio is assumed.
//
//  **The scan's tilt stays the film's.** A scan lies up to 0.35° off (`FilmLayout`), and the photograph with it. The bare
//  photograph has never shown that, with or without a crop, and does not here: a crop's middle is where the map puts it,
//  its angle is its own. Carried over instead, every crop would be a straightened one: a resample in the file where it is
//  a plain cut, and a dial that reads 0.1° on a page where nobody turned it. What it costs is the tilt itself: at the
//  crop's corners the page and the file are up to `tilt` × half the diagonal apart (about 0.1 % of the picture).
//
//  **The bare photograph has no film to show**, so of a crop that takes in some of the edge the page shows the
//  photograph's part (`onBare`), and all of it for one that only trims the film.
//
//  Pure: no view, no engine. `tools/held_edge_selftest.swift`; on the pages and the file, `tools/edge_crop_check.sh`.

import CoreGraphics
import Foundation

struct HeldEdgePlace: Equatable, Sendable {
    /// The finished picture, film and all, in the film's millimetres.
    let finished: CGSize
    /// The page's picture, in the original's pixels.
    let bare: CGSize
    /// Finished → the page's picture, both normalised, the scan's tilt in it.
    let map: MaskMatrix
    /// The gate on the page's picture, normalised: what of it the film was exposed to.
    let gate: CGRect
    /// What of the page's picture is in the file: `gate` inside the picture.
    let seen: CGRect
    /// The page's pixels in a millimetre of the film, across and down.
    private let scale: CGSize

    /// `film` is the gate on the canvas, `framing` the cut that is in it, `bare` the cut the page's picture is of, `source`
    /// the photograph. Nil where a map cannot be made of them.
    init?(film: MaskFrame.FilmBox, framing: Geometry, bare cut: Geometry, source: CGSize) {
        let s = CGSize(width: max(source.width, 1), height: max(source.height, 1))
        let out = cut.outputSize(for: s)
        guard film.canvasMM.width > 0, film.canvasMM.height > 0, film.box.width > 0, film.box.height > 0 else { return nil }
        // Both cuts are made in the same corrected frame: a film's framing carries the photograph's own perspective.
        let gateToFrame = MaskMatrix.through { framing.sourcePoint(forOutput: $0, imageSize: s) }
        let bareToFrame = MaskMatrix.through { cut.sourcePoint(forOutput: $0, imageSize: s) }
        let gateToBare = bareToFrame.inverted.after(gateToFrame)
        let map = gateToBare.after(MaskFrame.gate(film))
        guard map.m.allSatisfy(\.isFinite), map.inverted.m.allSatisfy(\.isFinite) else { return nil }
        let a = gateToBare.apply(.zero), b = gateToBare.apply(CGPoint(x: 1, y: 1))
        let gate = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        // A side a hair from the picture's is the picture's.
        func held(_ v: CGFloat) -> CGFloat { v < 1e-4 ? 0 : v > 1 - 1e-4 ? 1 : v }
        let x = held(gate.minX), y = held(gate.minY), seen = CGRect(x: x, y: y, width: held(gate.maxX) - x, height: held(gate.maxY) - y)
        guard seen.width > 0.001, seen.height > 0.001 else { return nil }
        finished = film.canvasMM
        bare = out
        self.map = map
        self.gate = gate
        self.seen = seen
        let o = map.apply(.zero), ex = map.apply(CGPoint(x: 1, y: 0)), ey = map.apply(CGPoint(x: 0, y: 1))
        scale = CGSize(width: hypot((ex.x - o.x) * out.width, (ex.y - o.y) * out.height) / finished.width,
                       height: hypot((ey.x - o.x) * out.width, (ey.y - o.y) * out.height) / finished.height)
        guard scale.width.isFinite, scale.height.isFinite, scale.width > 0, scale.height > 0 else { return nil }
    }

    // MARK: the crop as stored → on the page's picture

    /// Edit's crop as it is made of the page's picture: where the file's lies on it, and of a crop that takes in some of
    /// the film the photograph's part. The turns, the flips and a straighten are the crop's own.
    func onBare(_ stored: Geometry) -> Geometry {
        guard Self.cuts(stored) else { return stored }
        var g = placed(stored.onFinished(finished))
        if !holds(g) {
            if let part = part(of: g) { g.crop = part } else {
                g.crop = CropRect(x: seen.minX, y: seen.minY, width: seen.width, height: seen.height)
                g.angle = 0
            }
        }
        g.intendedSize = nil
        g.aspect = .free
        return g
    }

    /// Whether a crop leaves anything out: turned or flipped only, it does not, and a page shows what it shows without one.
    static func cuts(_ g: Geometry) -> Bool { !g.crop.isFull || g.angle != 0 }

    /// Whether the picture `cut` leaves of the photograph has all of `other`'s in it, to a five-hundredth of its side.
    static func holds(_ other: Geometry, in cut: Geometry, source: CGSize) -> Bool {
        [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].allSatisfy { corner in
            let p = cut.outputPoint(forSource: other.sourcePoint(forOutput: corner, imageSize: source), imageSize: source)
            return p.x > -0.002 && p.x < 1.002 && p.y > -0.002 && p.y < 1.002
        }
    }

    /// `crop`, its middle, its sides and its angle on the page's picture, wherever that is.
    private func placed(_ crop: Geometry) -> Geometry {
        var g = crop
        let c = map.apply(crop.centre)
        let w = crop.crop.width * finished.width * scale.width / bare.width
        let h = crop.crop.height * finished.height * scale.height / bare.height
        g.crop = CropRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        g.vertical = 0
        g.horizontal = 0
        return g
    }

    /// Whether a crop of the page's picture is all photograph.
    private func holds(_ g: Geometry) -> Bool {
        g.corners(in: bare).allSatisfy {
            $0.x >= seen.minX - 1e-9 && $0.x <= seen.maxX + 1e-9 && $0.y >= seen.minY - 1e-9 && $0.y <= seen.maxY + 1e-9
        }
    }

    /// The photograph's part of a crop that takes in some of the film: level, the rectangle the two share; straightened,
    /// the crop's own way round, as large as is all photograph. Nil for a crop of the film alone: it has none, and the page
    /// then shows the photograph. `shaped`: with the crop's own ratio, for one that is held to it.
    private func part(of g: Geometry, shaped: Bool = false) -> CropRect? {
        func enough(_ c: CropRect) -> CropRect? { c.width * bare.width >= Geometry.minSide && c.height * bare.height >= Geometry.minSide ? c : nil }
        guard g.angle != 0 || shaped else {
            let both = g.crop.rect.intersection(seen)
            return both.isNull ? nil : enough(CropRect(x: both.minX, y: both.minY, width: both.width, height: both.height))
        }
        // The crop's outline cut by the photograph's, boxed in the crop's own axes, then made smaller about the box's middle,
        // or about the outline's where that leaves more (a corner alone has its box's middle outside it).
        let shape = Self.clipped(g.corners(in: bare), to: seen).map { g.unrotated($0, in: bare) }
        guard shape.count > 2 else { return nil }
        let xs = shape.map(\.x), ys = shape.map(\.y)
        let w = shaped ? g.crop.width : xs.max()! - xs.min()!, h = shaped ? g.crop.height : ys.max()! - ys.min()!, n = CGFloat(shape.count)
        let middles = [CGPoint(x: (xs.min()! + xs.max()!) / 2, y: (ys.min()! + ys.max()!) / 2),
                       CGPoint(x: xs.reduce(0, +) / n, y: ys.reduce(0, +) / n)]
        let cuts = middles.map { middle -> CropRect in
            let c = g.rotated(middle, in: bare)
            var cut = g
            cut.crop = CropRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
            return Self.fitted(cut) { holds($0) }.crop
        }
        return cuts.max { $0.width * $0.height < $1.width * $1.height }.flatMap(enough)
    }

    // MARK: Edit's crop page, on the photograph

    /// The stored crop as the crop page opens with it, on the page's picture. A ratio stays one where the box is the whole
    /// crop: the finished picture's own (原始比例) is not the photograph's, and is a free one here.
    func onPage(_ stored: Geometry) -> Geometry {
        guard Self.cuts(stored) else { return stored }
        let crop = stored.onFinished(finished)
        var g = onBare(stored)
        if holds(placed(crop)), crop.aspect.canonical != .original {
            g.aspect = crop.aspect
            g.intendedSize = crop.intendedSize.map {
                CGSize(width: $0.width * finished.width * scale.width / bare.width, height: $0.height * finished.height * scale.height / bare.height)
            }
        }
        if g.crop.isAllBut(1e-9) { g.crop = .full }
        return g
    }

    /// A box drawn on the page's picture, as Edit's crop is stored: the part of the finished picture that is that part of
    /// the photograph. The whole of it — nothing cut, only turned or flipped — is the whole finished picture, film and all.
    ///
    /// The page has all of the photograph, a gate of another shape only some of it: of a box drawn past the gate the part
    /// the film has is kept, and one that has none of it changes nothing. At the gate's own edge the box stops short of the
    /// film: the tilt would let a sliver of it in.
    ///
    /// `was` is the crop the page opened with: a box nobody moved (`onPage(was)`'s) is that crop to the last digit,
    /// whatever of the film it takes in, under the turns and flips as they are now.
    func stored(_ page: Geometry, was: Geometry) -> Geometry {
        var g = page
        g.vertical = 0
        g.horizontal = 0
        let opened = onPage(was)
        func asItWas() -> Geometry {
            g.crop = was.crop
            g.angle = was.angle
            g.intendedSize = was.intendedSize
            g.aspect = page.aspect != opened.aspect && page.aspect.canonical == opened.aspect.canonical ? was.aspect.transposed : was.aspect
            return g
        }
        if page.crop == opened.crop, page.angle == opened.angle, page.aspect.canonical == opened.aspect.canonical { return asItWas() }
        guard Self.cuts(page) else { g.aspect = kept(page.aspect); g.crop = .full; g.intendedSize = nil; return g }
        return onFilm(page) ?? asItWas()
    }

    /// A crop of the page's picture as one of the finished picture, with no film in it: the part of it the film has. Nil
    /// for one the film has nothing of.
    func onFilm(_ page: Geometry) -> Geometry? {
        var g = page, box = page
        g.vertical = 0
        g.horizontal = 0
        g.aspect = kept(page.aspect)
        if !holds(page) {
            guard let part = part(of: page, shaped: page.aspect != .free) else { return nil }
            box.crop = part
        }
        let c = map.inverted.apply(box.centre)
        let kx = bare.width / scale.width / finished.width, ky = bare.height / scale.height / finished.height
        let w = box.crop.width * kx, h = box.crop.height * ky
        g.crop = CropRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
        g.intendedSize = page.intendedSize.map { CGSize(width: $0.width * kx, height: $0.height * ky) }
        return clearOfTheFilm(g)
    }

    /// A ratio of the page's picture on the finished one: a fixed ratio is the same on both, the page's own is the fixed
    /// one it is, or none.
    private func kept(_ aspect: CropAspect) -> CropAspect {
        guard aspect.canonical == .original, let r = aspect.ratio(sourceAspect: bare.width / bare.height) else { return aspect }
        return CropAspect.allCases.first { $0.fixedRatio.map { abs($0 / r - 1) < 0.004 } ?? false } ?? .free
    }

    /// `g`, a crop of the finished picture, with no film in it.
    private func clearOfTheFilm(_ g: Geometry) -> Geometry {
        func over(_ g: Geometry) -> [CGPoint] { g.corners(in: finished).map { map.apply($0) } }
        func clear(_ g: Geometry) -> Bool {
            over(g).allSatisfy { $0.x >= gate.minX - 1e-9 && $0.x <= gate.maxX + 1e-9 && $0.y >= gate.minY - 1e-9 && $0.y <= gate.maxY + 1e-9 }
        }
        guard !clear(g) else { return g }
        var cut = g
        // Level and free: each side by itself, so a side drawn inside the photograph stays where it was drawn.
        if g.angle == 0, g.aspect == .free {
            for _ in 0..<3 where !clear(cut) {
                let c = over(cut)                                       // clockwise from the top left
                let across = bare.width / scale.width / finished.width, down = bare.height / scale.height / finished.height
                let left = max(gate.minX - min(c[0].x, c[3].x), 0) * across, right = max(max(c[1].x, c[2].x) - gate.maxX, 0) * across
                let top = max(gate.minY - min(c[0].y, c[1].y), 0) * down, bottom = max(max(c[2].y, c[3].y) - gate.maxY, 0) * down
                cut.crop = CropRect(x: cut.crop.x + left, y: cut.crop.y + top,
                                    width: cut.crop.width - left - right, height: cut.crop.height - top - bottom)
            }
        }
        return clear(cut) ? cut : Self.fitted(cut, clear)
    }

    // MARK: the film edge switched, or another film taken

    /// **Edit's crop after the finished picture changed under it** (the owner, 2026-12-27, asked whether a crop follows the
    /// photograph when the film edge is switched after it was made: 「跟着照片走」): `crop`, a share of the finished picture
    /// `a`, as the share of `b` that has the same part of the photograph. Until this the share stayed as it was, and with
    /// the edge switched the file was of another part.
    ///
    /// - The edge off: the photograph's part of it, which is what 冲洗 showed with the edge on (`onPage`).
    /// - The edge on: the same part, and no film comes into it: a crop is what the picture was cut to (`onFilm`). A crop
    ///   the gate has nothing of cannot be kept, and is none.
    /// - Another film, turn, view or body: the same part again. A crop with some of the film in it goes as far past the
    ///   photograph as it did, and a side of it that lay on the film's own edge lies on the new one's.
    ///
    /// The photograph's own cut is one of both (`FinishedLayout.framing` differs by the gate alone): a changed cut is not
    /// this one's to follow.
    static func follow(_ crop: Geometry, from a: FinishedLayout, to b: FinishedLayout) -> Geometry {
        guard cuts(crop), a != b else { return crop }
        var none = crop
        none.crop = .full; none.angle = 0; none.intendedSize = nil; none.aspect = .free
        switch (a.film, b.film) {
        case (nil, nil): return crop
        case (let film?, nil):
            return HeldEdgePlace(film: film, framing: a.framing, bare: b.framing, source: a.source)?.onPage(crop) ?? crop
        case (nil, let film?):
            guard let to = HeldEdgePlace(film: film, framing: b.framing, bare: a.framing, source: a.source) else { return crop }
            return to.onFilm(crop.onFinished(to.bare)) ?? none
        case (let was?, let film?):
            // Over the whole photograph: either gate can have what the other has not.
            var whole = a.framing
            whole.crop = .full; whole.intendedSize = nil; whole.aspect = .free
            guard let from = HeldEdgePlace(film: was, framing: a.framing, bare: whole, source: a.source),
                  let to = HeldEdgePlace(film: film, framing: b.framing, bare: whole, source: a.source) else { return crop }
            let page = from.placed(crop.onFinished(from.finished))
            if from.holds(page) { return to.onFilm(from.onPage(crop)) ?? none }
            return to.withFilm(page, was: crop.onFinished(from.finished)) ?? none
        }
    }

    /// `page`, a crop that goes past the photograph, on this film: `was` is the same on the film it was made on.
    private func withFilm(_ page: Geometry, was: Geometry) -> Geometry? {
        var g = page
        let c = map.inverted.apply(page.centre)
        let w = page.crop.width * bare.width / scale.width / finished.width, h = page.crop.height * bare.height / scale.height / finished.height
        var x0 = c.x - w / 2, x1 = c.x + w / 2, y0 = c.y - h / 2, y1 = c.y + h / 2
        if g.angle == 0 {
            let e = 1e-6
            x0 = was.crop.x < e ? 0 : max(x0, 0); x1 = was.crop.x + was.crop.width > 1 - e ? 1 : min(x1, 1)
            y0 = was.crop.y < e ? 0 : max(y0, 0); y1 = was.crop.y + was.crop.height > 1 - e ? 1 : min(y1, 1)
        }
        guard x1 - x0 > 0.001, y1 - y0 > 0.001 else { return nil }
        g.crop = CropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        g.intendedSize = nil
        g.aspect = abs((x1 - x0) / w - 1) < 1e-6 && abs((y1 - y0) / h - 1) < 1e-6 && was.aspect.canonical != .original ? was.aspect : .free
        guard g.angle != 0 else { return g }
        return Self.fitted(g) { $0.corners(in: finished).allSatisfy { $0.x > -1e-9 && $0.x < 1 + 1e-9 && $0.y > -1e-9 && $0.y < 1 + 1e-9 } }
    }

    // MARK: rectangles

    /// `g` made smaller about its own middle until `fits` says so (`Geometry.fitted`, for a frame that is not the unit square).
    private static func fitted(_ g: Geometry, _ fits: (Geometry) -> Bool) -> Geometry {
        guard !fits(g) else { return g }
        let c = g.centre
        func at(_ k: Double) -> Geometry {
            var t = g
            t.crop = CropRect(x: c.x - g.crop.width * k / 2, y: c.y - g.crop.height * k / 2, width: g.crop.width * k, height: g.crop.height * k)
            return t
        }
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 { let mid = (lo + hi) / 2; if fits(at(mid)) { lo = mid } else { hi = mid } }
        return at(lo)
    }

    /// A convex outline cut by a rectangle.
    private static func clipped(_ shape: [CGPoint], to r: CGRect) -> [CGPoint] {
        let sides: [(CGPoint) -> CGFloat] = [{ $0.x - r.minX }, { r.maxX - $0.x }, { $0.y - r.minY }, { r.maxY - $0.y }]
        return sides.reduce(shape) { shape, inside in
            shape.indices.flatMap { i -> [CGPoint] in
                let a = shape[i], b = shape[(i + 1) % shape.count], da = inside(a), db = inside(b)
                var out: [CGPoint] = da >= 0 ? [a] : []
                if (da >= 0) != (db >= 0) { let t = da / (da - db); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
                return out
            }
        }
    }
}

/// What a finished picture is made of, as far as a crop of it can tell (`HeldEdgePlace.follow`): the film's canvas with
/// the gate on it, nil without a film edge, and the photograph's cut that is in the gate, or is the picture.
struct FinishedLayout: Equatable, Sendable {
    var film: MaskFrame.FilmBox?
    var framing: Geometry
    var source: CGSize
}

/// **What a crop was before the film edge moved it** (`HeldEdgePlace.follow`), a frame's last. Not kept on disk: what is
/// stored is the crop alone, as ever.
///
/// A crop carried over gives up what the other picture has no place for: its film with the edge off, the ends a square
/// gate has not. So the next carry is made of the crop somebody made and not of the last carried one: the edge switched
/// off and on is the crop it was, to the last digit, and ten format cards tried one after another take nothing off it.
struct FollowedCrop: Equatable, Sendable {
    /// The crop somebody made, and the finished picture it was made on.
    private(set) var made: Geometry
    private(set) var on: FinishedLayout
    /// The same as it is stored now.
    private(set) var crop: Geometry
    private(set) var at: FinishedLayout
    /// The kept develop the library had at the first carry, and the crop as it lies on that one: a tile draws it until
    /// the develop with the new edge is there.
    private(set) var develop: String?
    private(set) var onDevelop: Geometry

    init(_ crop: Geometry, from a: FinishedLayout, to b: FinishedLayout, develop: String?, last: FollowedCrop?) {
        let goesOn = last.map { $0.crop == crop && $0.at == a } ?? false
        made = goesOn ? last!.made : crop
        on = goesOn ? last!.on : a
        self.crop = b == on ? made : HeldEdgePlace.follow(made, from: on, to: b)
        at = b
        self.develop = develop
        onDevelop = goesOn && last!.develop == develop ? last!.onDevelop : crop
    }

    /// `crop`, stored for the finished picture `a`, on the picture `b` that a page still has. Nil where it is not the
    /// crop this one is of.
    func laid(_ crop: Geometry, from a: FinishedLayout, on b: FinishedLayout) -> Geometry? {
        guard crop == self.crop, a == at else { return nil }
        return b == on ? made : HeldEdgePlace.follow(made, from: on, to: b)
    }
}

private extension CropRect {
    func isAllBut(_ e: Double) -> Bool { abs(x) < e && abs(y) < e && abs(width - 1) < e && abs(height - 1) < e }
}
