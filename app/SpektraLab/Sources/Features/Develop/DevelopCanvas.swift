//  DevelopCanvas.swift — the develop page's picture: fitted, zoomed, dragged, compared.
//
//  The owner, 2026-10-04: "snap and zoom should be enabled, unlike the
//  current fixed canvas and scale", and a Compare "working the same way as
//  the desktop version". So this is the desktop's canvas, on a finger
//  (`Canvas/ViewportState.swift`, `Canvas/CompareOverlay.swift` in the
//  desktop app):
//
//  - **Fit** is home: the picture fitted in the area, centred. A pinch zooms
//    about the fingers, up to 100 % of the preview copy's pixels or 3×,
//    whichever is more; a drag pans once there is more picture than area.
//  - **One clamp** (the desktop's): along an axis where the picture is
//    smaller than the area it is centred; where it is larger, its edges stay
//    outside. A gesture may overshoot; when it lifts the picture settles back.
//  - **A double tap** goes between fit and 100 %, about the tap.
//  - **Compare** is the desktop's split: the original to the left of a line,
//    the develop to the right, the line anchored to the picture — drag the
//    picture and it goes with it, so the comparison stays on the same eye.
//    The grip, or the line itself, takes the drag; the rest of the picture
//    still pans.
//
//  The picture is decoded for the size it is shown at, in steps of two, and
//  never past the preview copy's own pixels (`ThumbnailStore` decodes at the
//  size asked, no larger).
//
//  **Past the preview, the original's own pixels** (2026-10-20: the owner, "the
//  RAW preview, when zoomed in can really show the original resolution"). 100 %
//  is now one of the original's pixels to one of the screen's, and the zoom
//  goes that far; past the preview's own pixels the frame's render at full size
//  is asked for (`FullView`, an export's at Full, through the scheduler) and the
//  part on screen is laid over the preview at the screen's pixels — read and
//  made only when the picture rests (`detailKey`), never during a gesture.
//
//  **With Edit's Light, Curve or Colour on the frame** (Layer 2, design/v5 §2)
//  the develop is drawn through the page's own pass (`Layer2Picture`, over the
//  session's `layer2`), at the same size, in the same place: zoom, pan, the
//  compare split and the original are this page's as before, and the
//  original is the frame before the film, unedited. A frame with no edit
//  draws exactly as it did.

import SwiftUI

struct DevelopCanvas: View {
    let frame: LibraryFrame
    let edit: FrameEdit
    /// The frame as decoded, before the film, over the whole picture.
    var showsOriginal = false
    /// The split: original left, develop right, with the line at `split`.
    var comparing = false
    @Binding var split: Double
    /// Where the canvas opens, as a multiple of fit (the snapshot harness).
    var initialZoom: CGFloat = 1
    /// The page's own develop, just landed: shown in place of the frame's kept one.
    var developed: DevelopedPicture? = nil
    /// The develop under way, 0…1: the bar on the picture's bottom edge. Nil hides it.
    var progress: Double? = nil
    /// A half-frame pair: its frames on the picture, the picked layer's white
    /// frame, and what a touch picks. Nil for a photograph.
    var piece: PieceMarks? = nil

    /// V5 momentary source preview. Legacy split fixtures remain unchanged.
    var allowsOriginalHold = false
    /// A library photo in the pager: told whether a swipe may turn the page
    /// now — fitted, and no pinch under way. The pager owns that swipe; this
    /// canvas then leaves a fitted drag alone and pans only once zoomed.
    var onPageable: ((Bool) -> Void)? = nil
    /// The zoom stops at one of the preview copy's pixels to one of the screen's, and goes no
    /// further: a canvas with no page's full render to show past it (the window's Export proof,
    /// `ExportProof`), which would only draw the preview larger than it was made. The double
    /// tap goes between fit and that; where the preview has no more pixels than the fit, the
    /// picture stays fitted.
    var stopsAtPreviewPixels = false
    /// The page's edit as saved, film edge and all (the page shows `edit`, which drops the edge in 冲洗): what the
    /// edge's transition between 冲洗 and 个性化 / 导出 measures the picture's box with (`FilmLabEdgeMorph`).
    var edgedEdit: FrameEdit? = nil
    var finishingComposition = false
    @State private var edgeFitting: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceEdgeMotion
    @State private var edgeKept: DevelopedPicture?
    private var edgeMorphing: Bool { edgeRun != nil }
    @State private var edgeMemo = FilmLabEdgeMemo()
    @State private var edgeRun: FilmLabEdgeRun?
    @State private var edgeFadeRun: FilmLabEdgeRun?
    @Environment(\.filmLabFlight) private var flight
    private var flightOwnsPicture: Bool {
        allowsOriginalHold && flight?.inward == true && flight?.hidesOrReveals(frame.id) == true
    }
    @GestureState private var holdingOriginal = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var sourceReady = false
    @State private var sourceLoading = true
    @State private var pairOriginal: UIImage?
    @State private var holdCancelled = false
    private var requestsOriginal: Bool {
        showsOriginal || (allowsOriginalHold && holdingOriginal && !holdCancelled && pinchBase == nil && dragBase == nil && scenePhase == .active)
    }
    private var displaysOriginal: Bool { requestsOriginal && (!allowsOriginalHold || sourceReady) }

    @Environment(AppServices.self) private var model
    @Environment(\.gamutProof) private var gamutProof
    @Environment(\.displayScale) private var displayScale
    /// The screen's pixels to one of this page's points. The window's: `displayScale`. **The Mac's
    /// (Catalyst, "scaled Catalyst mode") is 77 % of it**: UIKit draws a 1,330-point window at 2x
    /// (2,660 px) and the Mac shows it in 1,024 points at 2x (2,048 px) — measured 2026-10-23,
    /// `displayScale` 2.00, the window 1,024 Mac points wide. Read as 2, the canvas took itself
    /// for 1.3x the pixels it has: the full-size render was asked for at any zoom past fit even
    /// where the preview still had pixels to spare, its part on screen was made at 1.69x the
    /// pixels shown, and 100 % was 130 %. PAGES.md, render-parity.
    private var pixelsPerPoint: CGFloat {
        return UIDevice.current.userInterfaceIdiom == .pad ? displayScale * 0.77 : displayScale
    }

    @State private var zoom: CGFloat
    @State private var offset = CGSize.zero
    /// The zoom the picture is decoded for: steps of two, set when a gesture lifts.
    @State private var decodeZoom: CGFloat
    @Environment(\.filmLabChromeMoving) private var chromeMoving
    @State private var chromeRequest = FilmLabChromeHold<(area: CGSize, points: CGFloat)>()
    @State private var awaitingFoldPixels = false
    @State private var settledFold: (viewport: CGSize, drawing: CGSize)?
    @State private var pinchBase: (zoom: CGFloat, offset: CGSize)?
    /// The Mac scroll's travel dropped past the zoom band's stops (`CanvasZoom.heldTravel`).
    @State private var scrollOrigin: CGFloat?
    @GestureState private var pinchIsActive = false
    /// The offset when the drag took over, and the finger's travel at that
    /// moment: a finger left down after a pinch has travelled already.
    @State private var dragBase: (offset: CGSize, translation: CGSize)?
    private enum DragOwner { case page, picture }
    @State private var dragOwner: DragOwner?
    @GestureState private var dragIsActive = false

    init(frame: LibraryFrame, edit: FrameEdit, showsOriginal: Bool = false, comparing: Bool = false,
         split: Binding<Double>, initialZoom: CGFloat = 1, developed: DevelopedPicture? = nil, progress: Double? = nil,
         piece: PieceMarks? = nil, allowsOriginalHold: Bool = false, onPageable: ((Bool) -> Void)? = nil,
         stopsAtPreviewPixels: Bool = false, edgedEdit: FrameEdit? = nil, finishingComposition: Bool = false) {
        self.finishingComposition = finishingComposition
        self.edgedEdit = edgedEdit
        self.onPageable = onPageable
        self.stopsAtPreviewPixels = stopsAtPreviewPixels
        self.allowsOriginalHold = allowsOriginalHold
        self.piece = piece
        self.frame = frame
        self.edit = edit
        self.showsOriginal = showsOriginal
        self.comparing = comparing
        _split = split
        self.initialZoom = initialZoom
        self.developed = developed
        self.progress = progress
        _zoom = State(initialValue: initialZoom)
        _decodeZoom = State(initialValue: Self.decodeStep(initialZoom))
    }

    /// Something to compare the develop with: the demo frame's undeveloped
    /// scene, or — once the engine has developed a frame — the frame's own
    /// picture before the film.
    private var hasOriginal: Bool { frame.originalPicture != nil || developed != nil || frame.developed != nil }
    private var showsSplit: Bool { comparing && hasOriginal && (!allowsOriginalHold || sourceReady) }

    var body: some View {
        // The canvas in the space the person chose to judge it in (`CanvasGamut`, the "···" menu).
        canvas.environment(\.gamutProof, model.settings.canvasGamut)
            .transaction(value: edgeFitting) { transaction in
                // The shell can clear inherited animation. Finish on the transaction that moves the picture.
                guard let ticket = edgeFitting else { return }
                transaction.animation = FilmLabSpring.slide(reduce: false)
                transaction.addAnimationCompletion(criteria: .removed) {
                    if edgeFitting == ticket { edgeFitting = nil }
                }
            }
            .onChange(of: finishingComposition) { _, _ in fitChangedComposition() }
            .onChange(of: edgePlain) { _, plain in if !plain { edgeReset() } }
            .onChange(of: FilmLabEdgeInput(frame: frame.id, settings: edgedEdit?.filmEdge, target: edgeTarget), initial: true) { old, new in
                if old.frame != new.frame || old.settings != new.settings { edgeReset() }
                else { edgeTurn(from: old.target, to: new.target) }
            }
            .onChange(of: edgeNeeded, initial: true) { _, needed in edgeSettle(needed: needed) }
            .onChange(of: (developed ?? frame.shownDevelop)?.stamp) { _, _ in if edgeNeeded { edgeKept = developed ?? frame.shownDevelop } }
            .onChange(of: edgeLogLine, initial: true) { _, line in FilmLabEdgeLog.append(line) }
            // A render can land during the sleep. Restart at the same absolute deadline with the latest need.
            .task(id: FilmLabEdgeDeadline(run: edgeRun, needed: edgeRun != nil && edgeNeeded)) { @MainActor in
                guard let run = edgeRun else { return }
                do { try await Task.sleep(for: .seconds(max(0, run.end.timeIntervalSinceNow))) }
                catch { return }
                guard edgeRun == run else { return }
                if FilmLabEdgeLog.enabled {
                    FilmLabEdgeLog.append("morph-complete elapsed=\(Date().timeIntervalSince(run.start)) duration=\(run.duration) q=\(run.to)")
                }
                edgeRun = nil
                edgeSettle(needed: edgeNeeded)
            }
            .task(id: edgeFadeRun) { @MainActor in
                guard let run = edgeFadeRun else { return }
                do { try await Task.sleep(for: .seconds(max(0, run.end.timeIntervalSinceNow))) }
                catch { return }
                guard edgeFadeRun == run else { return }
                edgeFadeRun = nil
                edgeKept = nil
            }
    }

