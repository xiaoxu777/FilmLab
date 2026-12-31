//  MacLoupeGeometry.swift — 图库's loupe (Bridge's), its arithmetic: where the lens sits and what of the photograph it shows.
//
//  The owner, 2026-12-21: "阅览照片的时候我希望增加类似于 bridge 里点击一个地方就可以放大查看细节，比方说有没有糊之类的", and
//  of the two ways offered (the whole preview zoomed, or Bridge's floating lens), "B Bridge 放大镜". So a click on the
//  viewer's picture puts a square lens beside the spot, its pointed corner on it, showing the photograph at 100 % — one
//  of the original's pixels to one of the screen's — the spot at the lens's centre (`MacLoupe`, `MacLoupeLens`).
//
//  Pure: CoreGraphics only, so `tools/loupe_selftest.swift` holds every rule here without the app. Coordinates:
//  - **view**: the viewer's points, top-left origin; the picture is `picture`, a rect in them.
//  - **spot**: a point on the picture, normalised (0…1, top-left) — kept across photographs, so the lens stays on the
//    same part of the next frame of a burst.
//  - **source**: the original's pixels as decoded upright (`DigitalDecode.image`), top-left origin.
//  - **lens**: the lens's own points, (0, 0) its top-left corner.

import CoreGraphics
import Foundation

enum MacLoupeGeometry {
    /// The lens's magnifications: 100 %, 200 %, 400 % (the wheel over the lens steps through them, as Bridge's + and −).
    static let magnifications: [CGFloat] = [1, 2, 4]
    /// The wheel's travel for one step of magnification, points.
    static let travelPerStep: CGFloat = 40
    /// The side of a source tile, pixels: 1 MB at 8 bits a channel; a lens 520 px across touches at most nine.
    static let tileSide = 512

    // MARK: the picture

    /// A picture `aspect` wide over high, fitted in `box` and centred: what the viewer draws (`.fit`).
    static func fit(aspect: CGFloat, in box: CGRect) -> CGRect {
        guard aspect.isFinite, aspect > 0, box.width > 0, box.height > 0 else { return .zero }
        let size = box.width / box.height > aspect ? CGSize(width: box.height * aspect, height: box.height)
                                                   : CGSize(width: box.width, height: box.width / aspect)
        return CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// A view point as a spot on the picture, held onto it.
    static func spot(_ p: CGPoint, in picture: CGRect) -> CGPoint {
        guard picture.width > 0, picture.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(max((p.x - picture.minX) / picture.width, 0), 1),
                       y: min(max((p.y - picture.minY) / picture.height, 0), 1))
    }

    /// A spot as a view point.
    static func point(_ spot: CGPoint, in picture: CGRect) -> CGPoint {
        CGPoint(x: picture.minX + spot.x * picture.width, y: picture.minY + spot.y * picture.height)
    }

    // MARK: the lens

    /// Which corner of the lens points at the spot.
    enum Corner: Equatable, Sendable { case topLeading, topTrailing, bottomLeading, bottomTrailing }

    /// The lens's side in a viewer `box` large: two fifths of its short side, within 160…320 points.
    static func side(for box: CGSize) -> CGFloat {
        min(max(min(box.width, box.height) * 0.4, 160), 320)
    }

    /// The lens for a spot at `p`: below and to the right of it, its top-left corner on the spot (Bridge's), turned to
    /// the left and above where that would leave `bounds`; then held inside them, where even turned it does not fit.
    static func lens(at p: CGPoint, side: CGFloat, in bounds: CGRect) -> (rect: CGRect, corner: Corner) {
        let right = p.x + side <= bounds.maxX || p.x - side < bounds.minX
        let down = p.y + side <= bounds.maxY || p.y - side < bounds.minY
        var r = CGRect(x: right ? p.x : p.x - side, y: down ? p.y : p.y - side, width: side, height: side)
        r.origin.x = min(max(r.minX, bounds.minX), max(bounds.maxX - side, bounds.minX))
        r.origin.y = min(max(r.minY, bounds.minY), max(bounds.maxY - side, bounds.minY))
        let corner: Corner = down ? (right ? .topLeading : .topTrailing) : (right ? .bottomLeading : .bottomTrailing)
        return (r, corner)
    }

    // MARK: what the lens shows

    /// The linear part of the map lens points → source pixels: the picture's own map at the spot (`local`: view points →
    /// source pixels, its turns, flips and straighten kept), scaled so one lens point is `displayScale / magnification`
    /// source pixels — at 100 % one of the original's pixels to one of the screen's.
    static func lensLinear(local: CGAffineTransform, displayScale: CGFloat, magnification: CGFloat) -> CGAffineTransform {
        let det = abs(local.a * local.d - local.b * local.c)
        guard det > 0, det.isFinite, displayScale > 0, magnification > 0 else {
            return CGAffineTransform(scaleX: displayScale / max(magnification, 0.01), y: displayScale / max(magnification, 0.01))
        }
        let k = displayScale / magnification / det.squareRoot()
        return CGAffineTransform(a: local.a * k, b: local.b * k, c: local.c * k, d: local.d * k, tx: 0, ty: 0)
    }

