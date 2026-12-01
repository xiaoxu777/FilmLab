import SwiftUI
import UIKit

/// Grid, navigator, preview. Only the overlay positions and the visible preview slot interpolate.
struct FilmLabChromeLibraryLayout: Layout {
    let sidebarWidth: CGFloat
    let share: Double
    let least: CGFloat
    let gridLeast: CGFloat
    let target: FilmLabChromeAxes
    let fadeOnly: Bool
    var column: CGFloat
    var preview: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(column, preview) }
        set { column = newValue.first; preview = newValue.second }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let c = min(1, max(column, 0)), p = min(1, max(preview, 0))
        if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.fractions.library(c, p) }
        func previewWidth(_ room: CGFloat) -> CGFloat {
            1 + FilmLabLibrarySplit.previewWidth(room: max(0, room - 1), share: share, least: least, gridLeast: gridLeast)
        }
        func place(_ i: Int, _ x: CGFloat, _ width: CGFloat) {
            subviews[i].place(at: CGPoint(x: b.minX + x, y: b.minY), anchor: .topLeading,
                              proposal: .init(width: max(0, width), height: b.height))
        }
        let left = target.column ? sidebarWidth : 0
        let room = max(0, b.width - left)
        // One layout at the final width; the grid then rides the sidebar's edge instead of standing at its end from
        // the first frame.
        place(0, fadeOnly ? left : sidebarWidth * c, room - (target.band ? previewWidth(room) : 0))
        place(1, fadeOnly ? 0 : sidebarWidth * (c - 1), sidebarWidth)
        let width = previewWidth(fadeOnly ? room : b.width - sidebarWidth * c)
        place(2, b.width - width * (fadeOnly ? 1 : p), width)
    }
}

/// A single compositor drawing of yesterday's rows dissolves above the new layout. The preview keeps
/// its live view at its last published size behind its drawing; the photo and its foot fit independently.
@MainActor final class FilmLabChromeLibraryDrawings {
    weak var grid: FilmLabChromeDrawing.Port?
    weak var preview: FilmLabChromeDrawing.Port?
    func prepare(aspect: CGFloat?, foot: CGFloat, losingSelection: Bool, fadeOnly: Bool) {
        grid?.dissolveGrid()
        if let aspect { preview?.keepPreview(aspect: aspect, foot: foot, replacing: losingSelection, fadeOnly: fadeOnly) }
    }
}

struct FilmLabChromeDrawing: UIViewRepresentable {
    let drawings: FilmLabChromeLibraryDrawings
    var preview = false
    var moving = false
    var row: MacImage.ID?
    var gridRows: [MacImage] = []