    private var canvas: some View {
        GeometryReader { geo in
            let area = geo.size
            let bareFit = fitSize(in: area)
            let points = max(bareFit.width, bareFit.height) * min(decodeZoom, decodeCap(fit: bareFit))
            let holding = chromeMoving || awaitingFoldPixels
            let demand = chromeRequest.proposal((area, points), holding: holding, valid: area.width > 0 && area.height > 0)
            let requestArea = demand.area, pointSize = demand.points
            // Keep the already fitted drawing and transform at handoff. Only its pixel demand changes.
            let drawingArea = settledFold.flatMap { $0.viewport == requestArea ? $0.drawing : nil } ?? requestArea
            let requestFit = drawingArea == area ? bareFit : fitSize(in: drawingArea)
            let requestSize = CGSize(width: requestFit.width * zoom, height: requestFit.height * zoom)
            // Zoom and detail use the inner picture. Preview decode demand uses the bare fit above.
            let exporting = finishingComposition && FilmLabFinish.shared.page == .export
            let border = exporting ? FilmLabFrameBorderSettings.shared.current : nil
            let credit = exporting && !displaysOriginal
                ? FilmLabCreditMarkSettings.shared.overlay(frame, edit: edit, recipe: FilmLabExportRecipe.now(model.settings, model.recipes),
                                                           platformPad: FilmLabExportRecipe.platformPadNow(), model: model)
                : nil
            let calm = exporting && (reduceEdgeMotion || FilmLabExportPreviewMotion.calmCheck)
            // The FilmLab mark on the paper widens the border's bottom edge as the file's is (`ExportFrameLayout.footer`).
            let footer = credit?.footer ?? 0
            let sheet = border.flatMap { border in
                border.enabled ? fitSize(in: area, aspect: CGFloat(border.aspect(around: Double(max(aspect, 0.0001)), footer: footer))) : nil
            } ?? bareFit
            let edges = border?.previewEdges(in: sheet, pictureAspect: Double(max(aspect, 0.0001)), footer: footer) ?? (inset: 0, footer: 0)
            let inset = edges.inset
            let fit = CGSize(width: sheet.width - 2 * inset, height: sheet.height - 2 * inset - edges.footer)
            let hundred = hundredZoom(fit: fit)
            let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
            let preparation = awaitingFoldPixels && !chromeMoving
                ? FoldPreparation(area: area, proxies: foldProxies(size: requestSize, points: points)) : nil
            let pan = holding ? clamped(offset, zoom: zoom, fit: fit, area: area) : offset
            let centre = CGPoint(x: area.width / 2 + pan.width, y: area.height / 2 + pan.height - edges.footer * zoom / 2)
            let shown = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2,
                               width: size.width, height: size.height)
            #if DEBUG
            // The page's canvas as drawn, for the transitions case's state-leak rows (`MacTransitionsCheck.leaks`).
            let _ = allowsOriginalHold ? (Self.probe = Probe(frame: frame.id, zoom: zoom, offset: offset, stamp: developed?.stamp, shown: shown)) : ()
            #endif
            ZStack {
                Theme.well
                printCropped(size: requestSize, pointSize: pointSize)
                    .frame(width: requestSize.width, height: requestSize.height)
                    .background {
                        if FilmLabChromeFoldProbe.enabled {
                            Color.clear.onChange(of: PictureLoading.maxPixel(points: pointSize, scale: displayScale), initial: true) { _, _ in
                                FilmLabChromeFoldProbe.request("canvasProxy")
                            }
                        }
                    }
                    .scaleEffect(x: size.width / max(1, requestSize.width), y: size.height / max(1, requestSize.height))
                    .frame(width: size.width, height: size.height)
                    .background {
                        ZStack {
                            if let border, !calm || border.enabled {
                                Rectangle()
                                    .fill(border.colour == .black ? Color.black : Color.white)
                                    .frame(width: sheet.width * zoom, height: sheet.height * zoom)
                                    .offset(y: edges.footer * zoom / 2)
                                    .opacity(border.enabled ? 1 : 0)
                                    .id(calm ? border : nil)
                                    .transition(.opacity)
                            }
                        }
                        .transaction(value: border) {
                            if calm { $0.animation = FilmLabExportPreviewMotion.crossfade }
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .background {
                        if (FilmLabSwitchStress.enabled || FilmLabChromeFoldProbe.enabled), allowsOriginalHold {
                            let made = developed ?? frame.shownDevelop
                            FilmLabStressMark(.picture, frame: frame.id,
                                              image: made?.picture ?? frame.picture,
                                              aspect: edit.printCrop.isIdentity ? made?.size.aspect : nil)
                        }
                    }
                    .overlay {
                        if edgeNeeded || !flightOwnsPicture {
                            edgeMorph(area: area).frame(width: area.width, height: area.height)
                                .scaleEffect(x: inset > 0 ? size.width / max(1, bareFit.width) : 1,
                                             y: inset > 0 ? size.height / max(1, bareFit.height) : 1)
                                .mask {
                                    Rectangle().frame(width: inset > 0 ? size.width : area.width,
                                                      height: inset > 0 ? size.height : area.height)
                                }
                        }
                        if developed == nil, frame.shownDevelop == nil,
                           FilmLabSourceStatus.shared.isOffline(frame.picture.fileURL) {
                            FilmLabOfflinePicture(frame: frame).allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        // 导出's FilmLab mark: the file's plate, where the file gets it (`FilmLabCreditMarkOverlay`).
                        if let credit {
                            FilmLabCreditMarkOverlay(input: credit)
                                .transition(.opacity)
                        }
                    }
                    .animation(calm ? FilmLabExportPreviewMotion.crossfade : FilmLabExportPreviewMotion.near, value: credit)
                    .onChange(of: edgeFadeRun, initial: true) { _, run in
                        if run != nil, flightOwnsPicture { edgeFadeRun = nil; edgeKept = nil }
                    }
                    .filmLabFlightTarget(frame: frame, edit: edit, developed: developed, original: displaysOriginal,
                                         standIn: edgeNeeded, enabled: allowsOriginalHold, canvas: geo.frame(in: .named(FilmLabMotionFlight.space)))
                    .position(centre)
            }
            .frame(width: area.width, height: area.height)
            .clipped()
            .background {
                if (FilmLabSwitchStress.enabled || FilmLabChromeFoldProbe.enabled), allowsOriginalHold {
                    FilmLabStressMark(.viewer, frame: frame.id, zoom: zoom, details: [
                        "edgeNeeded": edgeNeeded, "edgeMorphing": edgeMorphing, "edgeFading": edgeFadeRun != nil,
                        "edgeTarget": edgeTarget, "edgeVeil": edgeOpacity(at: .now), "offset": [offset.width, offset.height],
                        "stamp": (developed ?? frame.shownDevelop)?.stamp ?? "", "gesture": pinchBase != nil
                    ])
                }
            }
            .contentShape(Rectangle())
            // Mac: the wheel and the trackpad's two-finger scroll zoom about the pointer (Sources/Mac/MacScrollZoom.swift).
            .macScrollZoom { phase, dy, at in scrollZoom(phase, travel: dy, at: at, fit: fit, area: area, hundred: hundred) }
            .background {
                if MacShellPath.develop(model.router.path) != nil {
                    let free = MacShellPath.split(model.router.path).stacked.isEmpty && model.router.cover == nil
                        && model.router.sheets.isEmpty && model.router.inlineCrop == nil && !MacLibraryBrowser.shared.modal
                    MacShortcutButton(.fit, enabled: free) { changeZoom(to: 1, fit: fit, area: area, hundred: hundred) }
                    MacShortcutButton(.actualSize, enabled: free) { changeZoom(to: hundred, fit: fit, area: area, hundred: hundred) }
                    MacShortcutButton(.zoomIn, enabled: free) { changeZoom(to: zoom * 1.5, fit: fit, area: area, hundred: hundred) }
                    MacShortcutButton(.zoomOut, enabled: free) { changeZoom(to: zoom / 1.5, fit: fit, area: area, hundred: hundred) }
                }
            }
            .gesture(doubleTap(area: area, fit: fit, hundred: hundred))
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: MacDriver.zoomHundred)) { note in
                changeZoom(to: (note.object as? Bool) == true ? hundred : 1, fit: fit, area: area, hundred: hundred)
            }
            #endif
            #if DEBUG || targetEnvironment(macCatalyst)
            // The transitions case's pan (`MacTransitionsCheck.leaks`): the picture moved by this much, as a drag leaves it.
            // A Release check copy's perf tour moves it the same way (`pan`); nothing else posts this.
            .onReceive(NotificationCenter.default.publisher(for: Self.checkPan)) { note in
                #if !DEBUG
                guard FilmLabPerfTour.enabled else { return }
                #endif
                if let by = note.object as? CGSize {
                    offset = clamped(CGSize(width: offset.width + by.width, height: offset.height + by.height), zoom: zoom, fit: fit, area: area)
                }
            }
            #endif
            .simultaneousGesture(drag(area: area, fit: fit))
            .simultaneousGesture(pinch(area: area, fit: fit, hundred: hundred))
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.25, maximumDistance: 8)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($holdingOriginal) { value, holding, _ in
                        guard allowsOriginalHold, hasOriginal, !showsSplit else { return }
                        if case .second(true, let drag) = value {
                            holding = drag.map { abs($0.translation.width) < 8 && abs($0.translation.height) < 8 } ?? true
                        }
                    }
            )
            .overlay(alignment: .topLeading) {
                if displaysOriginal || (requestsOriginal && allowsOriginalHold) {
                    Text(displaysOriginal ? L("Original", as: "the picture") : (sourceLoading ? L("Loading original") : L("Original unavailable")))
                        .font(Theme.Font.ui(12, .medium)).padding(8)
                        // White on the dark capsule whatever the appearance (Light Mode, the Mac's and window's).
                        .foregroundStyle(Color.white)
                        .background(.black.opacity(0.7), in: Capsule()).padding(8)
                        .allowsHitTesting(false)
                }
            }
            // A half-frame pair: a touch on a frame of the piece picks it, a touch on
            // the film picks the film (the desktop's click on its canvas). At once, and
            // beside the double tap: a frame tapped twice is picked, then looked at closer.
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                // A click off the picked watermark puts its handles away; its row stays picked. (A click on a mark is
                // the stage's, which takes the pointer there.)
                if let session = model.openSession(frame.id), session.watermarkPick != nil, session.watermarkSelected,
                   WatermarkStageHit.hit(tap.location, session: session, shown: shown, store: model.watermarks) == nil {
                    session.watermarkSelected = false
                }
                guard let piece, !showsSplit, shown.width > 1, shown.height > 1 else { return }
                let n = CGPoint(x: (tap.location.x - shown.minX) / shown.width, y: (tap.location.y - shown.minY) / shown.height)
                piece.pick(piece.layer(at: n))
            })
            .overlay {
                if let piece, !showsSplit { PieceFrame(marks: piece, picture: shown).allowsHitTesting(false) }
            }
            // The neutral-grey eyedropper (`NeutralPick`): while one is out a click on the picture is its, and the
            // line under the picture says what to do, then what it found.
            .overlay {
                if let session = model.openSession(frame.id), session.neutralPick != nil, !showsSplit {
                    Color.clear.contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { tap in
                            guard shown.width > 1, shown.height > 1 else { return }
                            session.pickNeutral(at: CGPoint(x: (tap.location.x - shown.minX) / shown.width,
                                                            y: (tap.location.y - shown.minY) / shown.height))
                        })
                        // The pointer is the eyedropper over the picture (the owner, 2026-11-11), set again at
                        // every move since UIKit sets its own; the arrow back when it leaves or is put away.
                        .onContinuousHover { phase in
                            if case .active(let p) = phase, shown.contains(p) { MacCursor.eyedropper() } else { MacCursor.arrow() }
                        }
                        .onDisappear { MacCursor.arrow() }
                        .accessibilityIdentifier("neutral.canvas")
                }
            }
            // The mask tools over the picture (MASKS-SPEC §6; `MaskStage`): the overlay, the mask alone, a gradient's
            // handles, the brush's cursor and the pointer, through the view's one matrix to S. The page's canvas only, a
            // single photograph's, while the picture is the develop (not the original, not Compare's split).
            .overlay {
                if FeatureFlags.maskLayers, allowsOriginalHold, !showsSplit, !displaysOriginal,
                   let session = model.openSession(frame.id), session.neutralPick == nil, LayerRules.takesMasks(session.layerPiece),
                   let toS = maskViewMatrix {
                    MaskStage(session: session, frameID: frame.id, source: frame.originalSize, shown: shown, area: area, toS: toS)
                }
            }
            // A picked watermark's stage (PRD-8 on the Mac; `WatermarkCanvasStage`): its marks drawn live over the cut picture,
            // taking the pointer only over a mark and the picked mark's handles — the canvas keeps every other drag.
            .overlay {
                if allowsOriginalHold, !showsSplit, !displaysOriginal, let session = model.openSession(frame.id),
                   session.watermarkPick != nil, session.neutralPick == nil {
                    WatermarkCanvasStage(session: session, shown: shown,
                                         canvases: model.watermarkCanvases(frame, edit: edit, finished:
                                            DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: developed)))
                }
            }
            .overlay(alignment: .bottom) {
                if let session = model.openSession(frame.id), session.neutralPick != nil || session.neutralNote != nil {
                    Text(session.neutralPick != nil ? L("Click a neutral grey in the picture") : (session.neutralNote ?? ""))
                        .font(Theme.Font.ui(12, .medium)).padding(.horizontal, 10).padding(.vertical, 6)
                        .foregroundStyle(Color.white)
                        .background(.black.opacity(0.7), in: Capsule())
                        .padding(.bottom, 14)
                        .allowsHitTesting(false)
                        .task(id: session.neutralNote) {
                            // A result stays a few seconds; the instruction stays while the eyedropper is out.
                            guard session.neutralPick == nil, let note = session.neutralNote, note != L("Measuring the grey…") else { return }
                            try? await Task.sleep(for: .seconds(4))
                            if session.neutralNote == note { session.neutralNote = nil }
                        }
                }
            }
            .overlay {
                if showsSplit {
                    CompareLine(picture: shown, area: area, split: $split)
                }
            }
            // `picture()`: the develop bar is on the picture's bottom edge and
            // as wide as the picture — a 3:2 frame's, or an upright one's, not
            // the room's. Zoomed past the room, that is the room's own edge.
            .overlay(alignment: .topLeading) {
                let x0 = max(shown.minX, 0), x1 = min(shown.maxX, area.width)
                DevelopProgressBar(progress: progress)
                    .frame(width: max(x1 - x0, 0))
                    .offset(x: x0, y: min(shown.maxY, area.height) - 2)
                    .allowsHitTesting(false)
            }
            .transaction(value: border) {
                if exporting && !calm { $0.animation = FilmLabExportPreviewMotion.near }
            }
            // The area changed under the picture (the panel folded), or its
            // shape did (Original, a crop, a film edge on or off): what was
            // fitted stays fitted, what was zoomed stays inside.
            .onChange(of: chromeMoving, initial: true) { _, moving in
                if moving { awaitingFoldPixels = true }
            }
            .task(id: preparation) {
                guard let preparation else { return }
                await Task.yield()
                for proxy in preparation.proxies {
                    guard !Task.isCancelled else { return }
                    _ = await PictureLoading.picture(proxy.picture, maxPixel: proxy.pixels)
                }
                guard !Task.isCancelled else { return }
                if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.mark("pixelsReady") }
                settledFold = (area, drawingArea)
                offset = clamped(offset, zoom: zoom, fit: fit, area: area)
                awaitingFoldPixels = false
            }
            .onChange(of: area) { _, now in
                guard !chromeMoving else { return }
                let f = inset > 0 ? fit : fitSize(in: now)
                withAnimation(.easeOut(duration: 0.2)) { offset = clamped(offset, zoom: zoom, fit: f, area: now) }
            }
            #if DEBUG
            .background { GeometryReader { g in let _ = allowsOriginalHold ? (Self.probePlace = CheckPlace(g)) : (); Color.clear } }
            .onAppear {
                let long = CGFloat(frame.previewDevelopLongEdge(edit)), fitLong = max(fit.width, fit.height)
                NSLog("[canvas] fit %.0fx%.0f pt, %.2f px/pt (UIKit says %.2f): preview %.0f px, decoded at %.0f, the full render past %.2fx (read at UIKit's scale: %.2fx)",
                      fit.width, fit.height, pixelsPerPoint, displayScale, CGFloat(frame.previewSize.longEdge), long,
                      max(previewOverFit(fit: fit), 1) * 1.02, max(long / max(fitLong * displayScale * cropZoom, 1), 1) * 1.02)
            }
            #endif
            .onChange(of: fit) { _, now in
                guard !chromeMoving else { return }
                withAnimation(.easeOut(duration: 0.2)) { offset = clamped(offset, zoom: zoom, fit: now, area: area) }
            }
            .onChange(of: pinchIsActive) { _, active in
                // GestureState resets on cancellation too; onEnded does not.
                guard !active, pinchBase != nil else { return }
                pinchBase = nil
                dragBase = nil
                settle(fit: fit, area: area, hundred: hundred)
            }
            .onChange(of: zoom <= 1.001 && pinchBase == nil, initial: true) { _, fitted in
                onPageable?(fitted)
            }
            .onChange(of: dragIsActive) { _, active in
                guard !active, dragOwner != nil else { return }
                dragOwner = nil
                dragBase = nil
                settle(fit: fit, area: area, hundred: hundred)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase != .active else { return }
                dragOwner = nil
                pinchBase = nil
                dragBase = nil
                settle(fit: fit, area: area, hundred: hundred)
            }
            #if SPK_ENGINE
            // Past the preview's pixels: the render at full size, the part on screen of it.
            .task(id: DetailKey(zoom: zoom, offset: offset, area: requestArea, adjustments: edit.adjustments, layers: edit.layers, marks: detailMarks,
                                ready: fullView?.state == .ready, moving: holding || pinchBase != nil || dragBase != nil,
                                showsOriginal: displaysOriginal, border: inset > 0 ? border : nil)) {
                guard !holding, let fullView, pinchBase == nil, dragBase == nil else { return }
                guard !displaysOriginal, zoom > max(previewOverFit(fit: fit), 1) * 1.02 else { fullView.unwant(); return }
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
                fullView.want()
                if let ask = detailAsk(area: area, fit: fit) {
                    if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.request("detail") }
                    fullView.show(ask)
                }
            }
            .overlay(alignment: .topLeading) {
                if let words = fullSizeWords {
                    Text(words)
                        .font(Theme.Font.ui(12, .medium)).padding(8)
                        // White on the dark capsule whatever the appearance (Light Mode, the Mac's and window's).
                        .foregroundStyle(Color.white)
                        .background(.black.opacity(0.7), in: Capsule()).padding(8)
                        .allowsHitTesting(false)
                }
            }
            #endif
            .accessibilityAction(named: L("Zoom in")) {
                changeZoom(to: zoom * 2, fit: fit, area: area, hundred: hundred)
            }
            .accessibilityAction(named: L("Fit picture")) {
                changeZoom(to: 1, fit: fit, area: area, hundred: hundred)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(displaysOriginal ? L("The original, as decoded")
                            : (showsSplit ? L("Original and developed, split") : L("The developed picture")))
        .accessibilityValue(zoomText)
        .task(id: originalKey) {
            guard allowsOriginalHold else { return }
            sourceReady = false; sourceLoading = true
            if let pair = frame.pair {
                pairOriginal = nil
                let made = await PairOriginalPreview.make(pair: pair, frames: model.darkroom.held(by: pair),
                                     rects: piece?.rects, aspect: aspect)
                guard !Task.isCancelled else { return }
                pairOriginal = made; sourceReady = made != nil; sourceLoading = false
                #if DEBUG
                PairOriginalPreview.onCanvasReady?(frame.id, made)
                #endif
                return
            }
            let image = await PictureLoading.picture(frame.originalPicture ?? frame.picture, maxPixel: 1600)
            guard !Task.isCancelled else { return }
            sourceReady = image != nil; sourceLoading = false
        }
        .onChange(of: holdingOriginal) { _, active in if !active { holdCancelled = false } }
        .onChange(of: pinchBase != nil) { _, active in if active { holdCancelled = true } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { holdCancelled = true } }
    }

    // MARK: the picture

    /// The cut picture's normalised coordinates → S (RFC-052 §3's third row, `MaskFrame.view`): Edit's crop of the
    /// finished canvas as `cut` draws it, then the finished canvas → S (`AppServices.finishedToSource`). The zoom is the
    /// picture's rect itself (`shown`), so it is the identity here. Nil where the finished canvas has no map to S.
    private var maskViewMatrix: MaskMatrix? {
        var mapped = edit, printCrop = edit.printCrop
        #if DEBUG
        (mapped, printCrop) = MaskStageProbe.breaking(edit)      // `--masks-check-break`'s; nothing outside a check
        #endif
        guard let finished = model.finishedToSource(frame, edit: mapped) else { return nil }
        let base = DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: developed)
        return MaskFrame.view(finished: finished, printCrop: printCrop, finishedSize: base)
    }

    private var originalKey: String {
        if let pair = frame.pair {
            return frame.id.uuidString + PairOriginalPreview.key(pair: pair, frames: model.darkroom.held(by: pair),
                                                                 rects: piece?.rects, aspect: aspect)
        }
        return "\(frame.id)-\(frame.originalPicture ?? frame.picture)"
    }

    @ViewBuilder private func originalPicture(pointSize: CGFloat) -> some View {
        if frame.isPair, allowsOriginalHold, let pairOriginal {
            Image(uiImage: pairOriginal).resizable().scaledToFit()
        } else {
            DevelopedFrameView(frame: frame, edit: edit, pointSize: pointSize, showsOriginal: true,
                               developed: developed, originalInGate: allowsOriginalHold || showsSplit, cropsPrint: false)
        }
    }

    /// Edit's crop of the finished picture (2026-10-20), laid over everything
    /// the canvas draws — the develop, Edit's live layer on it, the original
    /// in its gate and Compare's split — so they are cut alike. Nothing is
    /// rendered for it: the whole picture is drawn larger, through the cut.
    @ViewBuilder private func printCropped(size: CGSize, pointSize: CGFloat) -> some View {
        if showsSplit {
            // Each half cut alike, then split on the cut picture's own width.
            ZStack {
                cut(size: size, pointSize: pointSize) { developedPicture(pointSize: $0) }
                cut(size: size, pointSize: pointSize) { originalPicture(pointSize: $0) }
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: max(0, size.width * CGFloat(split)))
                    }
            }
        } else if displaysOriginal {
            cut(size: size, pointSize: pointSize) { originalPicture(pointSize: $0) }
        } else {
            cut(size: size, pointSize: pointSize) { developedPicture(pointSize: $0) }
        }
    }

    /// One of the canvas's pictures through Edit's crop, where it has one.
    @ViewBuilder private func cut<V: View>(size: CGSize, pointSize: CGFloat,
                                           @ViewBuilder _ content: @escaping (CGFloat) -> V) -> some View {
        if frame.isPair || edit.printCrop.isIdentity || (!allowsOriginalHold && showsOriginal && !showsSplit) {
            content(pointSize)
        } else {
            let base = DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: developed)
            GeometryPicture(geometry: edit.printCrop.onFinished(base), imageSize: base) { points in
                // The decode keeps the canvas's own ratio of pixels to points.
                content(points * pointSize / max(size.width, size.height, 1))
            }
        }
    }

    private struct FoldPreparation: Equatable {
        var area: CGSize
        var proxies: [FoldProxy]
    }

    private struct FoldProxy: Equatable {
        let picture: PictureRef
        let pixels: Int
    }

    /// Warm the same cache entries the drawing will request. ImageIO runs on ThumbnailStore's
    /// workers; FramePicture, Layer 2 and the detail view keep their current images until ready.
    private func foldProxies(size: CGSize, points: CGFloat) -> [FoldProxy] {
        var edge = points
        if !frame.isPair, !edit.printCrop.isIdentity, allowsOriginalHold || !showsOriginal || showsSplit {
            let base = DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: developed)
            let cut = edit.printCrop.onFinished(base)
            let out = cut.outputSize(for: base)
            let scale = min(size.width / max(out.width, 1), size.height / max(out.height, 1))
            edge = cut.isIdentity ? 0 : max(base.width, base.height) * scale * points / max(size.width, size.height, 1)
        }
        var proxies: [FoldProxy] = []
        func append(_ picture: PictureRef, crop: Geometry = .default) {
            let zoom = min(4, 1 / max(0.1, min(crop.crop.width, crop.crop.height)))
            if let pixels = PictureLoading.maxPixel(points: edge, scale: displayScale, zoom: zoom) {
                let proxy = FoldProxy(picture: picture, pixels: pixels)
                if !proxies.contains(proxy) { proxies.append(proxy) }
            }
        }
        if !displaysOriginal || showsSplit {
            if let made = developed ?? frame.shownDevelop {
                append(developed == nil ? Layer2Copies.shared.served(frame) ?? made.picture : made.picture)
            } else {
                append(frame.picture, crop: model.filmEdge(for: frame, edit: edit)?.framing ?? edit.geometry)
            }
        }
        if (displaysOriginal || showsSplit), !(frame.isPair && allowsOriginalHold && pairOriginal != nil) {
            append(frame.originalPicture ?? frame.picture, crop: edit.pictureGeometry(source: frame.originalSize))
        }
        return proxies
    }

    /// The develop, and over it, where the frame carries Edit's layer, the
    /// develop with the layer on it — the page's pass, at the size drawn.
    @ViewBuilder private func developedPicture(pointSize: CGFloat) -> some View {
        let base = DevelopedFrameView(frame: frame, edit: edit, pointSize: pointSize, developed: developed, cropsPrint: false)
        Group {
            if edit.finishedActs(isComposite: frame.isComposite), let live = model.openSession(frame.id)?.layer2, live.picture != nil {
                Layer2Picture(live: live, pointSize: pointSize) { base }
                    .background {
                        if FilmLabChromeFoldProbe.enabled {
                            Color.clear.onChange(of: PictureLoading.maxPixel(points: pointSize, scale: displayScale), initial: true) { _, _ in
                                FilmLabChromeFoldProbe.request("layer2Display")
                            }
                        }
                    }
            } else {
                base
            }
        }
        #if SPK_ENGINE
        .overlay {
            // The part on screen of the render at full size, where it is of the edit as it stands — in HDR where
            // the frame's look is, and then never shown before its HDR is made (`HDRPlacedImage`).
            if let d = fullView?.detail, d.adjustments == edit.adjustments, d.layers?.key == detailLayers?.key, d.marks == detailMarks,
               zoom > 1.01, model.openSession(frame.id)?.cleanUnderGesture != true,
               // FilmLab: the full render is of the saved edit; not over a page that hides its film edge, its date back or
               // its watermarks (a 底片 mark is in the render itself).
               edit.filmEdge.active == frame.edit.filmEdge.active, edit.dateBack.active == frame.edit.dateBack.active,
               edit.watermarks.isEmpty == frame.edit.watermarks.isEmpty {
                // (Not under a gesture on a 底片 mark: the full render carries the mark at its old place.)
                HDRPlacedImage(image: GamutProof.shared.proofed(d.image, gamutProof), rect: d.rect)
                    .allowsHitTesting(false)
            }
        }
        #endif
        // The frame's Enable HDR, on every picture of the develop drawn here (`HDRImage`): its
        // session's curve, as the engine said it with the develop (`OpenFrameSession.hdr`). The original is never HDR.
        .environment(\.hdrLook, HDRLook.of(edit, model.openSession(frame.id)?.hdr))
        #if DEBUG && SPK_ENGINE
        .environment(\.pageCanvas, allowsOriginalHold)
        #endif
    }

    #if SPK_ENGINE
    /// The page's full render, where a page holds this frame (`OpenFrameSession.fullView`).
    private var fullView: FullView? { allowsOriginalHold || onPageable != nil ? model.openSession(frame.id)?.fullView : nil }

    /// What the full render's detail is made again for, once the picture rests.
    private struct DetailKey: Equatable {
        var zoom: CGFloat
        var offset: CGSize
        var area: CGSize
        var adjustments: Adjustments
        var layers: LocalLayers?
        var marks: WatermarkComposite.Laid?
        var ready: Bool
        var moving: Bool
        var showsOriginal: Bool
        var border: ExportRecipe.FrameBorder?
    }

    /// The label over the picture while the zoom waits on the full render.
    private var fullSizeWords: String? {
        guard let fullView, !displaysOriginal, zoom > 1.01 else { return nil }
        switch fullView.state {
        case .rendering(let f):
            let done = "\(Int((f * 100).rounded()))%"
            return L("Developing full size · \(done)")
        case .waiting(let why): return L(shown: why)
        case .failed: return L("Full size unavailable")
        case .ready: return fullView.detail == nil ? nil : L("Full size")
        case .off: return nil
        }
    }

    /// The part of the finished picture on screen, and the screen's pixels it
    /// covers: normalised, top-left origin, through Edit's crop where there is one.
    private func detailAsk(area: CGSize, fit: CGSize) -> FullView.Ask? {
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        let shown = CGRect(x: area.width / 2 + offset.width - size.width / 2, y: area.height / 2 + offset.height - size.height / 2,
                           width: size.width, height: size.height)
        let visible = shown.intersection(CGRect(origin: .zero, size: area))
        guard !visible.isNull, visible.width >= 1, visible.height >= 1, shown.width > 0, shown.height > 0 else { return nil }
        // On the picture as shown: Edit's crop's cut, or the finished picture itself.
        let n = CGRect(x: (visible.minX - shown.minX) / shown.width, y: (visible.minY - shown.minY) / shown.height,
                       width: visible.width / shown.width, height: visible.height / shown.height)
        var rect = n
        var perUnit = CGSize(width: shown.width * pixelsPerPoint, height: shown.height * pixelsPerPoint)
        if !frame.isPair, !edit.printCrop.isIdentity {
            let base = DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: developed)
            let g = edit.printCrop.onFinished(base)
            let out = g.outputSize(for: base), t = g.outputToSourceTransform(imageSize: base)
            let corners = [CGPoint(x: n.minX, y: n.minY), CGPoint(x: n.maxX, y: n.minY), CGPoint(x: n.minX, y: n.maxY), CGPoint(x: n.maxX, y: n.maxY)]
                .map { CGPoint(x: $0.x * out.width, y: $0.y * out.height).applying(t) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            rect = CGRect(x: xs.min()! / base.width, y: ys.min()! / base.height,
                          width: (xs.max()! - xs.min()!) / base.width, height: (ys.max()! - ys.min()!) / base.height)
            perUnit = CGSize(width: perUnit.width * base.width / max(out.width, 1), height: perUnit.height * base.height / max(out.height, 1))
        }
        rect = rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
        let pixels = PixelSize(width: max(1, Int((rect.width * perUnit.width).rounded(.up))),
                               height: max(1, Int((rect.height * perUnit.height).rounded(.up))))
        return FullView.Ask(rect: rect, pixels: pixels, adjustments: edit.adjustments, layers: detailLayers, marks: detailMarks)
    }

    /// The edit's 成片 layers as the zoom's pass takes them (`AppServices.finishedLayers`, memoised there).
    private var detailLayers: FinishedLayers? { edit.editPassActs ? model.finishedLayers(frame, edit: edit) : nil }

    /// The photograph's 成片 watermarks as the zoom's part draws them: none while the canvas draws them itself (a
    /// watermark's row picked, `OpenFrameSession.watermarkOverlayLive`).
    private var detailMarks: WatermarkComposite.Laid? {
        model.openSession(frame.id)?.watermarkOverlayLive == true ? nil : WatermarkComposite.Laid(edit, isComposite: frame.isComposite)
    }
    #endif

    /// The picture's shape: the film's canvas when it wears a film, else the
    /// picture's cut. Comparing shows the develop's shape.
    private var aspect: CGFloat {
        // While the edge's transition runs or a kept bitmap stands in, the canvas is laid out for the look it is going
        // to, so the new render lands where the stand-in already is.
        if edgePlain && (edgeMorphing || edgeNeeded), let look = edgeLook {
            return edgeTarget >= 0.5 ? look.bareAspect : look.edgedAspect
        }
        return CGFloat(DevelopedFrameView.shownAspect(frame: frame, edit: edit, model: model,
                                               showsOriginal: !allowsOriginalHold && showsOriginal && !showsSplit, developed: developed))
    }

    private func fitSize(in whole: CGSize, aspect sheetAspect: CGFloat? = nil) -> CGSize {
        // Mac (the owner, 2026-10-27): an even small inset round the picture at the fit — the library
        // viewer's 12 Mac points (its `pt(12)` on a Mac-point page), in this page's scene points.
        let inset = (12 * 10 / 9 / InterfaceScale.padTarget).rounded()
        let area = CGSize(width: max(whole.width - inset * 2, 1), height: max(whole.height - inset * 2, 1))
        if let sheetAspect {
            let width = min(area.width, area.height * sheetAspect)
            return CGSize(width: width, height: width / sheetAspect)
        }
        let a = max(aspect, 0.0001)
        return area.width / max(area.height, 1) > a
            ? CGSize(width: (area.height * a).rounded(), height: area.height)
            : CGSize(width: area.width, height: (area.width / a).rounded())
    }

    /// How much more of the source a cut needs decoded than a whole frame:
    /// a quarter of the frame shown at the fit needs the source at twice the
    /// size (`CroppedPicture.maxPixel` multiplies by the same).
    private var cropZoom: CGFloat {
        let g = edit.geometry
        return min(1 / max(min(g.crop.width, g.crop.height), 0.1), 4)
    }

    /// The preview copy's pixels over the fit's, for the cut shown: the zoom
    /// at which one of its pixels is one of the screen's.
    private func previewOverFit(fit: CGSize) -> CGFloat {
        // The develop's decode: a cropped frame's is larger than its preview (`previewDevelopLongEdge`).
        let px = CGFloat(frame.previewDevelopLongEdge(edit))
        let fitPx = max(fit.width, fit.height) * max(pixelsPerPoint, 1)
        return px / max(fitPx * cropZoom, 1)
    }

    /// 100 %: one of the original's pixels per pixel of the screen, where the
    /// page can show them (`FullView`: an export's size at Full, so never past
    /// this device's cap); else one of the preview copy's. Never under 1.5×,
    /// so the double tap always goes somewhere.
    private func hundredZoom(fit: CGSize) -> CGFloat {
        if stopsAtPreviewPixels { return max(1, previewOverFit(fit: fit)) }
        return max(1.5, previewOverFit(fit: fit) * fullOverPreview)
    }

    /// How many of the original's pixels — as an export at Full has them —
    /// there are to one of the preview copy's: 1 where the page shows the preview only.
    private var fullOverPreview: CGFloat {
        #if SPK_ENGINE
        guard fullView != nil, FullView.hasMore(frame), frame.previewSize.longEdge > 0 else { return 1 }
        let own = CGFloat(frame.originalSize.longEdge) / CGFloat(max(frame.previewDevelopLongEdge(edit), 1))
        let cap = min(1, (DevicePolicy.current.developCapMegapixels / max(frame.originalSize.megapixels, 0.01)).squareRoot())
        return max(1, own * CGFloat(cap))
        #else
        return 1
        #endif
    }

    /// The decode never goes past the preview copy's own pixels, whatever
    /// the zoom (RAM first: a 48 MP original is not decoded whole to zoom
    /// into it). Past that the picture is drawn larger than it was decoded.
    private func decodeCap(fit: CGSize) -> CGFloat { max(0.5, previewOverFit(fit: fit)) }

    private func maxZoom(hundred: CGFloat) -> CGFloat { stopsAtPreviewPixels ? hundred : max(3, hundred) }

    /// Decoded in steps of two, so a pinch does not ask for a decode at every size.
    private static func decodeStep(_ z: CGFloat) -> CGFloat {
        z <= 1 ? 1 : pow(2, ceil(log2(z)))
    }

    private var zoomText: String {
        abs(zoom - 1) < 0.01 ? L("Fitted") : L("Zoomed \(Int((zoom * 100).rounded())) percent of fit")
    }

    // MARK: the clamp

    /// The one clamp: centred where the picture is smaller than the area,
    /// edges outside where it is larger.
    private func clamped(_ o: CGSize, zoom z: CGFloat, fit: CGSize, area: CGSize) -> CGSize {
        let w = fit.width * z, h = fit.height * z
        var o = o
        o.width = w <= area.width + 0.5 ? 0 : o.width.clamped(to: -(w - area.width) / 2 ... (w - area.width) / 2)
        o.height = h <= area.height + 0.5 ? 0 : o.height.clamped(to: -(h - area.height) / 2 ... (h - area.height) / 2)
        return o
    }

    /// The offset that keeps the picture point under `anchor` where it is
    /// when the zoom goes from `from` to `to`.
    private func offsetKeeping(_ anchor: CGPoint, from: (zoom: CGFloat, offset: CGSize), to z: CGFloat,
                               area: CGSize) -> CGSize {
        let c = CGPoint(x: area.width / 2, y: area.height / 2)
        let k = z / max(from.zoom, 0.0001)
        return CGSize(width: anchor.x - c.x - (anchor.x - c.x - from.offset.width) * k,
                      height: anchor.y - c.y - (anchor.y - c.y - from.offset.height) * k)
    }

    /// A gesture lifted: back inside the bounds, and the decode for this size.
    private func settle(fit: CGSize, area: CGSize, hundred: CGFloat, about anchor: CGPoint? = nil) {
        let top = maxZoom(hundred: hundred)
        var z = zoom, o = offset
        // A pinch let go a hair past fit looks fitted, and would keep the
        // pager's swipe from turning the page: it is fit.
        if z < 1.05 { z = 1; o = .zero }
        if z > top {
            if let anchor { o = offsetKeeping(anchor, from: (zoom, offset), to: top, area: area) }
            z = top
        }
        o = clamped(o, zoom: z, fit: fit, area: area)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            zoom = z
            offset = o
        }
        decodeZoom = min(Self.decodeStep(z), top)
    }

    // MARK: gestures

    private func pinch(area: CGSize, fit: CGSize, hundred: CGFloat) -> some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .updating($pinchIsActive) { _, active, _ in active = true }
            .onChanged { v in
                if pinchBase == nil {
                    if dragOwner != nil { dragOwner = .picture }
                    pinchBase = (zoom, offset)
                    dragBase = nil
                }
                guard let base = pinchBase else { return }
                let z = CanvasZoom.scale(base: base.zoom, magnification: v.magnification, limit: maxZoom(hundred: hundred))
                let anchor = CGPoint(x: v.startAnchor.x * area.width, y: v.startAnchor.y * area.height)
                zoom = z
                offset = offsetKeeping(anchor, from: base, to: z, area: area)
            }
            .onEnded { v in
                pinchBase = nil
                let anchor = CGPoint(x: v.startAnchor.x * area.width, y: v.startAnchor.y * area.height)
                settle(fit: fit, area: area, hundred: hundred, about: anchor)
            }
    }

    /// A drag pans once there is more picture than area; fitted, it is left
    /// to the pager (or, with no pager, simply ignored: nothing else lives on
    /// the picture).
    private func drag(area: CGSize, fit: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($dragIsActive) { _, active, _ in active = true }
            .onChanged { v in
                if dragOwner == nil {
                    dragOwner = pinchBase != nil ? .picture
                        : (zoom <= 1.001 && onPageable != nil ? .page : .picture)
                }
                guard pinchBase == nil else {
                    dragOwner = .picture
                    return
                }
                guard dragOwner == .picture, zoom > 1.001 else { return }
                if dragBase == nil { dragBase = (offset, v.translation) }
                guard let base = dragBase else { return }
                let free = CGSize(width: base.offset.width + v.translation.width - base.translation.width,
                                  height: base.offset.height + v.translation.height - base.translation.height)
                let held = clamped(free, zoom: zoom, fit: fit, area: area)
                // Past an edge the picture follows at a third: the rubber band.
                offset = CGSize(width: held.width + (free.width - held.width) * 0.3,
                                height: held.height + (free.height - held.height) * 0.3)
            }
            .onEnded { v in
                dragOwner = nil
                guard dragBase != nil else { return }
                dragBase = nil
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    offset = clamped(offset, zoom: zoom, fit: fit, area: area)
                }
            }
    }

    /// Fit ↔ 100 %, about the tap (the desktop's double click, `Z`).
    private func doubleTap(area: CGSize, fit: CGSize, hundred: CGFloat) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { v in
                changeZoom(to: zoom > 1.01 ? 1 : hundred, about: v.location,
                           fit: fit, area: area, hundred: hundred)
            }
    }

    /// Mac: a scroll zooms as a pinch does — about the pointer, held as the pinch's base so the
    /// full render waits for it to rest, and settled when it ends. 100 pt of travel is ×1.8.
    private func scrollZoom(_ phase: MacScrollZoom.Phase, travel: CGFloat, at anchor: CGPoint,
                            fit: CGSize, area: CGSize, hundred: CGFloat) {
        if phase == .began {
            pinchBase = (zoom, offset); dragBase = nil; scrollOrigin = 0
        }
        // Only began opens a wheel sequence. Crossing compositions clears its origin, so old changed/ended
        // callbacks (including the monitor's accumulated momentum) cannot re-establish the old zoom base.
        guard let origin = scrollOrigin else { return }
        switch phase {
        case .began, .changed:
            guard let base = pinchBase else { return }
            let top = maxZoom(hundred: hundred)
            // The travel spun past the band's stops is not kept: a turn back answers at once.
            let held = CanvasZoom.heldTravel(travel, origin: origin, base: base.zoom, limit: top)
            scrollOrigin = held.origin
            let z = CanvasZoom.scale(base: base.zoom, magnification: exp(held.travel * 0.006), limit: top)
            zoom = z
            offset = offsetKeeping(anchor, from: base, to: z, area: area)
        case .ended:
            scrollOrigin = nil
            pinchBase = nil
            settle(fit: fit, area: area, hundred: hundred, about: anchor)
        }
        #if DEBUG
        if MacScrollZoom.logs { NSLog("macscroll canvas zoom %.3f", zoom) }
        #endif
    }

    /// Double tap and accessibility actions share the same bounded viewport.
    private func changeZoom(to requested: CGFloat, about anchor: CGPoint? = nil,
                            fit: CGSize, area: CGSize, hundred: CGFloat) {
        if dragOwner != nil { dragOwner = .picture }
        let top = maxZoom(hundred: hundred), z = min(max(requested, 1), top)
        let point = anchor ?? CGPoint(x: area.width / 2, y: area.height / 2)
        let o = z == 1 ? CGSize.zero
            : clamped(offsetKeeping(point, from: (zoom, offset), to: z, area: area), zoom: z, fit: fit, area: area)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { zoom = z; offset = o }
        decodeZoom = min(Self.decodeStep(z), top)
    }
}

