//  BrowserViewerSplit.swift — the viewer beside the browser (Capture One's, 2026-10-24).
//
//  The owner: "an optional split of large preview and the library view". With the viewer shown
//  (the header's switch, ⌥⌘V) the chosen picture is drawn large at the left of the grid, and the grid
//  is a browser of `MacLibraryBrowser.browserWidth` beside it; under the picture, Capture One's line:
//  the exposure, the file's name, the rating and the colour label. A picture opened in Develop is drawn
//  as its frame (its develop), any other by its file's embedded preview — as the grid's cells are.
//  A double click opens it in Develop, as a cell's does.

import SwiftUI

struct BrowserViewerSplit: View {
    /// The picture the keys move from (`MacLibraryBrowser.primary`); nil when nothing is chosen.
    let image: MacImage?
    let open: (MacImage) -> Void
    /// How many pictures are chosen: the strip under the picture says so above one (`MacInfoStrip`).
    var chosen = 1
    /// FilmLab: the library page's viewer carries the browser's strip under it (`ShellFilmStrip`); the import's and the
    /// export page's do not.
    var filmStrip = false
    /// The line under the picture (`MacInfoStrip`). Off where the page says it its own way (图库's preview,
    /// `FilmLabLibraryPreview`).
    var infoStrip = true
    var frameBorder: ExportRecipe.FrameBorder? = nil
    var exportFrameID: LibraryFrame.ID? = nil
    /// The Export page's FilmLab mark over the picture (`FilmLabCreditMarkOverlay`); nil elsewhere, and while it is off.
    var credit: FilmLabCreditMarkInput? = nil
    /// 图库's loupe on the picture (`MacLoupe`): the library's viewers and the import's; not 导出's.
    var loupeOffered = true
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var loupeDrag: (spot: CGPoint, onLens: Bool)?
    @State private var wheelStart: CGFloat = 1
    private var loupe: MacLoupe { .shared }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let pad = MacMetric.pt(12)
                let box = CGSize(width: max(geo.size.width - pad * 2, 1), height: max(geo.size.height - pad * 2, 1))
                let bounds = CGRect(origin: .zero, size: geo.size)
                let boxRect = CGRect(x: pad, y: pad, width: box.width, height: box.height)
                let target = image.flatMap { loupeOffered ? loupeTarget($0, in: boxRect) : nil }
                let layout = target.map { $0.layout(spot: loupe.spot, magnification: loupe.magnification, displayScale: displayScale,
                                                    extent: loupe.source == $0.key ? loupe.extent : nil, in: bounds) }
                ZStack {
                    if let image {
                        picture(image, in: box)
                            .filmLabFlightSource(image, role: .preview)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { loupe.close(); open(image) }
                    } else {
                        Text(L("No image selected")).font(MacMetric.font(13)).foregroundStyle(Theme.dim)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                // 图库's loupe (Bridge's, `MacLoupe`): a click on the picture opens it there, a click on it puts it away,
                // a drag carries it; the wheel over it steps 100 / 200 / 400 %.
                .overlay {
                    if let image, let target, let layout, loupe.isOpen {
                        MacLoupeLens(target: target, layout: layout, box: boxRect) { picture(image, in: box) }
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard let target else { if loupe.isOpen { loupe.close() }; return }
                    switch MacLoupeGeometry.click(at: tap.location, isOpen: loupe.isOpen, lens: layout?.lens, picture: target.picture) {
                    case .open(let spot): loupe.open(at: spot)
                    case .move(let spot): loupe.spot = spot
                    case .close: loupe.close()
                    case .none: break
                    }
                })
                .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { drag in
                    guard let target, loupe.isOpen else { return }
                    if loupeDrag == nil {
                        loupeDrag = (loupe.spot, layout?.lens.contains(drag.startLocation) == true)
                    }
                    guard let start = loupeDrag else { return }
                    loupe.spot = MacLoupeGeometry.dragged(from: drag.startLocation, spotAtStart: start.spot, by: drag.translation,
                                                          startedOnLens: start.onLens, picture: target.picture)
                }.onEnded { _ in loupeDrag = nil }, including: loupe.isOpen ? .all : .subviews)
                .overlay {
                    if loupe.isOpen, let layout {
                        Color.clear.frame(width: layout.lens.width, height: layout.lens.height)
                            .macScrollZoom { phase, travel, _ in
                                if phase == .began { wheelStart = loupe.magnification }
                                loupe.magnification = MacLoupeGeometry.magnification(from: wheelStart, travel: travel)
                            }
                            .position(x: layout.lens.midX, y: layout.lens.midY)
                            .allowsHitTesting(false)
                    }
                }
                .task(id: image?.url) {
                    // A file's shape and camera crop, read off the main thread before the first click asks for them.
                    if loupeOffered, let image, image.develop == nil { await loupe.readHeader(image.url) }
                }
                .onChange(of: image == nil) { _, none in if none { loupe.close() } }
                .onDisappear { loupe.close() }
                .overlay(alignment: .top) {
                    if image?.isOffline == true {
                        Label(L("Not connected"), systemImage: "externaldrive.badge.xmark")
                            .font(MacMetric.font(12, .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, MacMetric.pt(8)).frame(height: MacMetric.pt(22))
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: MacMetric.pt(5), style: .continuous))
                            .padding(.top, pad)
                    }
                }
            }
            if infoStrip { MacInfoStrip(image: image.map(MacInfoStrip.Item.init), chosen: chosen, status: image.flatMap(statusLine)) }
            // FilmLab: the browser's strip, under the picture and not under the sidebar (`ShellFilmStrip`).
            if filmStrip, ShellFilmStrip.shown { ShellFilmStrip(open: open).frame(height: FilmStripBar.height) }
        }
        .background(Theme.well)
    }

    @ViewBuilder private func picture(_ image: MacImage, in box: CGSize) -> some View {
        if let id = (frameBorder?.enabled == true || credit != nil ? exportFrameID : nil) ?? image.develop?.frameID,
           let kept = library.frame(id) {
            let frame = MacShownFrame.of(kept, model: model)
            let a = MacShownFrame.aspect(frame)
            let fit = box.width / box.height > a ? CGSize(width: box.height * a, height: box.height)
                                                 : CGSize(width: box.width, height: box.width / a)
            let shows = id == exportFrameID ? credit : nil
            let paper = FilmLabFramePreviewFit(border: frameBorder, aspect: a, box: box, bare: fit, footer: shows?.footer ?? 0)
            FrameView(frame: frame, pointSize: max(fit.width, fit.height), contentMode: .fit)
                .frame(width: paper.picture.width, height: paper.picture.height)
                .overlay { if let shows { FilmLabCreditMarkOverlay(input: shows) } }
                .overlay { MacDevelopVeil(frame: frame, ring: MacMetric.pt(30), words: true) }
                .padding(paper.inset)
                .padding(.bottom, paper.footer)
                .background(paper.colour)
        } else {
            MacFileThumb(url: image.url, box: box)
        }
    }

    /// What the loupe shows of `image` (`MacLoupeTarget`): a frame through its own map to its original, a file as it is
    /// with its camera's crop; nil for what it cannot look into (a pair, a film, a disk away, a frame with no map).
    private func loupeTarget(_ image: MacImage, in box: CGRect) -> MacLoupeTarget? {
        guard !image.isOffline else { return nil }
        if let id = image.develop?.frameID {
            guard let kept = library.frame(id) else { return nil }
            let frame = MacShownFrame.of(kept, model: model)
            guard !frame.isComposite, !frame.isDemo, let url = frame.developSource,
                  let finished = model.finishedToSource(frame, edit: frame.edit) else { return nil }
            let size = DevelopedFrameView.finishedSize(frame: frame, edit: frame.edit, model: model)
            let toS = MaskFrame.view(finished: finished, printCrop: frame.edit.printCrop, finishedSize: size)
            return MacLoupeTarget(key: MacLoupeSourceKey(url: url, isRAW: frame.isRAW, decode: frame.edit.decode),
                                  picture: MacLoupeGeometry.fit(aspect: MacShownFrame.aspect(frame), in: box),
                                  toSource: { toS.apply($0) },
                                  guessedSize: CGSize(width: frame.originalSize.width, height: frame.originalSize.height))
        }
        guard image.kind == .raw || image.kind == .raster else { return nil }
        // The file's shape as its cell draws it: turned as the file says, cut to the camera's crop.
        let header = loupe.header(image.url)
        let pixels = image.pixelSize.map { CGSize(width: $0.width, height: $0.height) }
        guard let whole = header?.aspect.map({ CGFloat($0) }) ?? pixels.map({ $0.width / max($0.height, 1) }), whole > 0 else { return nil }
        let crop = header?.crop.map(\.rect) ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let aspect = whole * crop.width / max(crop.height, 0.0001)
        var guessed = pixels ?? CGSize(width: 6000, height: 6000 / whole)
        if (guessed.width > guessed.height) != (whole > 1) { guessed = CGSize(width: guessed.height, height: guessed.width) }
        return MacLoupeTarget(key: MacLoupeSourceKey(url: image.url, isRAW: image.kind == .raw, decode: DecodeSettings()),
                              picture: MacLoupeGeometry.fit(aspect: aspect, in: box),
                              toSource: { CGPoint(x: crop.minX + $0.x * crop.width, y: crop.minY + $0.y * crop.height) },
                              guessedSize: guessed)
    }

    /// The develop's line for a picture the library has made a frame of — the open page's own while one
    /// is open on it (`MacShownFrame`), else as the library keeps it; none for a file not yet a frame.
    private func statusLine(_ image: MacImage) -> (text: String, busy: Bool)? {
        guard let id = image.develop?.frameID, let kept = library.frame(id) else { return nil }
        if let session = model.openSession(id) { return (session.status.text, session.status.busy) }
        switch kept.develop {
        case .developing: return (L("Developing"), true)
        case .queued, .waiting: return (L("Waiting to develop"), true)
        case .developed, .failed: break
        }
        // A develop of an edit it no longer has (a paste whose develop was stopped, or the app quit first):
        // not "Developed · <the pasted film>" over the old picture.
        if MacPreviewStaleness.outOfDate(kept, model: model) { return (L("Preview out of date"), false) }
        let s = DevelopStatus.of(nil, frame: kept, hasDevelop: kept.shownDevelop != nil)
        return (s.text, s.busy)
    }
}

