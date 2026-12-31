//  MacLoupeLens.swift — 图库's loupe on screen: the lens beside the spot, the original's pixels in it (`MacLoupe`).
//
//  Bridge's lens, in FilmLab's drawing: a square two fifths of the viewer's short side (160–320 pt), its corner on the
//  spot pointed and the others rounded, a white rim with a dark hairline outside it so it reads on a sky and on a
//  shadow alike, and in its far corner the magnification — "100%", and "正在载入原图" beside it while the original's
//  pixels for what it covers are still on their way. Until they come the lens shows the viewer's own picture drawn as
//  much larger (soft, and said to be loading: never taken for the photograph's sharpness); each tile is laid over it
//  as it arrives, nearest the spot first.
//
//  The lens takes no pointer: the viewer reads every click and drag (`BrowserViewerSplit`), so what a click does is
//  decided in one place (`MacLoupeGeometry.click`).

import SwiftUI

/// What the viewer's loupe needs of the picture the viewer shows.
struct MacLoupeTarget {
    let key: MacLoupeSourceKey
    /// The picture in the viewer, its points.
    let picture: CGRect
    /// A spot on the picture (normalised) → the source (normalised, top-left): the frame's own map to its original
    /// (`MaskFrame.view`), or a file's camera crop.
    let toSource: (CGPoint) -> CGPoint
    /// The source's size in pixels as known before it is opened (the frame's, the file's).
    let guessedSize: CGSize

    /// Where the lens is and what it shows, for a spot, a magnification, a screen.
    struct Layout {
        let lens: CGRect
        let corner: MacLoupeGeometry.Corner
        let extent: CGSize
        /// Lens points → source pixels.
        let toSource: CGAffineTransform
        let standIn: CGFloat
        /// The tiles the lens shows, and those a little around it (read ahead for a drag).
        let shown: [MacLoupeGeometry.Tile]
        let wanted: [MacLoupeGeometry.Tile]
    }

    func layout(spot: CGPoint, magnification: CGFloat, displayScale: CGFloat, extent known: CGSize?, in bounds: CGRect) -> Layout {
        let extent = known ?? guessedSize
        let p = MacLoupeGeometry.point(spot, in: picture)
        let side = MacLoupeGeometry.side(for: bounds.size)
        let (lens, corner) = MacLoupeGeometry.lens(at: p, side: side, in: bounds)
        // The picture's own map at the spot, view points → source pixels (three points of it: it is affine but for a
        // perspective, and at a lens's size a perspective is too).
        let e: CGFloat = 1e-3
        let s0 = toSource(spot), sx = toSource(CGPoint(x: spot.x + e, y: spot.y)), sy = toSource(CGPoint(x: spot.x, y: spot.y + e))
        let pw = max(picture.width, 1), ph = max(picture.height, 1)
        let local = CGAffineTransform(a: (sx.x - s0.x) / e * extent.width / pw, b: (sx.y - s0.y) / e * extent.height / pw,
                                      c: (sy.x - s0.x) / e * extent.width / ph, d: (sy.y - s0.y) / e * extent.height / ph,
                                      tx: 0, ty: 0)
        let linear = MacLoupeGeometry.lensLinear(local: local, displayScale: displayScale, magnification: magnification)
        let toSource = MacLoupeGeometry.lensToSource(linear: linear, side: side,
                                                     spot: CGPoint(x: s0.x * extent.width, y: s0.y * extent.height))
        let shown = MacLoupeGeometry.sourceRect(toSource: toSource, side: side, margin: 0, extent: extent)
            .map { MacLoupeGeometry.tiles(covering: $0, extent: extent) } ?? []
        let around = MacLoupeGeometry.sourceRect(toSource: toSource, side: side, margin: 192, extent: extent)
            .map { MacLoupeGeometry.tiles(covering: $0, extent: extent) } ?? []
        return Layout(lens: lens, corner: corner, extent: extent, toSource: toSource,
                      standIn: MacLoupeGeometry.standInScale(local: local, displayScale: displayScale, magnification: magnification),
                      shown: shown, wanted: shown + around.filter { !shown.contains($0) })
    }
}