#if DEBUG
extension DevelopCanvas {
    /// The page's canvas as last drawn: its frame, zoom, pan and the develop it was handed (`MacTransitionsCheck.leaks`).
    /// `shown`: the picture's rectangle in the canvas (`MacEdgeCropCheck` finds it in the window).
    struct Probe { var frame: UUID; var zoom: CGFloat; var offset: CGSize; var stamp: String?; var shown: CGRect }
    @MainActor static var probe: Probe?
    /// Where the canvas is in the window.
    @MainActor static var probePlace = CheckPlace()
}
/// A view's place in the window, for a check that cuts what it draws out of the window: the interface's own scale
/// (`InterfaceScale`) is between the two, so a view's points are not the window's.
struct CheckPlace {
    var frame = CGRect.zero, size = CGSize.zero
    init() {}
    init(_ g: GeometryProxy) { frame = g.frame(in: .global); size = g.size }
    func window(_ r: CGRect) -> CGRect {
        let kx = frame.width / max(size.width, 1), ky = frame.height / max(size.height, 1)
        return CGRect(x: frame.minX + r.minX * kx, y: frame.minY + r.minY * ky, width: r.width * kx, height: r.height * ky)
    }
}
#endif
extension DevelopCanvas {
    /// A check's move of the picture (`MacTransitionsCheck.leaks`, the perf tour's `pan`).
    static let checkPan = Notification.Name("spk.check.pan")
}