/// Fit the whole sheet inside the viewer or cell, with the same short-edge inset as the export.
/// `footer`: the bottom edge widened for 导出's FilmLab mark on the paper, of the picture's short edge (the file's).
struct FilmLabFramePreviewFit {
    let picture: CGSize
    let inset: CGFloat
    /// Paper added under the picture, points.
    var footer: CGFloat = 0
    let colour: Color

    init(border: ExportRecipe.FrameBorder?, aspect: CGFloat, box: CGSize, bare: CGSize, footer extra: Double = 0) {
        guard let border, border.enabled else {
            picture = bare; inset = 0; colour = .clear
            return
        }
        let ratio = CGFloat(border.aspect(around: Double(aspect), footer: extra))
        let width = min(box.width, box.height * ratio)
        let sheet = CGSize(width: width, height: width / ratio)
        let edges = border.previewEdges(in: sheet, pictureAspect: Double(aspect), footer: extra)
        inset = edges.inset
        footer = edges.footer
        picture = CGSize(width: sheet.width - inset * 2, height: sheet.height - inset * 2 - footer)
        colour = border.colour == .black ? .black : .white
    }
}

/// A frame as the develop page's canvas has it (trap 33: every surface that shows the frame shows the
/// canvas's frame). The owner, 2026-10-25, of the export page opened from Develop: "why in export, the
/// preview is the original image, not the already edited one on the canvas?" While a develop page is open
/// on a frame, its develop lives in the page's session (`OpenFrameSession.developed`) and reaches the
/// library only when the page is left (`OpenFrameSession.leave`'s `keep`); a surface drawn over the page
/// read the library's frame, which for a frame never developed before is its camera's preview. So a
/// frame with a page open on it is drawn with that page's develop and edit; any other as the library keeps it.
@MainActor
enum MacShownFrame {
    static func of(_ frame: LibraryFrame, model: AppServices) -> LibraryFrame {
        guard !frame.isComposite, let session = model.openSession(frame.id), let developed = session.developed else { return frame }
        var f = frame
        f.developed = developed
        // Edit's crop where it is on that develop: 冲洗's has not the film edge the edit has (`OpenFrameSession.canvasEdit`).
        f.edit = session.edit
        if session.laysCropElsewhere { f.edit = session.canvasEdit }
        return f
    }

