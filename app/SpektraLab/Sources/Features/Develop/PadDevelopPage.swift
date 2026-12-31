//  PadDevelopPage.swift — the develop page in the column.
//
//  PAGES.md §1–§3 (2026-10-20). This file **places** V5's page and never redraws a control: every
//  band, panel, card, slider, wheel, curve and button here is `DevelopWorkspace`'s own, on the same
//  `OpenFrameSession`, with the same ranges and detents. The picture side — the picture and the line
//  under it — and the column: the histogram, the steps, the panel, taking all the height left. The
//  column's height **unfolds** what a short window folds, and only where an existing view does it:
//  Adjust's tiles staying above the open tool, its bar under them; a panel never scrolled where it fits.
//
//  **A resize is not a new page.** The page's state is `DevelopWorkspace`'s and the session's, and the
//  canvas is one view (`DevelopRegions`), so the zoom, Compare and the original survive, and nothing
//  is developed again.
//
//  **Keys** (PAGES.md §6): ⌘T the column, ⌘B the strip; ← → the frame; Space held, the original; ⌘Z and ⇧⌘Z are
//  the menu bar's Edit menu, told what they mean here (`DevelopMenuCommands.swift`).

import SwiftUI
import QuartzCore

extension DevelopWorkspace {
    /// The column is in; always while a crop stands in it.
    private var columnShown: Bool { !(pad?.columnHidden ?? false) || inlineCrop != nil }

    /// the crop open in this page (`InlineCrop`):
    /// the router's, for this frame. Only a wide window's page is its host (`hostInlineCrop`).
    var inlineCrop: InlineCrop? {
        guard let crop = router.inlineCrop, crop.frameID == frame.id, router.inlineCropHost == frame.id else { return nil }
        return crop
    }

    /// The page: the picture side and the column (`DevelopRegions`).
    ///
    /// No reader around the page (window resize, 2026-11-22): read here, the window's size re-ran this body at every
    /// step of a resize and re-made the whole column with it (its histogram, layers, film grids and Decode). The
    /// layout fits the dragged column width to the window itself (`DevelopRegions`), the column takes its height from
    /// the layout, and only the parts that need a number measure their own: the film panel's room
    /// (`columnPanel`), the column's grip (`ColumnWidthGrip`) and the crop (`CropPlacement`).
    var pageBody: some View {
        OwnReads {
            FilmLabChromeFold(column: columnShown, band: ShellFilmStrip.shown && inlineCrop == nil,
                              keepContents: true) { phase in
                pageRegions(phase)
            }
        }
    }