/// A half-frame pair on the develop page's picture: where each of its frames
/// is, which layer is picked, and what a touch picks (design/pair v2).
struct PieceMarks {
    /// Each frame's rectangle on the picture shown, normalised with a top-left
    /// origin: the piece's holes, or on its strip the engine's gates
    /// (`OpenFrameSession.frameRects`). Nil while a strip's gates are not known.
    var rects: [HalfFramePair.Side: CGRect]?
    var picked: HalfFramePair.Layer
    var pick: (HalfFramePair.Layer) -> Void

    /// What is under a point of the picture, normalised: a frame's hole, or
    /// the film — between the frames, round them, and everywhere off the picture.
    func layer(at n: CGPoint) -> HalfFramePair.Layer {
        rects?.first { $0.value.contains(n) }.map { HalfFramePair.Layer($0.key) } ?? .film
    }
}

/// The picked layer's white frame: on the frame's own edge, or — for the film
/// — round the whole piece, inside its edge, since the piece runs to the
/// page's own edges. Selection is the white frame, never the accent.
private struct PieceFrame: View {
    let marks: PieceMarks
    /// Where the picture is, in the area.
    let picture: CGRect

    var body: some View {
        let r: CGRect? = {
            guard let side = marks.picked.side else { return picture.insetBy(dx: 1, dy: 1) }
            guard let n = marks.rects?[side] else { return nil }
            return CGRect(x: picture.minX + n.minX * picture.width, y: picture.minY + n.minY * picture.height,
                          width: n.width * picture.width, height: n.height * picture.height)
        }()
        if let r {
            Rectangle().stroke(Theme.selectionFrame, lineWidth: 2)
                .frame(width: max(r.width, 0), height: max(r.height, 0))
                .position(x: r.midX, y: r.midY)
        }
    }
}