    /// The shape the frame is drawn in: its develop's, which carries what the frame's own size does not —
    /// a film edge's canvas (`LibraryFrame.displaySize` is the cut picture's) — through Edit's crop; with no
    /// develop, the picture's.
    static func aspect(_ frame: LibraryFrame) -> CGFloat {
        guard !frame.isComposite, let d = frame.developed, d.size.width > 0, d.size.height > 0 else {
            return CGFloat(max(frame.displayAspect, 0.05))
        }
        let base = CGSize(width: d.size.width, height: d.size.height)
        let crop = FollowedCrops.shared.onDevelop(frame)
        let out = crop.isIdentity ? base : crop.onFinished(base).outputSize(for: base)
        return max(out.width / max(out.height, 1), 0.05)
    }
}

/// Over a frame that is waiting for its develop, or developing: the develop ring, and on a large picture
/// the word — so the picture under it is never taken for the developed one. Dimmed only while it develops
/// (2026-11-05): a paste onto 300 pictures queues 300, and a grid of dimmed tiles read as broken; waiting,
/// the empty ring alone says it.
struct MacDevelopVeil: View {
    let frame: LibraryFrame
    let ring: CGFloat
    var words = false
    var body: some View {
        if frame.develop.isBusy {
            let progress: Double? = { if case .developing(let p) = frame.develop { p } else { nil } }()
            let running = { if case .developing = frame.develop { true } else { false } }()
            ZStack {
                Color.black.opacity(running ? 0.5 : 0)
                VStack(spacing: MacMetric.pt(8)) {
                    // Undimmed, the ring has its own dark ground, so it shows on a sky or a white wall too.
                    ProgressRing(progress: progress, diameter: ring, lineWidth: ring < 24 ? 2 : 2.5)
                        .background { if !running { Circle().fill(Color.black.opacity(0.45)).frame(width: ring + MacMetric.pt(6), height: ring + MacMetric.pt(6)) } }
                    if words {
                        Text(running ? L("Developing") : L("Waiting to develop")).font(MacMetric.font(12, .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, running ? 0 : MacMetric.pt(6)).padding(.vertical, running ? 0 : MacMetric.pt(2))
                            .background { if !running { Capsule().fill(Color.black.opacity(0.45)) } }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// A frame showing a develop of an edit it no longer has: a paste whose develop was stopped, or the app
/// quit before it ran (a develop's state is not kept across a launch). Its tile is marked and its line
/// says so, and Develop Previews makes it again (`MacLibraryActions.developPreviews`). The stamp is a
/// hash of the whole wire, so it is worked out once per frame and kept while what it is made of holds.
@MainActor
enum MacPreviewStaleness {
    private struct Key: Equatable {
        var edit: FrameEdit
        var kept: String
        var longEdge: Int
        var cropIsFrame: Bool
        var engine: String
        var source: URL?
        var size: PixelSize
        /// Settings › Develop's body, which a film edge with no seed of its own is drawn with (`bodySeed`).
        var bodySeed: Int
    }
    private static var memo: [LibraryFrame.ID: (key: Key, stale: Bool)] = [:]

    static func outOfDate(_ f: LibraryFrame, model: AppServices) -> Bool {
        let d = model.darkroom
        let body = d.bodySeed()     // read every time: the view then follows a change of it
        guard !f.develop.isBusy, let kept = f.shownDevelop, d.makesPictures, model.openSession(f.id) == nil else { return false }
        // A pair's stamp is of its two frames as well: not kept (there are few, and its key would need both).
        if f.isComposite { return d.needsDevelop(f) }
        let key = Key(edit: f.edit, kept: kept.stamp, longEdge: f.previewDevelopLongEdge(f.edit), cropIsFrame: d.cropIsFrame(),
                      engine: d.identity, source: f.picture.fileURL, size: f.originalSize, bodySeed: body)
        if let m = memo[f.id], m.key == key { return m.stale }
        let stale = d.needsDevelop(f)
        memo[f.id] = (key, stale)
        return stale
    }
}

/// Five places, the rating's filled: Capture One's way of saying a rating, and of saying there is none.
struct MacRatingDots: View {
    let rating: Int
    var body: some View {
        HStack(spacing: MacMetric.pt(3)) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: i <= rating ? "star.fill" : "circle.fill")
                    .font(MacMetric.font(i <= rating ? 9 : 3))
                    .frame(width: MacMetric.pt(9))
                    .foregroundStyle(i <= rating ? Theme.secondaryText : Theme.faint)
            }
        }
        .accessibilityLabel(MacWords.rating(rating))
    }
}

/// A colour label: a small rounded square, so it is never read as a film's round dot (`StockDot`).
struct MacColorTag: View {
    let label: MacColorLabel?
    var body: some View {
        if let label, let colour = MacWords.color(label.rawValue) {
            // FilmLab 暗房 (design A): a short bar, never read as a film's dot.
            Capsule().fill(colour)
                .frame(width: MacMetric.pt(16), height: MacMetric.pt(4))
                .accessibilityLabel(MacWords.colorName(label.rawValue))
        }
    }
}