    func makeUIView(context: Context) -> Port {
        let port = Port()
        port.isUserInteractionEnabled = false
        port.accessibilityElementsHidden = true
        if preview {
            drawings.preview = port
            if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.preview(port) }
        } else {
            port.clipsToBounds = true
            drawings.grid = port
        }
        return port
    }
    func updateUIView(_ port: Port, context: Context) {
        if !preview {
            port.gridRows = gridRows
            if !moving { port.finishGrid() }
        }
        if preview {
            // A newly selected photo takes over even during a reversal. A cleared selection
            // leaves its old pixels on the outgoing edge until the fold actually finishes.
            if !moving || (row != nil && row != port.row) { port.releasePreview() }
            port.hasSelection = row != nil
            if let row { port.row = row }
        }
    }

    @MainActor final class Port: UIView {
        var row: MacImage.ID?
        var gridRows: [MacImage] = []
        var hasSelection = false
        var hasPictureSlot: Bool { hasSelection || photo != nil }
        private var photo: UIView?
        private var footer: UIView?
        private var gridImage: UIView?
        private var oldGridInWindow: CGRect?
        private var original = CGSize.zero
        private var aspect: CGFloat = 1
        private var foot: CGFloat = 0
        private var fadeOnly = false
        private var anchor: (scroll: UIScrollView, row: MacImage.ID, index: Int, phase: CGFloat, width: CGFloat)?

        private func capture(_ rect: CGRect) -> UIView? {
            guard let window, rect.width > 1, rect.height > 1 else { return nil }
            let region: CGRect
            if let layer = layer.presentation(), let root = window.layer.presentation() { region = layer.convert(rect, to: root) }
            else { region = convert(rect, to: window) }
            return window.resizableSnapshotView(from: region, afterScreenUpdates: false, withCapInsets: .zero)
        }

        func dissolveGrid() {
            // A reversal must capture the live rows, without the previous outgoing drawing.
            gridImage?.removeFromSuperview()
            gridImage = nil
            guard let window else { return }
            // Use the scrolling surface under this grid, not a selected cell which may be offscreen.
            anchor = nil
            oldGridInWindow = convert(bounds, to: window)
            var hit = window.hitTest(convert(CGPoint(x: bounds.midX, y: bounds.midY), to: window), with: nil)
            while let view = hit {
                if let scroll = view as? UIScrollView {
                    let layout = rowLayout(scroll.bounds.width)
                    let y = scroll.contentOffset.y + scroll.adjustedContentInset.top
                    let stride = layout.cellHeight + layout.spacing
                    let top = max(0, (y - layout.edge) / stride)
                    let index = Int(top) * layout.columns
                    if gridRows.indices.contains(index) {
                        anchor = (scroll, gridRows[index].id, index, top - floor(top), scroll.bounds.width)
                    }
                    break
                }
                hit = view.superview
            }
            guard let drawing = capture(bounds) else { setNeedsLayout(); return }
            drawing.frame = bounds
            drawing.isUserInteractionEnabled = false
            addSubview(drawing)
            gridImage = drawing
            // The new grid is already opaque. Only this old drawing fades, even in a slowed check.
            UIView.animate(withDuration: 0.10, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: { drawing.alpha = 0 }) { _ in
                drawing.removeFromSuperview()
                if self.gridImage === drawing {
                    self.gridImage = nil
                    self.oldGridInWindow = nil
                }
            }
            setNeedsLayout()
        }

        func finishGrid() { anchor = nil }

        private func rowLayout(_ width: CGFloat) -> MacRowLayout {
            MacRowLayout(width: width, cell: MacLibraryBrowser.shared.cell, count: 0, aspectAt: { _ in 1 })
        }

        func keepPreview(aspect: CGFloat, foot: CGFloat, replacing: Bool, fadeOnly: Bool) {
            guard photo == nil, aspect > 0 else { return }
            self.fadeOnly = fadeOnly
            self.foot = max(0, min(bounds.height, foot))
            self.aspect = aspect
            original = bounds.size
            let height = bounds.height - self.foot
            guard let picture = capture(CGRect(x: 0, y: 0, width: bounds.width, height: height)) else { return }
            let bottom = capture(CGRect(x: 0, y: height, width: bounds.width, height: self.foot))
            photo = picture
            backgroundColor = UIColor(Theme.well)
            clipsToBounds = true
            addSubview(picture)
            if let bottom {
                footer = bottom
                addSubview(bottom)
            }
            setNeedsLayout()
            if fadeOnly && !replacing {
                UIView.animate(withDuration: 0.18 * FilmLabChromeOptions.slow) {
                    picture.alpha = 0
                    bottom?.alpha = 0
                    self.backgroundColor = .clear
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let gridImage, let oldGridInWindow, let window { gridImage.frame = convert(oldGridInWindow, from: window) }
            if let a = anchor {
                let width = a.scroll.bounds.width
                if abs(a.width - width) > 0.5 {
                    anchor = nil
                    let layout = rowLayout(width)
                    let index = gridRows.indices.contains(a.index) && gridRows[a.index].id == a.row ? a.index :
                        (gridRows.firstIndex { $0.id == a.row } ?? min(a.index, max(0, gridRows.count - 1)))
                    let y = index == 0 && a.phase == 0 ? 0 :
                        layout.edge + (CGFloat(index / layout.columns) + a.phase) * (layout.cellHeight + layout.spacing)
                    let limit = max(-a.scroll.adjustedContentInset.top,
                                    a.scroll.contentSize.height - a.scroll.bounds.height + a.scroll.adjustedContentInset.bottom)
                    a.scroll.setContentOffset(CGPoint(x: a.scroll.contentOffset.x, y: min(limit, y - a.scroll.adjustedContentInset.top)), animated: false)
                }
            }
            guard let photo else { return }
            let oldHeight = original.height - foot, height = bounds.height - foot
            let inset = 2 * MacMetric.pt(12)
            func fit(_ width: CGFloat, _ height: CGFloat) -> CGFloat {
                max(1, min(width - inset, (height - inset) * aspect))
            }
            let scale = fadeOnly ? 1 : fit(bounds.width, height) / fit(original.width, oldHeight)
            let size = CGSize(width: original.width * scale, height: oldHeight * scale)
            photo.frame = CGRect(x: bounds.midX - size.width / 2, y: height / 2 - size.height / 2,
                                 width: size.width, height: size.height)
            footer?.frame = CGRect(x: 0, y: height, width: original.width, height: foot)
        }

        func probeFrames(aspect: CGFloat) -> (CGRect?, CGRect?) {
            guard let window else { return (nil, nil) }
            let area = FilmLabPhotosArea.shared
            let footerHeight = photo != nil ? foot :
                bounds.height * (area.libraryFoot?.height ?? 0) / max(1, area.preview?.height ?? 1)
            let viewer = CGRect(origin: .zero, size: CGSize(width: bounds.width, height: max(0, bounds.height - footerHeight)))
            let box = viewer.insetBy(dx: MacMetric.pt(12), dy: MacMetric.pt(12))
            guard box.width > 0, box.height > 0, aspect > 0 else { return (nil, nil) }
            let width = min(box.width, box.height * aspect)
            let picture = CGRect(x: viewer.midX - width / 2, y: viewer.midY - width / aspect / 2,
                                 width: width, height: width / aspect)
            func global(_ r: CGRect) -> CGRect {
                if let shown = layer.presentation(), let root = window.layer.presentation() { return shown.convert(r, to: root) }
                return convert(r, to: window)
            }
            return (global(viewer), global(picture))
        }

        func releasePreview() {
            photo?.removeFromSuperview()
            footer?.removeFromSuperview()
            photo = nil
            footer = nil
            backgroundColor = .clear
        }
    }
}