/// The split's line, grip and labels, drawn in the area's own points so they
/// stay one point and 30 pt at any zoom (the desktop's `CompareOverlay`).
/// The line and the grip take the drag; the rest of the picture still pans.
private struct CompareLine: View {
    /// Where the picture is, in the area.
    let picture: CGRect
    let area: CGSize
    @Binding var split: Double

    private static let grip: CGFloat = 15

    var body: some View {
        let x = picture.minX + CGFloat(split) * picture.width
        let y0 = max(0, min(picture.minY, area.height))
        let y1 = max(0, min(picture.maxY, area.height))
        let midY = (y0 + y1) / 2
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: CGPoint(x: x, y: y0))
                p.addLine(to: CGPoint(x: x, y: y1))
            }
            .stroke(Theme.selectionFrame, lineWidth: 1)
            .shadow(color: .black.opacity(0.6), radius: 1)
            grip.position(x: x, y: midY)
            let left = max(picture.minX, 0) + 34
            let right = min(picture.maxX, area.width) - 34
            let labelY = y0 + 16
            if x - left > 24 { label(L("Before")).position(x: left, y: labelY) }
            if right - x > 24 { label(L("After")).position(x: right, y: labelY) }
        }
        .frame(width: area.width, height: area.height)
        // Only a band about the line takes the finger: 48 pt wide, the
        // picture's height on screen.
        .contentShape(Path(CGRect(x: x - 24, y: y0, width: 48, height: max(y1 - y0, 1))))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard picture.width > 1 else { return }
                    split = Double((g.location.x - picture.minX) / picture.width).clamped(to: 0...1)
                }
        )
        .accessibilityElement()
        .accessibilityLabel(L("Compare split"))
        .accessibilityValue(L("\(Int((split * 100).rounded())) percent"))
        .accessibilityAdjustableAction { d in
            split = (split + (d == .increment ? 0.05 : -0.05)).clamped(to: 0...1)
        }
    }

    private var grip: some View {
        ZStack {
            Circle().fill(Theme.card.opacity(0.55))
            Circle().strokeBorder(Theme.selectionFrame, lineWidth: 1)
            HStack(spacing: 3) {
                Triangle(left: true).fill(Theme.selectionFrame).frame(width: 5, height: 7)
                Triangle(left: false).fill(Theme.selectionFrame).frame(width: 5, height: 7)
            }
        }
        .frame(width: Self.grip * 2, height: Self.grip * 2)
        .shadow(color: .black.opacity(0.5), radius: 2)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(Theme.Font.ui(11, .medium))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.card.opacity(0.8), in: Capsule())
            .fixedSize()
    }

    /// The grip's two small pointers, the desktop's `arrowtriangle` glyphs.
    private struct Triangle: Shape {
        let left: Bool
        func path(in r: CGRect) -> Path {
            var p = Path()
            if left {
                p.move(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY))
                p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            } else {
                p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            }
            p.closeSubpath()
            return p
        }
    }
}

