//  DevelopRegions.swift — where the develop page's parts go: the column (PAGES.md §2).
//
//  The picture side — its top bar, the picture, a pair's layer picker under the piece, the filmstrip at
//  the foot — and the column, the two joined by one 1 pt line. With the column put away (⌘T) the picture
//  side is the window. One layout, so the picture is **the same view** however the window is resized:
//  its zoom, its compare line, its decode and the original held are kept, and the page's session is never
//  touched.

import SwiftUI

/// Which part of the page a child is.
enum DevelopRegion: Int {
    case top, canvas, layers, filmstrip, rule, controls
    /// the crop made in the page (`InlineCrop`), over the whole page; it draws its own two
    /// parts where `CropPlacement` says.
    case crop
    /// the grip on the line between the column and the picture side (`DividerGrip`).
    case columnGrip
    /// The full-height row of thumbnails below the info line.
    case thumbnails
}

private struct DevelopRegionKey: LayoutValueKey {
    static let defaultValue = DevelopRegion.canvas
}

extension View {
    func padPart(_ part: DevelopRegion) -> some View { layoutValue(key: DevelopRegionKey.self, value: part) }
}

struct DevelopRegions: Layout {
    var top: CGFloat
    var layers: CGFloat = 0
    var filmstrip: CGFloat
    /// How far the filmstrip sits into the window's bottom safe area, so it is lower on the screen
    /// (the owner, 2026-10-22); the picture ends where the strip starts.
    var filmstripReach: CGFloat = 0
    /// The column's width, as dragged (`PaneDividers`); fitted here to the page's width
    /// (`PaneDividers.columnRange`), so the page's body never reads the window's size (2026-11-22).
    var columnWidth: CGFloat = WindowLayout.columnWidth
    var thumbnailHeight: CGFloat = 0
    var columnReveal: CGFloat = 1
    var stripReveal: CGFloat = 1
    /// With Reduce Motion the reservation changes at once; outgoing chrome fades over the canvas.
    var immediate: FilmLabChromeAxes?
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(columnReveal, stripReveal) }
        set { columnReveal = newValue.first; stripReveal = newValue.second }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var parts: [DevelopRegion: LayoutSubview] = [:]
        for s in subviews where parts[s[DevelopRegionKey.self]] == nil { parts[s[DevelopRegionKey.self]] = s }
        func place(_ part: DevelopRegion, _ r: CGRect) {
            parts[part]?.place(at: r.origin, anchor: .topLeading,
                               proposal: ProposedViewSize(width: max(r.width, 0), height: max(r.height, 0)))
        }
        place(.crop, b)
        let fitted = columnWidth.clamped(to: PaneDividers.columnRange(in: b.width))
        let col = min(1, max(0, columnReveal)), strip = min(1, max(0, stripReveal))
        let reserved = (fitted + 1) * (immediate.map { $0.column ? 1 : 0 } ?? col)
        let px = b.minX + reserved, left = max(0, b.width - reserved)
        let shift = immediate == nil ? reserved - fitted - 1 : 0
        if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.fractions.editing(col, strip) }
        place(.top, CGRect(x: px, y: b.minY, width: left, height: top))
        let stripSlot = thumbnailHeight * (immediate.map { $0.band ? 1 : 0 } ?? strip)
        var foot = b.maxY - stripSlot
        // Only the scroll viewport changes width. The strip head and individual cells have fixed proposals.
        place(.thumbnails, CGRect(x: px, y: immediate == nil ? foot : b.maxY - thumbnailHeight,
                                  width: left, height: thumbnailHeight))
        if parts[.filmstrip] != nil {
            foot -= filmstrip - filmstripReach
            place(.filmstrip, CGRect(x: px, y: foot, width: left, height: filmstrip))
        }
        if parts[.layers] != nil {
            foot -= layers
            place(.layers, CGRect(x: px, y: foot, width: left, height: layers))
        }
        place(.canvas, CGRect(x: px, y: b.minY + top, width: left, height: foot - b.minY - top))
        place(.rule, CGRect(x: b.minX + shift + fitted, y: b.minY, width: 1, height: b.height))
        place(.controls, CGRect(x: b.minX + shift, y: b.minY, width: fitted, height: b.height))
        // The grip across the line, half on each side of it: laid over the whole page, it stands itself on the line
        // (`ColumnWidthGrip`, which reads the page's width so the page does not).
        place(.columnGrip, b.offsetBy(dx: shift, dy: 0))
    }
}