struct MacLoupeLens<Picture: View>: View {
    let target: MacLoupeTarget
    let layout: MacLoupeTarget.Layout
    /// Where the viewer lays its picture out (`picture` is drawn at this size), its points.
    let box: CGRect
    @ViewBuilder let picture: () -> Picture

    private struct Want: Equatable {
        let key: MacLoupeSourceKey
        let tiles: [MacLoupeGeometry.Tile]
    }

    var body: some View {
        let loupe = MacLoupe.shared
        let side = layout.lens.width
        let z = layout.standIn
        let p = MacLoupeGeometry.point(loupe.spot, in: target.picture)
        let kept = loupe.source == target.key ? loupe.tiles : [:]
        let drawn = layout.wanted.compactMap { t in kept[t].map { (t, $0) } }
        let loading = !loupe.failed && layout.shown.contains { kept[$0] == nil }
        let toLens = layout.toSource.inverted()
        let extent = layout.extent
        let crisp = loupe.magnification > 1
        let shape = Self.shape(layout.corner)
        ZStack(alignment: .topLeading) {
            Theme.well
            // The viewer's picture drawn as large as the lens draws, the spot at its centre: until the tiles come.
            picture()
                .frame(width: box.width, height: box.height)
                .scaleEffect(z, anchor: .topLeading)
                .offset(x: side / 2 - (p.x - box.minX) * z, y: side / 2 - (p.y - box.minY) * z)
            Canvas { ctx, _ in
                ctx.concatenate(toLens)
                for (tile, image) in drawn {
                    let r = MacLoupeGeometry.tileRect(tile, extent: extent)
                    ctx.draw(Image(decorative: image, scale: 1).interpolation(crisp ? .none : .high), in: r)
                }
            }
        }
        .frame(width: side, height: side, alignment: .topLeading)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5) }
        .overlay { shape.stroke(Color.black.opacity(0.45), lineWidth: 0.5) }
        .overlay(alignment: Self.labelCorner(layout.corner)) {
            HStack(spacing: MacMetric.pt(6)) {
                Text(verbatim: MacLoupeGeometry.label(loupe.magnification))
                if loading { Text(L("Loading original")) }
            }
            .font(MacMetric.font(11, .medium)).monospacedDigit()
            .foregroundStyle(Color.white)
            .padding(.horizontal, MacMetric.pt(7)).frame(height: MacMetric.pt(20))
            .background(Color.black.opacity(0.6), in: Capsule())
            .padding(MacMetric.pt(7))
        }
        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
        .position(x: layout.lens.midX, y: layout.lens.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: Want(key: target.key, tiles: layout.wanted), initial: true) { _, want in
            loupe.want(want.key, tiles: want.tiles)
        }
    }

    /// Square, rounded but for the corner on the spot.
    static func shape(_ corner: MacLoupeGeometry.Corner) -> UnevenRoundedRectangle {
        let r: CGFloat = 10, tip: CGFloat = 1
        return UnevenRoundedRectangle(topLeadingRadius: corner == .topLeading ? tip : r,
                                      bottomLeadingRadius: corner == .bottomLeading ? tip : r,
                                      bottomTrailingRadius: corner == .bottomTrailing ? tip : r,
                                      topTrailingRadius: corner == .topTrailing ? tip : r,
                                      style: .continuous)
    }

    /// The magnification in the corner across from the spot.
    static func labelCorner(_ corner: MacLoupeGeometry.Corner) -> Alignment {
        switch corner {
        case .topLeading: .bottomTrailing
        case .topTrailing: .bottomLeading
        case .bottomLeading: .topTrailing
        case .bottomTrailing: .topLeading
        }
    }
}