/// The small pill with a chevron that folds the panel under the picture away
/// and brings it back (the desktop's `CollapseTab`, on the status band).
struct CollapseHandle: View {
    let collapsed: Bool
    /// How tall the handle's own ground is: the band it sits on, so that a
    /// finger on the picture above or on the Latitude card below is theirs.
    var height: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // `fold_pill`: the chevron at the glyph's own size, 8 wide and 1.5 pt.
            Icon(.chevronDown, size: 22, color: Theme.text)
                .rotationEffect(.degrees(collapsed ? 180 : 0))
                .frame(width: 36, height: 18)
                .background(Capsule().fill(Theme.card))
                .frame(width: 44, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(collapsed ? L("Show the controls") : L("Fold the controls away"))
    }
}

// MARK: - the film edge between 冲洗 and 个性化 / 导出 (FilmLab round 6, the owner's items 5 and 21)
//
// "片边会直接消失" and "照片会卡一下然后变成一整张": the edge is 个性化's and 导出's only, and the canvas swapped it in a
// frame, then held the edged develop until the bare one was made. Now the picture grows from its box inside the edge to
// its whole place while the edge fades (about 0.35 s), and the reverse. Nothing is developed for it: the kept bitmap is
// drawn where the new one will land (its picture box, from the same maps the 图库 flight lands with), and when the new
// develop is there the stand-in fades off it. Under Reduce Motion the two looks cross-fade in place.