    private func pageRegions(_ phase: FilmLabChromePhase) -> some View {
        let cropping = inlineCrop
        // The pair's 44-unit band under the picture is gone on the Mac: its rows are the column's own, in the
        // column (`LayersPage`, LAYERS-SPEC §16).
        let layers: CGFloat = 0
        let arranging = LayersStage.shared.arranging(frame.id)
        // the column is as wide as it was
        // dragged, from today's 393 pt ("the current width should be the narrowest width") to as wide as
        // the picture side (`PaneDividers`); the layout fits it to the window.
        let splits = PaneDividers.shared
        // The filmstrip too, from today's height up ("its current height is also the narrowest").
        // FilmLab: the browser's strip under the info line, in the same slot: under the picture only (`ShellFilmStrip`).
        let stripHeight = cropping == nil ? FilmStripBar.height : 0
        // Mac (the owner, 2026-10-27): the bar is the window's (`WindowToolbar`, full width above the
        // page, the actions pinned to its trailing edge), so the picture side keeps no top band of its
        // own — and nothing of it can be clipped by the browser beside it.
        let topBand: CGFloat = 0
        return DevelopRegions(top: topBand, layers: layers, filmstrip: Self.infoStripHeight, columnWidth: splits.columnWidth,
                              thumbnailHeight: stripHeight, columnReveal: phase.column, stripReveal: phase.band,
                              immediate: phase.fadeOnly ? phase.target : nil) {
            // The one canvas, whatever the window: never rebuilt by a resize. Built in a view of its own
            // (`OwnReads`): the edit, the develop and the status line it is handed change with every layer act and
            // job, and read in the page's body each re-made the whole page — its column too (2.4.0 A2).
            // Made again for each frame (2.4.0 A2b): the zoom and the pan, the pictures it has decoded (one
            // frame's never drawn under the next, `FramePicture`, `HDRImage`), the mask stage and its pointer
            // are a frame's, as they were when the whole page was made again.
            OwnReads { canvas(cropping: cropping, arranging: arranging) }.id(frame.id)
                .environment(\.filmLabChromeMoving, phase.moving)
                .transaction { if phase.moving { $0.animation = nil } }
                // 普通版's 预览效果 in 导出 (`FilmLabExportPurposePreview`): the place's mock-up in the viewer's place; nothing otherwise.
                .overlay { FilmLabExportPurposePreview(session: session, frame: frame, front: exporting) }
                // 胶片对比 (`StockCompareStage`) is a window of its own (`StockCompareWindow`; the owner, 2026-12-26). The page
                // only tells it whose photograph it shows (`StockCompareHost`), in a view of its own: nothing here is re-made.
                .background { if let stockStrip { StockCompareHost(session: session, strip: stockStrip) } }
                // Where an export's card lifts from (`FilmLabExportStage`: stored, not observed — nothing is drawn again).
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FilmLabExportStage.space)) } action: {
                    FilmLabExportStage.shared.viewer = $0
                }
                .padPart(.canvas)
            // Mac (the owner, 2026-10-27): the line under the picture, in the filmstrip's place — the
            // same strip the library draws under its viewer (`MacInfoStrip`), with the develop's own
            // line in it, so the column keeps no status row.
            if cropping == nil {
                macInfoStrip.frame(height: Self.infoStripHeight).padPart(.filmstrip)
                ZStack {
                    if phase.kept.band {
                        ShellFilmStrip(reportsFrame: phase.mounted.band)
                            .transaction { $0.animation = nil }
                            .geometryGroup()
                            .transition(.identity)
                    }
                }
                .opacity(Double(phase.band))
                .allowsHitTesting(phase.mounted.band).accessibilityHidden(!phase.mounted.band)
                .padPart(.thumbnails)
            }
            Rectangle().fill(Theme.wall).opacity(Double(phase.column)).allowsHitTesting(false).padPart(.rule)
            ZStack {
                // A selected curve point registers Delete with the window while the curve is mounted.
                if phase.mounted.column || (phase.kept.column && !columnMayOwnDelete) {
                    if cropping != nil {
                        // The column has no header of its own (the mode row is the window's bar's): the
                        // crop's controls stand in its place (`CropScreen(inline:)`, over the page).
                        Color.clear
                    } else {
                        column
                    }
                }
            }
            .background(Theme.background)
            .filmLabFlightColumn(enabled: phase.mounted.column && FilmLabColumnEntrance.off)
            .opacity(Double(phase.column))
            .disabled(!phase.mounted.column)
            .allowsHitTesting(phase.mounted.column).accessibilityHidden(!phase.mounted.column)
            .padPart(.controls)
            if let cropping {
                // The crop lies over the whole page: the column's width it leaves is the window's to fit.
                GeometryReader { page in
                    CropScreen(frameID: frame.id, target: cropping.target,
                               inline: CropPlacement(columnWidth: splits.column(in: page.size.width),
                                                     columnTop: topBand, pictureTop: topBand),
                               finishes: cropping.finishes)
                }
                // One crop's state is never the other's: Develop's and Edit's are two pages.
                .id(cropping.target == .source ? "crop.source" : "crop.finished")
                .padPart(.crop)
            }
            if phase.mounted.column {
                ColumnWidthGrip(splits: splits).opacity(Double(phase.column)).padPart(.columnGrip)
            }
        }
        .clipped()
        .onAppear { FilmLabChromeFoldProbe.startIfAsked(model) }
        // The keys and the menu bar.
        .background { keys }
        // ⌘Z and ⇧⌘Z are the menu bar's: it is told what they mean here (DevelopMenuCommands.swift). Told from a view of
        // its own (`OwnReads`), and without Undo's state, which greys inside every drag's step: read in the page's body,
        // each press re-made the whole page (2.4.0 A2: a brush's press 60–120 ms to its first frame on 45 MP, Debug).
        .background { OwnReads { Color.clear.frame(width: 0, height: 0).accessibilityHidden(true).focusedSceneValue(\.padEditActions, editActions) } }
        .focusable(true)
        .focusEffectDisabled()
        .focused($keysFocused)
        .onKeyPress(keys: [.space], phases: [.down, .repeat, .up]) { press in
            spaceOriginal(press.phase) ? .handled : .ignored
        }
        // the page takes this frame's crops in place (`AppRouter.show`).
        .onAppear {
            #if DEBUG && SPK_ENGINE
            TransitionMarks.mark("page.appear")
            #endif
            joinWideWindow(); unfoldInColumn(); router.inlineCropHost = frame.id
        }
        .onDisappear {
            if UndoRedoRecipient.session === session { UndoRedoRecipient.session = nil }
            leaveInlineCrop()
        }
        // Another frame on the same page (2.4.0 A2b): the keys, Undo and the crop's host are the next frame's — what a
        // page made for it did on appearing — and a crop of the last frame goes, unwritten, as it went with its page.
        .onChange(of: frame.id) { last, _ in
            if router.inlineCrop?.frameID == last { router.inlineCrop = nil }
            joinWideWindow(); unfoldInColumn(); router.inlineCropHost = frame.id
        }
        .onChange(of: navigation.panelFolded) { _, _ in unfoldInColumn() }
        // FilmLab (the owner, 2026-11-24): the film edge and the date back are seen in 导出 only — and, with the
        // watermarks, in 个性化 before it (2026-11-25): the two pages of the Format step (`finishing`).
        .onChange(of: finishing, initial: true) { _, now in
            OpenFrameSession.edgeWanted = Self.edgeEverywhere || now
            FilmLabSwitchTiming.measure("edge.renderRequest") { session.showsFilmEdge = Self.edgeEverywhere || now }
        }
        .onChange(of: frame.id) { _, _ in session.showsFilmEdge = Self.edgeEverywhere || finishing }
        // A watermark's handles are 个性化's: 导出 shows the picture as it leaves, with nothing over it.
        .onChange(of: personalizing) { _, now in
            if !now, !Self.edgeEverywhere, session.watermarkPick != nil { session.watermarkPick = nil }
        }
        // The export's animation over the page (`FilmLabExportFlight`): it takes no clicks. Its cards go from the
        // picture's area to the foot's tray, both measured in the page's own space.
        .coordinateSpace(name: FilmLabExportStage.space)
        .overlay { if !Self.edgeEverywhere { FilmLabExportFlight(current: frame.id).allowsHitTesting(false) } }
    }

    /// The develop page's Format step: 个性化 or 导出, the picture with its film edge, its date and its watermarks.
    var finishing: Bool { navigation.surface == .develop && navigation.step == .format }
    /// 导出: the export column (`FilmLabFinish`).
    var exporting: Bool { finishing && FilmLabFinish.shared.page == .export }
    /// 个性化: the film edge, the date back and the watermark's column.
    var personalizing: Bool { finishing && FilmLabFinish.shared.page == .personalize }

    /// Where the film edge is shown on every step: the touch layout, which has its own film-edge flow.
    static var edgeEverywhere: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }

    /// The canvas with what lies over it (`pageBody`'s, read apart).
    @ViewBuilder private func canvas(cropping: InlineCrop?, arranging: LayerPick?) -> some View {
        #if DEBUG && SPK_ENGINE
        let _ = TransitionMarks.mark("canvas.body")
        let _ = TransitionMarks.canvas(frame.id)
        #endif
        // FilmLab: the canvas is laid out from the edit as the page shows it — 片边 and 日期后背 only in 导出 (`shownEdit`),
        // and Edit's crop where it is on the picture without its film (`canvasEdit`).
        let shown = session.canvasEdit
        DevelopCanvas(frame: frame, edit: shown, showsOriginal: original,
                      comparing: comparing, split: $split, initialZoom: opening.zoom,
                      developed: session.developed, progress: status.progress, piece: pieceMarks,
                      allowsOriginalHold: true, edgedEdit: session.edit, finishingComposition: finishing)
            // under an inline crop the crop is the picture; the canvas stays (a crop
            // left keeps its zoom), unseen and untouched.
            // 摆放 puts the canvas back to its fit: a fraction of the picture on screen is then a fraction
            // of the frame (`ArrangeOverlay`).
            .id(arranging == nil ? "canvas" : "canvas.arranging")
            .overlay {
                let aspect = CGFloat(DevelopedFrameView.shownAspect(frame: frame, edit: shown, model: model,
                                                                    developed: session.developed))
                if let arranging {
                    ArrangeOverlay(session: session, frame: frame, pick: arranging, aspect: aspect)
                } else if let alone = session.alone, session.double != nil, cropping == nil {
                    // One exposure alone (the panel's eye, R9).
                    LayerAloneOverlay(session: session, frame: frame, position: alone, aspect: aspect)
                }
            }
            .opacity(cropping == nil ? 1 : 0)
            .allowsHitTesting(cropping == nil)
            .accessibilityHidden(cropping != nil)
            .accessibilityAction(named: original ? L("Process") : L("Original", as: "the picture")) {
                guard hasOriginal else { return }
                comparing = false; original.toggle()
            }
    }

    /// Space: the original (PAGES.md W-X2) — held, while the bar is down; or, with Settings › General ›
    /// Keyboard's *Press to switch*, each press switching between the original and the develop. The page's
    /// own key while SwiftUI's focus is on it, and otherwise the window's Space command (`MacSpaceKey`, through
    /// `MacDevelopBar.space`), which is most of the time on the Mac: the page's `.onKeyPress` rarely sees the bar. False — not
    /// this page's — where there is no original or a crop is open.
    func spaceOriginal(_ phase: KeyPress.Phases) -> Bool {
        guard hasOriginal, inlineCrop == nil else { return false }
        switch settings.spaceOriginal {
        case .hold:
            if phase == .down { comparing = false; original = true } else if phase == .up { original = false }
        case .toggle:
            // A held bar repeats: one press is one switch.
            if phase == .down { comparing = false; original.toggle() }
        }
        return true
    }

    private var editActions: UndoRedoActions {
        // Under an inline crop ⌘Z is the crop's (the Mac's `MacFlowUndo`), never the develop's under it.
        if inlineCrop != nil { return UndoRedoActions(undo: {}, redo: {}) }
        return UndoRedoActions(undo: { session.undo() }, redo: { session.redo() })
    }

    /// The page goes (another frame, the Library): its crop goes with it, unwritten, as Cancel leaves it.
    private func leaveInlineCrop() {
        if router.inlineCrop?.frameID == frame.id { router.inlineCrop = nil }
        // The next frame's page may have taken the host already (it appears before this one goes).
        if router.inlineCropHost == frame.id { router.inlineCropHost = nil }
    }

    /// The keys and the menu bar take this page, on opening.
    private func joinWideWindow() {
        keysFocused = true
        UndoRedoRecipient.session = session
    }

    /// The column never folds its panel away: it has the room (its toggle puts the whole column away).
    private func unfoldInColumn() {
        if navigation.panelFolded { session.pageNavigation.panelFolded = false }
    }

    #if targetEnvironment(macCatalyst)
    private var opensBeforeSelection: Bool { filmLabMode == .develop && model.darkroom.makesPictures }
    #endif

    private func switchFromBar(to id: LibraryFrame.ID) {
        #if targetEnvironment(macCatalyst)
        // A warm strip click calls the bar synchronously from developWatch's selection onChange.
        // Move the whole switch out of that update, so submission still precedes pad.select.
        // A frame with a kept canvas asks nothing early (`switchFrame`), so it needs no hop: the hop cost a revisit ~35 ms.
        if opensBeforeSelection {
            guard pad != nil, id != frame.id, let target = model.library.frame(id) else { return }
            let edge = DevelopWorkspace.openingShowsFilmEdge(surface: navigation.surface, step: navigation.step)
            let shown = OpenFrameSession.shownEdit(model.openSession(id)?.edit ?? target.edit, of: target, showsFilmEdge: edge)
            if OpenFrameSession.cachedCanvas(for: target, edit: shown, darkroom: model.darkroom) != nil {
                switchFrame(to: id, opensEarly: false)
                return
            }
            queuedBarFrame = id
            let selection = MacLibraryBrowser.shared.selection, path = router.path
            DispatchQueue.main.async {
                guard queuedBarFrame == id, MacShellBar.shared.develop?.owner == ObjectIdentifier(session),
                      filmLabMode == .develop, router.path == path, MacShellPath.develop(path) != nil,
                      MacLibraryBrowser.shared.selection == selection else { return }
                switchFrame(to: id, opensEarly: true)
            }
            return
        }
        #endif
        switchFrame(to: id)
    }

    /// Another frame from the browser, the arrow keys or a variant made: this page's state goes with it.
    ///
    /// The page is kept and handed the next frame (2.4.0 A2b, `DevelopPane.switchSession`), unless something on it is
    /// held (`pageHolds`): then it is made again, as it was for every change of frame before. A number being typed
    /// is taken first, on this frame, as a click outside it takes it; 编辑历史 is this frame's and closes.
    func switchFrame(to id: LibraryFrame.ID, opensEarly: Bool? = nil) {
        #if DEBUG && SPK_ENGINE
        TransitionMarks.mark("switch")
        #endif
        guard let pad, id != frame.id else { return }
        #if targetEnvironment(macCatalyst)
        if queuedBarFrame != nil { queuedBarFrame = nil }
        #endif
        MacKeyFocus.commitEditing?.finish()
        if case .history(frame.id)? = router.sheets.last { router.dismissSheet() }
        var remake = pageHolds
        #if DEBUG
        // SPK_PAGE_REMAKE=1: every change of frame makes the page again, as before 2.4.0 A2b (the transitions case's
        // "before", red on the switch's bars).
        if ProcessInfo.processInfo.environment["SPK_PAGE_REMAKE"] != nil { remake = true }
        #endif
        var carried = DevelopOpening()
        carried.surface = navigation.surface
        carried.step = navigation.step
        carried.editTool = navigation.tool
        carried.adjustTool = navigation.adjust
        carried.adjustState = adjustState
        carried.darkroom = navigation.darkroom
        carried.enlargerTool = enlargerTool
        carried.decodeTool = navigation.decodeTool
        carried.effectsPage = effectsPage
        carried.panelFolded = navigation.panelFolded
        LayersStage.shared.follow(from: session, to: model.library.frame(id))
        #if targetEnvironment(macCatalyst)
        if opensBeforeSelection, pad.current != id {
            let (strip, next) = carried.enter(id, model: model)
            // Its mask picked before the page draws it (the page's own `arrived` finds it done).
            LayersStage.shared.arrived(next)
            next.pendingOpeningStrip = strip
            carried.switchHold = DevelopSwitchHold(next)
            // A frame back from its last visit already shows its kept canvas (`enter`); asking its develop before the page
            // has drawn that hid it until the develop landed (speed10: revisit 217 → 304 ms). The pane asks it, as before.
            if opensEarly ?? (next.developed == nil) { next.open() }
        }
        #endif
        // The Mac's strip is the window's browser (`MainWindowLayout`), not the filmstrip this page was
        // opened with: a picture clicked there is walked by these rows, whatever the carry was.
        // The next frame is drawn as it is, not animated to: the 蒙版 page's rows and the like move with a row or a mask,
        // never with a change of picture — a page made again had none to animate.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { pad.select(id, carrying: carried, strip: macStripRows, remake: remake) }
    }

    /// Something on the page is held that lives in its views and must not go to the next frame: a control's drag (its
    /// value on the move is the view's, its writes bound to this frame's session), a tool's drag on the picture, a
    /// field with the keys (a mask's name, a number), the list a mask is chosen from in its popover, the crop, a sheet or
    /// a cover, 摆放, a picture asked for, Reset's question, Presets. Where one is, the page is made again for
    /// the next frame — what every change of frame did before 2.4.0 A2b — rather than kept.
    var pageHolds: Bool {
        let tools = MaskTools.shared, stage = LayersStage.shared
        return session.controlHeld || tools.dragging
            || MacKeyFocus.editingField != nil || MacKeyFocus.commitEditing != nil
            || tools.sources != nil
            || router.inlineCrop != nil || !router.sheets.isEmpty || router.cover != nil
            || stage.arranging != nil || stage.asking != nil || stage.refused != nil || stage.renaming != nil
            || asksReset || presets || missingPaste
    }

    /// The browser's rows as frames, in its order — the strip the Mac's page walks (`MacDevelopOpening`
    /// knows the same rows): the picture just made a frame may not be in them yet, and `select` adds it.
    var macStripRows: [LibraryFrame.ID] {
        MacLibraryUI.store(model).images.compactMap { $0.develop?.frameID }
    }

    /// What the window's bar shows of this page, as values (`MainWindowLayout`): when any of it changes the
    /// page publishes its half again.
    struct MacBarSignature: Hashable {
        var frame: LibraryFrame.ID
        var edit: Bool
        /// FilmLab: the page stands on Format, which the mode row calls 个性化 or 导出 (`personalize`).
        var export: Bool
        var personalize: Bool
        var inCrop: Bool
        var cropEnabled: Bool
        var canUndo: Bool, canRedo: Bool
        var historyLoading: Bool
        var resetTitle: String?, resetEnabled: Bool
        var paste: String?
        var compare: Bool, compareEnabled: Bool, original: Bool
    }

    var macBarSignature: MacBarSignature {
        // 摆放 is the page's crop of a pair's frame or a double's exposure: the bar wears it as it wears a crop.
        MacBarSignature(frame: frame.id, edit: navigation.surface == .edit,
                        export: finishing, personalize: personalizing,
                        inCrop: inlineCrop != nil || LayersStage.shared.arranging(frame.id) != nil,
                        cropEnabled: cropAction != nil,
                        canUndo: session.canUndo, canRedo: session.canRedo,
                        historyLoading: session.historyLoading,
                        resetTitle: resetTitle, resetEnabled: resetTitle != nil && resetChangesAnything,
                        paste: model.library.clipboard?.summary, compare: comparing, compareEnabled: hasOriginal,
                        original: original)
    }

    /// This page's half of the window's bar (the owner, 2026-10-27): the column's toggle, 裁剪 (this
    /// surface's — Develop's crop of the picture before the film, Edit's of the finished one), the
    /// surface, and the actions — undo, redo, ⋯ (Reset on the Mac), Paste, Compare, Export (`exportIDs`).
    func publishShellBar() {
        if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.mark("toolbarPublish") }
        #if DEBUG && SPK_ENGINE
        TransitionMarks.mark("bar")
        #endif
        let s = macBarSignature
        let session = session, router = router, frame = frame
        // A new session's false flags mean unknown until attachHistory's read lands. Keep the last displayed
        // answer meanwhile, then publish this frame's actual answer once (including a genuinely empty history).
        // Actions below already target the new session: undo/redo queue there while its history is loading.
        let previous = MacShellBar.shared.develop
        let canUndo = s.historyLoading ? (previous?.canUndo ?? false) : s.canUndo
        let canRedo = s.historyLoading ? (previous?.canRedo ?? false) : s.canRedo
        MacShellBar.shared.develop = MacDevelopBar(
            owner: ObjectIdentifier(session), frameID: frame.id,
            surface: s.edit ? .edit : s.personalize ? .personalize : s.export ? .export : .develop,
            inCrop: s.inCrop, readColumnShown: { columnShown },
            toggleColumn: { pad?.columnHidden.toggle() },
            // 裁剪 pressed while 摆放 is open finishes it, as it finishes a crop.
            crop: {
                if LayersStage.shared.arranging(frame.id) != nil { LayersStage.shared.arranging = nil } else { cropAction?() }
            },
            cropEnabled: s.cropEnabled,
            chooseSurface: { mode in
                guard mode != filmLabMode else { return }
                MacKeyFocus.commitEditing?.finish()
                original = false
                withAnimation(motion) {
                    session.show(mode == .edit ? .edit : .develop)
                    // FilmLab: 冲洗 is Film & Paper; 个性化 and 导出 are Format, told apart by `FilmLabFinish`.
                    if mode == .develop, session.pageNavigation.step != .filmAndPaper {
                        session.pageNavigation.select(DevelopStep.filmAndPaper)
                    }
                    if mode == .export || mode == .personalize {
                        FilmLabFinish.shared.page = mode == .export ? .export : .personalize
                        // `select` folds the panel when the step is picked again: only from another step.
                        if session.pageNavigation.step != .format { session.pageNavigation.select(DevelopStep.format) }
                    }
                }
            },
            canUndo: canUndo, canRedo: canRedo,
            undo: { session.undo() }, redo: { session.redo() },
            resetTitle: s.resetTitle, resetEnabled: s.resetEnabled, reset: { asksReset = true },
            copySettings: { router.present(.copySettings(frame.id)) }, presets: { presets = true },
            settings: { router.show(.settings) },
            pasteEnabled: s.paste != nil, pasteHint: s.paste ?? L("Nothing is copied yet"),
            paste: { pasteSettings() },
            compareOn: s.compare, compareEnabled: s.compareEnabled, originalOn: s.original,
            compare: { original = false; comparing.toggle() },
            toggleOriginal: { comparing = false; original.toggle() },
            space: { spaceOriginal($0) },
            export: {
                // An unfilled pair or double alone: Export answers with why, and the way to fill it (R10; the
                // owner's decision 7), where it used to open a sheet whose only outcome was "not saved".
                let has: (UUID) -> Bool = { model.library.frame($0) != nil }
                if exportIDs == [frame.id], LayerRules.refusal(session.layerPiece, has: has) != nil {
                    let empty = LayerRules.rows(session.layerPiece, has: has).first { $0.isEmpty }?.pick
                    LayersStage.shared.refused = .init(frame: frame.id, pick: empty ?? .film)
                } else {
                    router.present(.export(exportIDs))
                }
            },
            open: { switchFromBar(to: $0) })
    }

    /// The page goes: its half of the bar with it — unless the next page has published already.
    func withdrawShellBar() {
        if MacShellBar.shared.develop?.owner == ObjectIdentifier(session) { MacShellBar.shared.develop = nil }
    }

    // MARK: the column

    /// The column. Built in a view of its own (`OwnReads`): what it reads — the row picked, the mask
    /// layers, the tools — re-makes the column, never the page with its canvas and the window's browser (2.4.0 A2).
    /// Its width and height are the layout's (`DevelopRegions`), never arguments: a window resized moves it and
    /// does not make it again (2026-11-22).
    private var column: some View {
        OwnReads { FilmLabSwitchTiming.measure("column.body") { columnContent } }
    }

    private var columnContent: some View {
        #if DEBUG && SPK_ENGINE
        TransitionMarks.mark("column.body")
        #endif
        // Edit has no tools band (DevelopInspectorParts.swift).
        // The way into the 蒙版 page is one row under the histogram, in both modes; on the page it is the way back
        // (`LayersHead`), and the page is the rest of the column (`layersPageShown`). 摆放 takes the column whole, under the
        // pictures' rows.
        let piece = session.layerPiece
        let arranging = LayersStage.shared.arranging(frame.id)
        // FilmLab: Develop has no tabs of its own (the mode row's 冲洗 · 导出 are its steps), so only Edit has a band.
        let band = showsNavigationBand && !layersPageShown && arranging == nil && navigation.surface != .develop
        let tabs: CGFloat = !band ? 0 : typeSize.isAccessibilitySize ? 60 : 56
        // FilmLab 导出 (the owner, 2026-11-24): the column is only how the photo leaves the app — no histogram, no 蒙版.
        // 个性化's too (2026-11-25).
        let export = exportColumnShown && arranging == nil
        modeSeen.note(filmLabMode)
        if FilmLabColumnProbe.enabled { FilmLabColumnProbe.columnBody(mode: filmLabMode, stockShown: stockPanelShown) }
        return VStack(spacing: 0) {
            // The frame's: it holds its session's histogram while it is shown (`HistogramPanel.holder`), so it is made
            // again with the next frame's session (2.4.0 A2b).
            Group {
                if !export {
                    histogramPanel.fixedSize(horizontal: false, vertical: true)
                        .id(frame.id).filmLabColumnSection(.histogram).filmLabModePart("histogram")
                }
            }
            .animation(FilmLabModeMotion.animation(reduce: reduceMotion), value: filmLabMode)
            // 普通版 (FilmLab): a single photograph has no 蒙版 row (its masks are 专业版's); a double or a pair keeps its own,
            // the way to its pictures. Never greyed with the photograph's controls (`filmLabSourceControls`): the way back
            // works with the original away too.
            Group {
                if !export, !(FeatureFlags.simpleWindow && piece.isSingle) {
                    Group {
                        if arranging == nil {
                            LayersHead(session: session, open: layersPageShown, mode: filmLabMode)
                        } else {
                            VStack(spacing: 0) { LayerPictureRows(session: session, frame: frame); FoldRule() }
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .filmLabColumnSection(.layers).filmLabModePart("layers")
                }
            }
            .animation(FilmLabModeMotion.animation(reduce: reduceMotion), value: filmLabMode)
            Group { if band { navigationBand.frame(height: tabs).filmLabModePart("band") } }
                .animation(FilmLabModeMotion.animation(reduce: reduceMotion), value: filmLabMode)
            Group {
                if let arranging {
                    ArrangeColumn(session: session, frame: frame, pick: arranging).clipped()
                } else {
                    columnPanel
                        .filmLabSourceControls(frame: frame.picture.fileURL, mode: filmLabMode)
                }
            }
            // The panel takes the height the histogram, the 蒙版 row and the band leave (the layout's, not a number).
            // A change of mode (the window's switch): the parts the two modes do not share slide and fade, towards the
            // side the switch moved, and the rest of the column stays (`FilmLabModeTransition.swift`; each mode's panel
            // says so itself in `columnPanel`). Not clipped here: a panel leaving keeps the place it had, which may be above
            // this slot's new top (个性化 → 冲洗: the slot moves down under the histogram and the 蒙版 row at once), and clipped it
            // lost its top half while it faded (seen 2026-11-27). The column clips (`FilmLabModeColumn`); so do the
            // kept panel and 摆放, which are this slot's own.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .filmLabColumnTag("columnPanel")
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .filmLabColumnTag("column")
        .filmLabModeColumn(filmLabMode)
        .filmLabColumnEntrance(columnEntrance, frame: frame.id, mode: filmLabMode, stock: stockPanelShown,
                               layers: !export && !(FeatureFlags.simpleWindow && piece.isSingle), grain: stockPanelShown)
        .layerSheets(session: session, frame: frame)
        // 摆放 is of this picture and this mode: another frame, or Edit, closes it (Done).
        .onChange(of: frame.id) { _, _ in LayersStage.shared.arranging = nil }
        // The photograph is on the page: its mask picked where the 蒙版 page is open on it, 胶片 where it is not.
        .onChange(of: frame.id, initial: true) { _, _ in LayersStage.shared.arrived(session) }
        .onChange(of: navigation.surface) { _, _ in LayersStage.shared.arranging = nil }
    }

    /// The info strip's height on the Mac (`MacInfoStrip`); the filmstrip's place it stands in.
    private static var infoStripHeight: CGFloat {
        MacInfoStrip.height
    }

    /// The strip under the picture: this frame's library row (its exposure, name, rating and label), the
    /// develop's line, or how many pictures the browser has chosen.
    private var macInfoStrip: some View {
        OwnReads { macInfoStripContent }
    }

    private var macInfoStripContent: some View {
        let row = MacLibraryUI.store(model).images.first { $0.develop?.frameID == frame.id }
        let item = row.map(MacInfoStrip.Item.init) ?? MacInfoStrip.Item(name: frame.fileName)
        // 仅显示蒙版 (MASKS-SPEC §6.1): while the picked layer's mask is shown alone, the strip's line says so.
        let line = MaskTools.shared.aloneShown(session) ? (L("Show Mask Alone"), false) : (status.text, status.busy)
        return MacInfoStrip(image: item, chosen: MacLibraryBrowser.shared.selection.count, status: line)
    }

    /// What Export takes on the Mac: the frames chosen in the browser, in the browser's order, and with
    /// fewer than two the open picture (`MacDevelopExport`). The window's filmstrip answers as it did.
    var exportIDs: [LibraryFrame.ID] {
        MacDevelopExport.ids(current: frame.id, model: model)
    }

    /// The column is the 蒙版 page, or a pair's or a double's pictures (`LayerRules.showsPage`), in 冲洗 or 二级调色.
    private var layersPageShown: Bool { !exportColumnShown && session.showsLayersPage }

    /// The mask layer picked on the 蒙版 page, in either mode (MASKS-SPEC §5): nil with 胶片 or a picture picked.
    private var maskPage: LocalLayer? {
        guard FeatureFlags.maskLayers, case .mask = LayerRules.page(session.layerPick, piece: session.layerPiece,
                                                                   mode: navigation.surface == .edit ? .edit : .develop,
                                                                   has: { _ in true }, layers: session.maskLayers) else { return nil }
        return session.chromeMaskLayer
    }

    /// The watermark whose page the column is, in either mode (PRD-8 on the Mac): nil with any other row picked.
    private var watermarkPage: WatermarkPlacement? {
        guard case .watermark = session.layerPick else { return nil }
        return session.pickedMark
    }

    /// The picked watermark wears its handles on the canvas: the arrows and ⌫ are its (`watermarkKeys`), not the
    /// photographs' and the rows'.
    private var watermarkKeysOn: Bool { watermarkPage != nil && session.watermarkSelected && columnShown }

    /// 个性化's and 导出's column: theirs alone, whatever mask was picked in 冲洗 (the Mac's; the touch layout keeps
    /// its own).
    private var exportColumnShown: Bool { finishing && !Self.edgeEverywhere }

    private var columnMayOwnDelete: Bool {
        switch filmLabMode {
        case .edit: AdjustLayout.shared.isOpen(.curve)
        case .develop: navigation.decodeTool == .curve
        default: false
        }
    }

    private var stockPanelShown: Bool {
        !exportColumnShown && watermarkPage == nil && !layersPageShown
            && navigation.surface == .develop && navigation.step == .filmAndPaper && stockStrip != nil
    }

    private var columnPanel: some View {
        let showPersonalize = exportColumnShown && personalizing
        return Color.clear
            .overlay(alignment: .topLeading) {
                FilmLabKeptStockPanel(shown: stockPanelShown, mode: filmLabMode, frameID: frame.id) { activity, visit in
                    if let stockStrip { stockColumn(stockStrip, activity: activity, visit: visit) }
                }
                .equatable()
                // **Kept across frames, not made again for each** (2026-12-22, the owner on an M1 Max: "主要解决下现在
                // 渲染还有卡顿的问题"). With `.id(frame.id)` here (2.7.0) every change of photograph took the whole panel
                // down and built it again — both grids' cards, Decode's sliders and their number fields — where 2.4.0
                // A2b's page hands the kept panel the next frame's strip (`StockPreviewPanel`'s `onChange` of the strip,
                // `FilmLabKeptStockPanel.Memory.modeArrival`). Measured in a parked check copy (Release, M1 Max, two
                // developed A7R5 frames, the frame time lost in the first 0.6 s of a switch): 390-418 ms made again,
                // 283-329 ms kept; with the column's panel left out altogether 150 ms. The window after each of seven
                // switches and edits, read back by the app's own drawing, is the same to the pixel either way.
                // A check copy's `--filmlab-perf-off stockpanelkeep` makes it again, for before and after in one binary.
                .id(FilmLabPerfSwitch.off("stockpanelkeep") ? AnyHashable(frame.id) : AnyHashable(0))
                .clipped()
            }
            .overlay(alignment: .topLeading) {
                FilmLabWarmColumn(shown: showPersonalize, mode: filmLabMode, frameID: frame.id) {
                    FilmLabPersonalizeColumn(session: session, frame: frame, ids: exportIDs, piece: personalizePiece)
                        .modifier(FilmLabBlockMountProbe(tag: "personalize"))
                        .filmLabModeBlock("personalize").filmLabColumnSection(.fallback)
                }
            }
            .overlay(alignment: .topLeading) {
                // The 蒙版 page steps in and out as a mode's panel does (`FilmLabModeMotion.step`).
                Group { if !stockPanelShown && !showPersonalize { modeColumnPanel.filmLabColumnTag("modeColumnPanel") } }
                    .animation(FilmLabModeMotion.animation(reduce: reduceMotion), value: filmLabMode)
                    .animation(FilmLabModeMotion.animation(reduce: reduceMotion), value: layersPageShown)
            }
    }

    private func stockColumn(_ stockStrip: StockStrip, activity: FilmLabStockPanelActivity, visit: Int) -> some View {
        let decode = decodeSection
        return VStack(spacing: 0) {
            if session.edit.filmLocked, FeatureFlags.simpleWindow {
                FilmLabJPEGBasics(session: session, state: $adjustState)
            } else {
            GeometryReader { room in
                ScrollViewReader { reader in
                ScrollView(.vertical) {
                    StockPreviewPanel(session: session, strip: stockStrip, compact: compact, crop: nil,
                                      decode: decode, status: nil, foldable: true,
                                      room: room.size.height, width: room.size.width, panelActivity: activity, panelVisit: visit)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .filmLabColumnTag("keptStock.content")
                }
                .scrollIndicators(.hidden)
                .filmLabColumnTag("keptStock.viewport")
                .filmLabColumnSection(.viewport)
                .task { await FilmLabSectionChecks.focus(in: reader) }
                }
            }
            }
            // Both editions share the piece's grain amount. A VStack reserves its foot; the scroll cannot cover it.
            if !session.edit.filmLocked {   // a JPEG has no film to have a grain
                FilmLabLiveControls { FilmLabSimpleGrain(session: session) }
                    .filmLabColumnTag("simpleGrain").filmLabColumnSection(.grain)
            }
        }
        .filmLabModeHeavyPart()
    }

    @ViewBuilder private var modeColumnPanel: some View {
        if exportColumnShown {
            // The export's choices scroll; its button stays at the column's foot (`FilmLabExportFooter`).
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    panel.frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollIndicators(.hidden)
                FilmLabExportFooter(frameIDs: exportIDs, current: frame.id).filmLabColumnCard()
            }
            .modifier(FilmLabBlockMountProbe(tag: "export"))
            .filmLabModeBlock("export").filmLabColumnSection(.fallback)
        } else if let mark = watermarkPage {
            WatermarkPage(session: session, placement: mark)
        } else if layersPageShown {
            LayersPage(session: session, frame: frame, grading: navigation.surface == .edit)
                .filmLabModeBlock("layers")
        } else if navigation.surface == .develop {
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    panel.frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .scrollIndicators(.hidden)
            .filmLabModeBlock()
        } else {
            // Edit is Adjust — no EngineRouter
            // (its Latitude card, Enlarger and Effects) and no Crop in the column (DevelopInspectorParts.swift).
            columnAdjust.filmLabModeBlock("grade")
        }
    }

    /// Adjust in the column (2026-11-11): small pills for every tool, any number of tools open under them, one
    /// order for both that is dragged into shape, the column scrolling as one, the layout remembered
    /// (`AdjustColumn`). The column's width and room no longer decide anything: it scrolls.
    private var columnAdjust: some View {
        // FilmLab 暗房 (design A): 二级调色's chip tabs over the column (`FilmLabGradeTabs`), each its part of it.
        let tab = FilmLabGradeState.shared.shown(on: session)
        return VStack(spacing: 0) {
            FilmLabGradeTabs(session: session)
            if tab == .local {
                FilmLabLocalHint(piece: session.layerPiece)
                Spacer(minLength: 0)
            } else {
                AdjustColumn(session: session, state: $adjustState, tools: { tab.shows($0) },
                             tail: tab == .effects && Self.gradingHasEffects
                                ? AnyView(VStack(spacing: 0) {
                                    FilmLabFilmFormatSection(session: session, frame: frame)
                                    wideFormatTail
                                }.rowEnabled(session.edit.appliesFilm)) : nil)
            }
        }
    }

    // MARK: keys

    /// The page's keys, read apart (`OwnReads`): a tool lit, a part chosen or a row picked changes which are enabled,
    /// and read in the page's body each re-made the whole page (2.4.0 A2: ~50 ms of SwiftUI's update for a tool's click
    /// on a 45 MP frame, Debug).
    private var keys: some View {
        OwnReads { keysContent }
    }

    @ViewBuilder private var keysContent: some View {
        // no frame changes and no column put away under an inline crop.
        if let pad, inlineCrop == nil {
            // the browser's rows are the page's neighbours, so ← and →
            // walk what the browser shows — the pictures the library has never opened included, made a
            // frame as a click on the row makes one.
            HiddenKeyEquivalent(title: L("Previous photo"), key: .leftArrow,
                                enabled: macPhotoKeysFree && browserNeighbour(-1) != nil && !watermarkKeysOn) {
                if let row = browserNeighbour(-1) { MacDevelopOpening.open(row, store: MacLibraryUI.store(model)) { switchFrame(to: $0) } }
            }
            HiddenKeyEquivalent(title: L("Next photo"), key: .rightArrow,
                                enabled: macPhotoKeysFree && browserNeighbour(1) != nil && !watermarkKeysOn) {
                if let row = browserNeighbour(1) { MacDevelopOpening.open(row, store: MacLibraryUI.store(model)) { switchFrame(to: $0) } }
            }
            // ↑ ↓ walk the 蒙版 page's rows, and stop at its ends (LAYERS-SPEC §7): only where the page, or 摆放 with the
            // pictures' rows over it, is on screen.
            let pageKeys = macPhotoKeysFree && columnShown && !watermarkKeysOn && layersPageShown
            HiddenKeyEquivalent(title: L("Previous Mask"), key: .upArrow, enabled: pageKeys) { stepLayer(-1) }
            HiddenKeyEquivalent(title: L("Next Mask"), key: .downArrow, enabled: pageKeys) { stepLayer(1) }
            // ⌫ removes the picked mask (MASKS-SPEC §8). Held against the Curve panel's Delete Point: that one is
            // registered only while a curve point is chosen on the mode's own column, which is not on screen while the 蒙版
            // page is, and this one only while a mask is picked there; no field is being edited (`macPhotoKeysFree`
            // reads `typing`, which a row being renamed sets).
            // ⌫ also removes the chosen part first (MASKS-SPEC §8): with one chosen, that part; with none, the mask.
            HiddenKeyEquivalent(title: watermarkPage != nil ? L("Delete Watermark") : maskTools.chosenPart != nil ? L("Remove") : L("Delete Mask"),
                                key: .delete, enabled: macPhotoKeysFree && columnShown
                                    && ((maskPage != nil && layersPageShown) || watermarkPage != nil)) {
                // ⌫ with a watermark's row picked takes that watermark (one step; Undo brings it back).
                if let mark = watermarkPage { session.removeWatermark(mark.id) } else { maskTools.delete(session) }
            }
            watermarkKeys
            // Esc, the 蒙版 page's (LAYERS-SPEC §7): what is open or in the hand is put away first, then 返回. A pair's and a
            // double's page the same. Not while 摆放 is open: it is left by its own Cancel or Done, and Esc would throw a move away.
            maskKey(.putDown, enabled: pageKeys && LayersStage.shared.arranging(frame.id) == nil) { escape() }
            if FeatureFlags.maskLayers, LayerRules.takesMasks(session.layerPiece) { maskKeys }
        }
        if LayersStage.shared.arranging(frame.id) != nil {
            HiddenKeyEquivalent(title: L("Done"), key: .return, enabled: !MacLibraryBrowser.shared.typing) { LayersStage.shared.arranging = nil }
        }
    }

    private var maskTools: MaskTools { .shared }

    /// A picked watermark's keys while its handles are on the canvas (Keynote's): the arrows nudge it a point of the
    /// canvas, ⇧ ten. Each press one step. Registered through the window's own plain keys (`MacKeyRegistration`; trap
    /// 32: a field being edited keeps its arrows, `macPhotoKeysFree` reads `typing`), and only while the photographs'
    /// ← → and the rows' ↑ ↓ stand down (`watermarkKeysOn`), so no key has two owners.
    @ViewBuilder private var watermarkKeys: some View {
        let on = macPhotoKeysFree && watermarkKeysOn
        ForEach([(KeyEquivalent.leftArrow, -1.0, 0.0, "Move Left"), (.rightArrow, 1, 0, "Move Right"), (.upArrow, 0, -1, "Move Up"),
                 (.downArrow, 0, 1, "Move Down")], id: \.3) { key, dx, dy, title in
            HiddenKeyEquivalent(title: L(shown: title), key: key, enabled: on) { nudgeMark(dx, dy) }
            HiddenKeyEquivalent(title: L(shown: title), key: key, modifiers: .shift, enabled: on) { nudgeMark(dx * 10, dy * 10) }
        }
    }

    /// The picked watermark moved by (`dx`, `dy`) points of the canvas, kept on it, measured from its nearest corner.
    private func nudgeMark(_ dx: Double, _ dy: Double) {
        guard let p = session.pickedMark else { return }
        session.nudgeWatermark(p.id, points: CGSize(width: dx, height: dy))
    }

    /// The mask tools' plain keys (MASKS-SPEC §8; `MaskKey`, whose specs `mac_shortcuts_selftest` holds): enabled under
    /// `macPhotoKeysFree`'s conditions and not in 个性化 or 导出, which have no masks; `[` `]` `⇧[` `⇧]` only while 画笔 or
    /// 橡皮 is lit, `M` `⌥M` and `E` only with a mask picked. `B` on the mode's own column opens the page with the brush for
    /// a new mask; on the page it takes the brush up for the picked one.
    @ViewBuilder private var maskKeys: some View {
        let free = macPhotoKeysFree && columnShown && !exportColumnShown
        // The edit's layer: the moving one would make the whole page again at every move of a stroke, and the
        // chrome's at its press and lift (2.4.0 A1).
        let picked = free && session.maskPick.flatMap { session.maskLayers?[$0] } != nil
        let brush = free && maskTools.lit?.isBrush == true
        maskKey(.showMask, enabled: picked) { maskTools.alone = false; maskTools.held.toggle() }
        maskKey(.maskAlone, enabled: picked) { maskTools.alone.toggle() }
        maskKey(.brush, enabled: free) {
            if picked { maskTools.light(.brush) } else { LayersStage.shared.begin(.brush, on: session) }
        }
        maskKey(.eraser, enabled: picked) { maskTools.light(.eraser) }
        maskKey(.smaller, enabled: brush) { maskTools.step { $0.smaller() } }
        maskKey(.larger, enabled: brush) { maskTools.step { $0.larger() } }
        maskKey(.softer, enabled: brush) { maskTools.step { $0.softer() } }
        maskKey(.harder, enabled: brush) { maskTools.step { $0.harder() } }
    }

    /// Esc on the 蒙版 page: the open list, the tool in the hand, then the page.
    private func escape() {
        if maskTools.sources != nil { maskTools.sources = nil }
        else if maskTools.lit != nil { maskTools.putDown() }
        else { LayersStage.shared.leave(session) }
    }

    private func maskKey(_ key: MaskKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        MacKeyRegistration(specs: key.specs, title: key.title, enabled: enabled, action: action)
            .frame(width: 0, height: 0).accessibilityHidden(true)
    }

    /// The row `delta` from the picked one; in 摆放, between the pictures being arranged.
    private func stepLayer(_ delta: Int) {
        let rows = LayerRules.rows(session.layerPiece, layers: session.maskLayers, alone: session.alone,
                                   has: { model.library.frame($0) != nil })
        let stage = LayersStage.shared
        if stage.arranging(frame.id) != nil {
            let next = LayerRules.step(session.layerPick, by: delta, in: rows, among: LayerRules.arrangeable)
            session.pick(row: next)
            stage.arranging = .init(frame: frame.id, pick: next)
        } else {
            session.pick(row: LayerRules.step(session.layerPick, by: delta, in: LayerRules.listed(rows)))
        }
    }

    private var macPhotoKeysFree: Bool {
        !MacLibraryBrowser.shared.typing && !MacLibraryBrowser.shared.modal && router.cover == nil
            && router.sheets.isEmpty && MacShellPath.split(router.path).stacked.isEmpty && inlineCrop == nil
    }
    /// The row `step` places from the open picture in the browser's rows, nil past either end.
    private func browserNeighbour(_ step: Int) -> MacImage? {
        let rows = MacLibraryUI.store(model).images
        guard let i = rows.firstIndex(where: { $0.develop?.frameID == frame.id }) else { return nil }
        let j = i + step
        return rows.indices.contains(j) ? rows[j] : nil
    }
}

/// Check-only lifecycle lines are outside the press sampling window, so launch-time remounts are counted too.
/// Attach inside all card/section wrappers: any wrapper replacing its content emits a disappear/appear pair here.
private struct FilmLabBlockMountProbe: ViewModifier {
    let tag: String
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        content
            .onAppear { log("onAppear") }
            .onDisappear { log("onDisappear") }
    }
    private func log(_ event: String) {
        guard FilmLabColumnProbe.enabled else { return }
        FilmLabColumnProbe.entrance("block-mount tag=\(tag) event=\(event) owner=\(owner)", press: CACurrentMediaTime())
    }
}

/// The grip on the line between the column and the picture side, over the whole page: it reads the page's width
/// (the widths the column may take in it) itself, so a window resized re-makes the grip and not the page (2026-11-22).
private struct ColumnWidthGrip: View {
    let splits: PaneDividers

    var body: some View {
        GeometryReader { page in
            let width = splits.column(in: page.size.width)
            DividerGrip(way: .sideways, value: width, range: PaneDividers.columnRange(in: page.size.width),
                        grows: 1, label: L("Column width"),
                        set: { splits.columnWidth = $0 }, ended: { splits.save() })
                .frame(width: DividerGrip.reach, height: page.size.height)
                .position(x: width + 0.5, y: page.size.height / 2)
        }
    }
}

/// A part of a large view built in a view of its own: the observed values `content` reads are this view's to follow,
/// so a change to one of them re-makes this part and not the view that holds it (an `@Observable` read is tracked
/// against the body being evaluated). What the page's column, keys and strip read changes with each row, tool and
/// layer act; the page around them — the canvas, the window's bar and browser — does not (2.4.0 A2).
struct OwnReads<Content: View>: View {
    let content: () -> Content
    init(@ViewBuilder _ content: @escaping () -> Content) { self.content = content }
    var body: some View { content() }
}