    /// Lens points → source pixels: the lens's centre on the spot's source pixel (`spot`).
    static func lensToSource(linear: CGAffineTransform, side: CGFloat, spot: CGPoint) -> CGAffineTransform {
        let c = CGPoint(x: side / 2, y: side / 2).applying(CGAffineTransform(a: linear.a, b: linear.b, c: linear.c, d: linear.d, tx: 0, ty: 0))
        return CGAffineTransform(a: linear.a, b: linear.b, c: linear.c, d: linear.d, tx: spot.x - c.x, ty: spot.y - c.y)
    }

    /// How much larger the viewer's picture is drawn in the lens while the original's pixels are on their way: source
    /// pixels per view point (`local`'s scale) over source pixels per lens point.
    static func standInScale(local: CGAffineTransform, displayScale: CGFloat, magnification: CGFloat) -> CGFloat {
        let det = abs(local.a * local.d - local.b * local.c)
        guard det > 0, det.isFinite, displayScale > 0 else { return 1 }
        return det.squareRoot() * magnification / displayScale
    }

    /// The source pixels the lens covers (its four corners through `toSource`), `margin` pixels wider each way, on the
    /// source (`extent`); nil where none of the lens is on it.
    static func sourceRect(toSource: CGAffineTransform, side: CGFloat, margin: CGFloat, extent: CGSize) -> CGRect? {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: 0, y: side), CGPoint(x: side, y: side)]
            .map { $0.applying(toSource) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let r = CGRect(x: xs.min()! - margin, y: ys.min()! - margin,
                       width: xs.max()! - xs.min()! + margin * 2, height: ys.max()! - ys.min()! + margin * 2)
        let on = r.intersection(CGRect(origin: .zero, size: extent))
        return on.isNull || on.isEmpty ? nil : on
    }

    // MARK: tiles

    struct Tile: Hashable, Sendable {
        let x: Int, y: Int
    }

    /// The tiles a source rect touches, the one nearest its centre first (the lens fills from the middle out).
    static func tiles(covering rect: CGRect, extent: CGSize, side: Int = tileSide) -> [Tile] {
        guard side > 0, extent.width > 0, extent.height > 0, !rect.isNull, !rect.isEmpty else { return [] }
        let s = CGFloat(side)
        let cols = Int((extent.width / s).rounded(.up)), rows = Int((extent.height / s).rounded(.up))
        let x0 = max(Int((rect.minX / s).rounded(.down)), 0), x1 = min(Int((rect.maxX / s).rounded(.up)) - 1, cols - 1)
        let y0 = max(Int((rect.minY / s).rounded(.down)), 0), y1 = min(Int((rect.maxY / s).rounded(.up)) - 1, rows - 1)
        guard x0 <= x1, y0 <= y1 else { return [] }
        var out: [Tile] = []
        for y in y0...y1 { for x in x0...x1 { out.append(Tile(x: x, y: y)) } }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        func d(_ t: Tile) -> CGFloat {
            let r = tileRect(t, extent: extent, side: side)
            return hypot(r.midX - c.x, r.midY - c.y)
        }
        return out.sorted { (d($0), $0.y, $0.x) < (d($1), $1.y, $1.x) }
    }

    /// A tile's pixels on the source, cut at its right and bottom edges.
    static func tileRect(_ t: Tile, extent: CGSize, side: Int = tileSide) -> CGRect {
        let s = CGFloat(side)
        let r = CGRect(x: CGFloat(t.x) * s, y: CGFloat(t.y) * s, width: s, height: s)
        return r.intersection(CGRect(origin: .zero, size: extent))
    }

    // MARK: the pointer

    /// What a click on the viewer does: Bridge's — on the picture it opens the lens there, or moves it there; on the lens
    /// it puts it away; off the picture it puts it away.
    enum Click: Equatable { case open(CGPoint), move(CGPoint), close, none }

    static func click(at p: CGPoint, isOpen: Bool, lens: CGRect?, picture: CGRect) -> Click {
        if isOpen, let lens, lens.contains(p) { return .close }
        guard picture.contains(p) else { return isOpen ? .close : .none }
        return isOpen ? .move(spot(p, in: picture)) : .open(spot(p, in: picture))
    }

    /// A drag: one begun on the lens carries it (the spot moves as the pointer does, wherever on the lens it was
    /// taken); one begun on the picture puts the spot under the pointer. Held on the picture either way.
    static func dragged(from start: CGPoint, spotAtStart: CGPoint, by translation: CGSize, startedOnLens: Bool,
                        picture: CGRect) -> CGPoint {
        if startedOnLens {
            let p = point(spotAtStart, in: picture)
            return spot(CGPoint(x: p.x + translation.width, y: p.y + translation.height), in: picture)
        }
        return spot(CGPoint(x: start.x + translation.width, y: start.y + translation.height), in: picture)
    }

    /// The magnification a wheel's travel since it began (`travel`, points; up is larger) makes of `start`.
    static func magnification(from start: CGFloat, travel: CGFloat) -> CGFloat {
        let i = magnifications.firstIndex(of: start) ?? 0
        let steps = Int((travel / travelPerStep).rounded(.towardZero))
        return magnifications[min(max(i + steps, 0), magnifications.count - 1)]
    }

    /// The label in the lens's corner: "100%", "200%", "400%".
    static func label(_ magnification: CGFloat) -> String { "\(Int((magnification * 100).rounded()))%" }
}