/// The edged picture's box, once per edit (the maps are not free, and the body runs on every zoom step).
@MainActor final class FilmLabEdgeMemo {
    struct Look: Equatable {
        /// The edged canvas's shape, and the bare picture's.
        let edgedAspect: CGFloat
        let bareAspect: CGFloat
        /// The picture's box on the edged canvas, in its unit square (y down).
        let box: CGRect
        /// Bare viewport → edged bitmap, including the film's scan registration tilt (the flight's landing map).
        let landing: MaskMatrix
        /// The actual gate → edged bitmap. A bare crop can include source pixels outside this gate; those pixels
        /// are unavailable in the kept bitmap, and its rebate must not pretend to be the missing photograph.
        let gate: MaskMatrix
    }
    private var key: (LibraryFrame.ID, FrameEdit)?
    private var look: Look?
    private(set) var reason = "unmeasured"

    func look(frame: LibraryFrame, edited full: FrameEdit, model: AppServices) -> Look? {
        if let key, key.0 == frame.id, key.1 == full { return look }
        key = (frame.id, full)
        look = Self.make(frame: frame, full: full, model: model, reason: &reason)
        return look
    }

    private static func make(frame: LibraryFrame, full: FrameEdit, model: AppServices, reason: inout String) -> Look? {
        reason = "ineligible-edit"
        guard full.filmEdge.effective, !frame.isPair, !frame.isComposite, full.printCrop.isIdentity else { return nil }
        reason = "missing-edged-map"
        guard let from = model.finishedToSource(frame, edit: full) else { return nil }
        var bare = full
        bare.filmEdge.active = false; bare.dateBack.active = false; bare.watermarks = []
        reason = "missing-bare-map"
        guard let to = model.finishedToSource(frame, edit: bare) else { return nil }
        let size = frame.displaySizeUnder(bare.pictureGeometry(source: frame.originalSize))
        let view = MaskFrame.view(finished: to, printCrop: bare.printCrop,
                                  finishedSize: CGSize(width: size.width, height: size.height))
        // The bare picture's unit square on the edged canvas's (`FilmLabFlightAsset.withoutEdge`'s landing map).
        let raw = from.inverted.after(view).m
        reason = "invalid-landing:\(raw)"
        guard raw.allSatisfy({ $0.isFinite }), abs(raw[8]) > 1e-12 else { return nil }
        let m = raw.map { $0 / raw[8] }
        // Scan registration deliberately tilts the film (FilmLayout). Rejecting off-diagonal entries rejected
        // ordinary edges. Keep that affine map, rather than stretching its bounding box into the bare fit.
        guard m.allSatisfy({ $0.isFinite }), abs(m[6]) < 1e-9, abs(m[7]) < 1e-9,
              m[0] * m[4] - m[1] * m[3] > 1e-8 else { return nil }
        let landing = MaskMatrix([m[0], m[1], m[2], m[3], m[4], m[5], 0, 0, 1])
        let corners = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { landing.apply($0) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        reason = "invalid-size-or-film"
        guard box.width > 0.05, box.height > 0.05, size.width > 0, size.height > 0,
              let film = model.filmEdge(for: frame, edit: full), film.film.width > 0, film.film.height > 0 else { return nil }
        let bareAspect = CGFloat(size.width) / CGFloat(size.height)
        let g = film.geometry, (gateBox, tilt, centre) = g.pictureBox
        let gate = MaskFrame.gate(MaskFrame.FilmBox(canvasMM: g.canvasMM, box: gateBox, tilt: tilt, centre: centre)).inverted
        guard gate.m.allSatisfy({ $0.isFinite }) else { return nil }
        // A gate can crop the photograph: its source map's box does not determine the film canvas's pixel aspect.
        // Do not call shownAspect here with a kept develop: that would measure whichever look has landed already.
        reason = "ok"
        return Look(edgedAspect: CGFloat(film.film.aspect), bareAspect: bareAspect, box: box, landing: landing, gate: gate)
    }
}

/// The edge can be inserted on the same update that changes its target. It has no previous animatable drawing
/// in that case, and the shell also clears animation transactions. Sample the existing curves by time instead;
/// a newly inserted stand-in starts at `from`, and neither a layout firewall nor an early completion ends it.
private struct FilmLabEdgeRun: Equatable, Sendable {
    let from: CGFloat
    let to: CGFloat
    let start: Date
    let duration: TimeInterval
    let curve: UnitCurve
    var end: Date { start.addingTimeInterval(duration) }

    func value(at date: Date) -> CGFloat {
        let t = min(max(date.timeIntervalSince(start) / duration, 0), 1)
        return from + (to - from) * CGFloat(curve.value(at: t))
    }
}

private struct FilmLabEdgeDeadline: Equatable {
    let run: FilmLabEdgeRun?
    let needed: Bool
}

private struct FilmLabEdgeInput: Equatable {
    let frame: UUID
    let settings: FilmEdgeSettings?
    let target: CGFloat
}

extension DevelopCanvas {
    private func fitChangedComposition() {
        scrollOrigin = nil; pinchBase = nil; dragBase = nil; dragOwner = nil
        guard zoom != 1 || offset != .zero else { return }
        edgeReset()
        decodeZoom = 1
        if FilmLabSpring.reduced(reduceEdgeMotion) || FilmLabSpring.still {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { edgeFitting = nil; zoom = 1; offset = .zero }
        } else {
            edgeFitting = UUID()
            zoom = 1; offset = .zero
        }
    }

    /// 1 where the page shows the bare picture (冲洗), 0 where it shows the edge (个性化, 导出).
    var edgeTarget: CGFloat { edit.filmEdge.effective ? 0 : 1 }

    var edgeLook: FilmLabEdgeMemo.Look? {
        guard allowsOriginalHold, let full = edgedEdit else { return nil }
        return edgeMemo.look(frame: frame, edited: full, model: model)
    }

    /// The canvas as it is at rest at its fit: what the stand-in can be drawn over without moving anything else.
    private var edgePlain: Bool {
        allowsOriginalHold && !comparing && !requestsOriginal && zoom == 1 && offset == .zero
            && edgeFitting == nil && pinchBase == nil && !pinchIsActive && !dragIsActive && !edgeLiveLayer
    }

    private var edgeLiveLayer: Bool {
        edit.finishedActs(isComposite: frame.isComposite) && model.openSession(frame.id)?.layer2.picture != nil
    }

    /// No formatting, extra model reads or I/O unless the check flag is present. onChange compares this state,
    /// including the individual fit/pass gates, so a nil look or an unchanged `needed=false` is still explained.
    private var edgeLogLine: String? {
        guard FilmLabEdgeLog.enabled else { return nil }
        let look = edgeLook
        let made = developed ?? frame.shownDevelop
        func carries(_ picture: DevelopedPicture?) -> String {
            guard let look, let hasEdge = edgeCarries(picture, look) else { return "nil" }
            return hasEdge ? "edged" : "bare"
        }
        func develop(_ picture: DevelopedPicture?) -> String {
            guard let picture else { return "nil" }
            return "\(picture.stamp.debugDescription)@\(picture.size.width)x\(picture.size.height)/\(picture.size.aspect)"
        }
        let shape = look.map {
            "edged=\($0.edgedAspect),bare=\($0.bareAspect),box=\($0.box),map=\($0.landing.m),gate=\($0.gate.m)"
        } ?? "nil(\(allowsOriginalHold ? (edgedEdit == nil ? "no-edged-edit" : edgeMemo.reason) : "hold-disabled"))"
        return "frame=\(frame.id) target=\(edgeTarget) look={\(shape)} source=\(developed == nil ? "frame.shownDevelop" : "developed")"
            + " develop={\(develop(made))} carries=\(carries(made)) kept={\(develop(edgeKept))} keptCarries=\(carries(edgeKept))"
            + " plain={hold=\(allowsOriginalHold),noSplit=\(!comparing),noOriginal=\(!requestsOriginal),fit=\(zoom == 1),zoom=\(zoom),initialZoom=\(initialZoom),zeroOffset=\(offset == .zero),offset=\(offset),noLiveLayer=\(!edgeLiveLayer)}"
            + " needed=\(edgeNeeded) morphing=\(edgeMorphing) veil=\(edgeOpacity(at: .now)) q=\(edgeRun?.value(at: .now) ?? edgeTarget)"
    }

    /// Whether a develop carries the edge (true), is bare (false), or is neither shape (nil).
    private func edgeCarries(_ made: DevelopedPicture?, _ look: FilmLabEdgeMemo.Look) -> Bool? {
        guard let made, made.size.width > 0, made.size.height > 0 else { return nil }
        let a = CGFloat(made.size.width) / CGFloat(made.size.height)
        let edged = abs(a - look.edgedAspect) / look.edgedAspect < 0.01
        let bare = abs(a - look.bareAspect) / look.bareAspect < 0.01
        // A shape both looks share (a square photo in a 6×6 edge) cannot tell them apart: no stand-in then.
        guard edged != bare else { return nil }
        return edged
    }

    /// The develop on hand is of the other look: the edged one in 冲洗 (from 图库, or before the bare one is made), or
    /// the bare one in 个性化 before the edged one is made. It stands in, drawn at the place the new one will have.
    var edgeNeeded: Bool {
        guard let look = edgeLook, edgePlain, let carries = edgeCarries(developed ?? frame.shownDevelop, look) else { return false }
        return carries == (edgeTarget == 1)
    }

    func edgeTurn(from old: CGFloat, to new: CGFloat) {
        guard old != new, let look = edgeLook, edgePlain,
              edgeCarries(developed ?? frame.shownDevelop, look) != nil else {
            edgeReset()
            return
        }
        let now = Date()
        // A rapid reversal starts at the position actually drawn, not the previous target.
        let from = edgeRun?.value(at: now) ?? old
        edgeFadeRun = nil
        edgeKept = developed ?? frame.shownDevelop
        let calm = FilmLabSpring.reduced(UIAccessibility.isReduceMotionEnabled)
        let slow = FilmLabSpring.slow * FilmLabEdgeMorph.slow
        edgeRun = FilmLabEdgeRun(from: from, to: new, start: now, duration: (calm ? 0.2 : 0.35) * slow,
                                 curve: calm ? .linear : .easeInOut)
    }

    /// The stand-in stays while it is needed; once the new develop is there, it fades off it.
    func edgeSettle(needed: Bool) {
        guard edgePlain, edgeLook != nil else { edgeReset(); return }
        if needed {
            edgeFadeRun = nil
            edgeKept = developed ?? frame.shownDevelop
        } else if !edgeMorphing, edgeKept != nil, edgeFadeRun == nil {
            edgeFadeRun = FilmLabEdgeRun(from: 1, to: 0, start: Date(),
                                         duration: 0.22 * FilmLabSpring.slow * FilmLabEdgeMorph.slow, curve: .easeOut)
        }
        assert(needed || edgeMorphing || edgeFadeRun != nil || edgeKept == nil)
    }

    /// Another photograph: nothing of the last one's transition is carried over.
    func edgeReset() {
        var now = Transaction(); now.disablesAnimations = true
        withTransaction(now) {
            edgeRun = nil; edgeFadeRun = nil
            edgeKept = edgeNeeded ? (developed ?? frame.shownDevelop) : nil
        }
    }

    private func edgeOpacity(at date: Date) -> CGFloat {
        guard edgePlain, edgeLook != nil else { return 0 }
        return edgeMorphing || edgeNeeded ? 1 : edgeFadeRun?.value(at: date) ?? 0
    }

    @ViewBuilder func edgeMorph(area: CGSize) -> some View {
        let needed = edgeNeeded
        if edgePlain, let look = edgeLook, edgeMorphing || needed || edgeFadeRun != nil,
           let made = needed && !edgeMorphing ? (developed ?? frame.shownDevelop) : edgeKept,
           let carries = edgeCarries(made, look) {
            TimelineView(.animation(paused: edgeRun == nil && edgeFadeRun == nil)) { clock in
                let q = edgeRun?.value(at: clock.date) ?? edgeTarget
                let veil: CGFloat = needed || edgeMorphing ? 1 : edgeFadeRun?.value(at: clock.date) ?? 0
                FilmLabEdgeMorph(frameID: frame.id, q: q, veil: veil, picture: made.picture, carriesEdge: carries, area: area,
                                 edgedRect: edgeRect(area: area, aspect: look.edgedAspect),
                                 bareRect: edgeRect(area: area, aspect: look.bareAspect), landing: look.landing, gate: look.gate,
                                 calm: FilmLabSpring.reduced(UIAccessibility.isReduceMotionEnabled))
                    .opacity(veil)
                    .onChange(of: q, initial: true) { _, value in
                        if FilmLabEdgeLog.enabled, let run = edgeRun {
                            FilmLabEdgeLog.append("morph-clock elapsed=\(clock.date.timeIntervalSince(run.start)) duration=\(run.duration) q=\(value)")
                        }
                    }
            }
            .transition(.identity)
            // Timeline samples are final drawing values, never another implicit animation of the samples.
            .transaction { $0.animation = nil }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The fit of a shape at zoom 1, centred, as the canvas lays its picture out (`fitSize`).
    private func edgeRect(area: CGSize, aspect a: CGFloat) -> CGRect {
        let inset = (12 * 10 / 9 / InterfaceScale.padTarget).rounded()
        let room = CGSize(width: max(area.width - inset * 2, 1), height: max(area.height - inset * 2, 1))
        let fit = room.width / max(room.height, 1) > a
            ? CGSize(width: (room.height * a).rounded(), height: room.height)
            : CGSize(width: room.width, height: (room.width / a).rounded())
        return CGRect(x: (area.width - fit.width) / 2, y: (area.height - fit.height) / 2, width: fit.width, height: fit.height)
    }
}

/// An opt-in check trace, also available to a Release check copy. File work stays off the UI actor and is ordered.
private enum FilmLabEdgeLog {
    static let enabled = CommandLine.arguments.contains("--filmlab-edge-log")
    private static let queue = DispatchQueue(label: "filmlab.edge-log", qos: .utility)

    static func append(_ state: String?) {
        guard enabled, let state else { return }
        let line = "\(Date().timeIntervalSince1970) \(state)\n"
        queue.async {
            let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/FilmLab-edge.txt")
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil) }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                _ = try handle.seekToEnd()
                try handle.write(contentsOf: Data(line.utf8))
            } catch { NSLog("[filmlab-edge] log write failed: %@", error.localizedDescription) }
        }
    }
}

/// The kept develop between the two looks: `q` 0 is the edged look (the whole canvas at its fit), 1 the bare look
/// (the picture's box at the bare fit). An edged bitmap's edge fades as it goes; a bare bitmap is the box itself.
struct FilmLabEdgeMorph: View {
    /// `--filmlab-edge-slow N`: only this transition, N times longer (for frame captures).
    static let slow: Double = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--filmlab-edge-slow"), i + 1 < args.count,
              let n = Double(args[i + 1]), n.isFinite else { return 1 }
        return max(n, 0.1)
    }()

    let frameID: UUID
    var q: CGFloat
    let veil: CGFloat
    let picture: PictureRef
    let carriesEdge: Bool
    let area: CGSize
    let edgedRect: CGRect
    let bareRect: CGRect
    let landing: MaskMatrix
    let gate: MaskMatrix
    let calm: Bool
    @Environment(\.filmLabChromeMoving) private var chromeMoving
    @State private var chromePoint = FilmLabChromeHold<CGFloat>()

    var body: some View {
        // Bitmap unit square → area points at each endpoint. The edged bitmap must be untilted as its picture
        // fills the bare fit; using only the landing map's bounding box leaves the sprocket holes in that picture.
        let edged = Self.place(edgedRect), bare = Self.place(bareRect)
        let from = carriesEdge ? edged : edged.after(landing)
        let to = carriesEdge ? bare.after(landing.inverted) : bare
        // One decode size for the whole run (largest endpoint axis), rather than a new decode at each tick.
        let extent = max(Self.extent(from), Self.extent(to))
        let point = chromePoint.proposal(extent, holding: chromeMoving, valid: extent > 0)
        ZStack(alignment: .topLeading) {
            Theme.well
            if calm {
                look(0, from: from, to: to, point: point).opacity(Double(1 - q))
                look(1, from: from, to: to, point: point).opacity(Double(q))
            } else {
                look(min(max(q, 0), 1), from: from, to: to, point: point)
            }
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
    }

    private func look(_ t: CGFloat, from: MaskMatrix, to: MaskMatrix, point: CGFloat) -> some View {
        let canvas = Self.mix(from, to, t)
        let slot = calm && t == 1 ? 1 : 0
        let opacity = veil * (calm ? (slot == 0 ? 1 - q : q) : 1)
        return paint(t, canvas: canvas, point: point, slot: slot)
            .background {
                if FilmLabSwitchStress.enabled {
                    // The mask lives in area coordinates. The bitmap is measured separately inside
                    // transformEffect, so a misplaced transform cannot agree with its own prediction.
                    FilmLabStressMark(.edge, frame: frameID, slot: slot, mask: stressClip(t, canvas: canvas, opacity: opacity), area: area,
                                      details: ["q": q, "veil": veil, "opacity": opacity, "phase": t, "carriesEdge": carriesEdge, "landing": landing.m,
                                                "gate": gate.m, "map": canvas.m, "calm": calm])
                }
            }
    }

    private func stressClip(_ t: CGFloat, canvas: MaskMatrix, opacity: CGFloat) -> Path? {
        if carriesEdge && opacity * (1 - t) <= 0.01 {
            return Self.outline(canvas.after(gate)).intersection(Self.outline(canvas.after(landing)))
        }
        return !carriesEdge && !Self.noFitGuard ? bareAperture(t) : nil
    }

    @ViewBuilder private func paint(_ t: CGFloat, canvas: MaskMatrix, point: CGFloat, slot: Int) -> some View {
        if carriesEdge {
            ZStack(alignment: .topLeading) {
                placed(canvas, point: point, slot: slot).opacity(Double(1 - t))
                placed(canvas, point: point, slot: slot)
                    .mask(alignment: .topLeading) {
                        // Clip to the photographed gate as well as the bare viewport: an uncropped bare viewport
                        // can reach into the rebate of a bitmap made through a narrower gate.
                        Self.outline(canvas.after(gate))
                    }
                    .mask(alignment: .topLeading) {
                        Self.outline(canvas.after(landing))
                    }
            }
        } else {
            // The landing maps the whole bare negative. A cropped gate can cover a small
            // fraction of it. Reveal just that gate at the edged end, opening to the full bare fit.
            if Self.noFitGuard {
                placed(canvas, point: point, slot: slot)
            } else {
                placed(canvas, point: point, slot: slot).mask(alignment: .topLeading) { bareAperture(t) }
            }
        }
    }

    static let noFitGuard = ProcessInfo.processInfo.arguments.contains("--filmlab-no-fit-guard")

    private func bareAperture(_ t: CGFloat) -> Path {
        Self.outline(Self.mix(Self.place(edgedRect).after(gate), Self.place(bareRect), t))
    }

    private static func outline(_ map: MaskMatrix) -> Path {
        Path { path in
            path.move(to: map.apply(.zero))
            path.addLine(to: map.apply(CGPoint(x: 1, y: 0)))
            path.addLine(to: map.apply(CGPoint(x: 1, y: 1)))
            path.addLine(to: map.apply(CGPoint(x: 0, y: 1)))
            path.closeSubpath()
        }
    }

    private func placed(_ map: MaskMatrix, point: CGFloat, slot: Int) -> some View {
        let size = carriesEdge ? edgedRect.size : bareRect.size
        let m = map.m
        let transform = CGAffineTransform(a: CGFloat(m[0]) / size.width, b: CGFloat(m[3]) / size.width,
                                          c: CGFloat(m[1]) / size.height, d: CGFloat(m[4]) / size.height,
                                          tx: CGFloat(m[2]), ty: CGFloat(m[5]))
        return Color.clear.frame(width: area.width, height: area.height)
            .overlay(alignment: .topLeading) {
                FramePicture(picture: picture, pointSize: point, contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .background {
                        if FilmLabSwitchStress.enabled { FilmLabStressMark(.edgeBitmap, frame: frameID, slot: slot) }
                    }
                    .transformEffect(transform)
            }
    }

    private static func place(_ r: CGRect) -> MaskMatrix {
        MaskMatrix([Double(r.width), 0, Double(r.minX), 0, Double(r.height), Double(r.minY), 0, 0, 1])
    }

    private static func extent(_ map: MaskMatrix) -> CGFloat {
        let m = map.m
        return CGFloat(max(hypot(m[0], m[3]), hypot(m[1], m[4])))
    }

    private static func mix(_ a: MaskMatrix, _ b: MaskMatrix, _ t: CGFloat) -> MaskMatrix {
        MaskMatrix(zip(a.m, b.m).map { $0.0 + ($0.1 - $0.0) * Double(t) })
    }
}
