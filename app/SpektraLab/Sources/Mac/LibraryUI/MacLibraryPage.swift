//  MacLibraryPage.swift — the Library on the Mac (design/MAC-LIBRARY-UI.md).
//
//  The navigator sidebar (`MacLibrarySidebar`) at the left, the one wall, the grid (`MacLibraryGrid`),
//  all reading one `MacLibraryData` (`MacLibraryUI.store`). Chosen by `LibraryScreen` in place of the
//  window's wide page on Mac Catalyst; the window's page, and the host's, are as they were.
//  `LibraryScreen`'s dialogs (Remove, the import's Change) stay its own.
//
//  Keys (§5): ← → ↑ ↓ (⇧ extends), Return opens in Develop, ⌘A, Escape, ⌘+ ⌘−, ⌃⌘S the sidebar,
//  ⌥⌘P the viewer, ⌘1 ⌘2 ⌘3 the navigator's tabs, Delete removes the chosen cells (asked first),
//  0–5 rate the chosen pictures (Capture One's keys), ⇧⌘L (the menu's) the Light Table. The header's
//  loupe and a picture's menu put the chosen pictures on the Light Table (2026-10-24).
//
//  Into Develop (2026-10-24): a picture opened among several chosen carries all of them, in the grid's
//  order, and a collection's right click carries its pictures; Develop's filmstrip is then that set
//  (`MacDevelopCarry`), not the whole app library. A lone picture carries itself.

import SwiftUI

struct MacLibraryPage: View {
    @Environment(AppServices.self) private var model
    @Environment(FrameCatalog.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let confirmRemoval: (Set<LibraryFrame.ID>) -> Void
    let openSettings: (SettingsPage?) -> Void
    /// The host's import banner, with its fade: `LibraryScreen.bottom`.
    let importBanner: AnyView

    /// The centre's width as last laid out (grid, line and preview together), for the preview's grip. In a box nothing
    /// observes: as `@State` every step of a window resize would write it and run this page's body again.
    @State private var centre = Room()
    @MainActor private final class Room {
        var width: CGFloat = 0
        var lastPrimary: MacImage?
        let drawing = FilmLabChromeLibraryDrawings()
        let previewSize = FilmLabChromeHold<CGSize>()
    }
    /// The library's two questions and the pair just made live in `MacLibraryActions` (2026-10-26), so the
    /// develop page's browser asks them the same way.
    private var actions: MacLibraryActions { MacLibraryActions.shared }
    private var browser: MacLibraryBrowser { MacLibraryBrowser.shared }

    var body: some View {
        let store = MacLibraryUI.store(model)
        // The flags' files are found through the store's sources (`FilmLabFlags`).
        FilmLabFlags.shared.attach(store)
        // Stable row metadata keeps preview-column refreshes out of the lazy grid; the filter reads live membership flags.
        let visible = FilmLabPerfTour.mark("library page rows") { FilmLabRollFilterState.shared.visibleRows(model.macLibrary, library: library) }
        return presentations(OwnReads { window(store, visible.rows, revision: visible.revision) }, store)
    }

    /// The page's part of the window (`MainWindowLayout`, 2026-10-27): the column and the viewer. The bar,
    /// the browser panel and what they keep (the search, the store's start, the rows' develop column)
    /// are the shell's, mounted once for every mode.
    @ViewBuilder private func window(_ store: any MacLibraryData, _ rows: [MacImage], revision: MacLibraryRowsRevision) -> some View {
        let primary = browser.primary(rows)
        let layout = FilmLabLibraryLayout.shared
        let side = MacMetric.pt(browser.sidebarWidth)
        let full = browser.fullGrid
        FilmLabChromeFold(column: browser.sidebarShown, band: !full && layout.previewShown && primary != nil,
                          willChange: { old, next in
            guard inFront else { return }
            let area = FilmLabPhotosArea.shared
            let foot = (area.libraryFoot?.height ?? 0) / max(1, area.preview?.height ?? 1)
            // The live preview re-fits with its pane; only a photo that is going away needs its drawing kept.
            let holdPhoto = old.band && primary == nil
            let aspect = holdPhoto ? centre.lastPrimary.map { MacRowLayout.aspect(of: $0, library: library, model: model) } : nil
            centre.drawing.prepare(aspect: aspect, foot: foot * (centre.drawing.preview?.bounds.height ?? 0),
                                   losingSelection: primary == nil, fadeOnly: FilmLabSpring.reduced(reduceMotion))
        }) { phase in
            FilmLabChromeLibraryLayout(sidebarWidth: side, share: layout.previewShare,
                                       least: MacMetric.pt(FilmLabLibraryLayout.previewLeast),
                                       gridLeast: MacMetric.pt(FilmLabLibraryLayout.gridLeast), target: phase.target,
                                       fadeOnly: phase.fadeOnly, column: phase.column, preview: phase.band) {
                ZStack {
                    if full {
                        FloatingBrowser(browser: browser, full: true) {
                            ShellBrowserGrid(store: store, rows: model.macLibrary.actionRows,
                                             rowsRevision: model.macLibrary.rowsRevision, inDevelop: false, open: open,
                                             lightTable: { MacLibraryGo.putOnLightTable($0, model: model) }, makePair: makePair,
                                             makeDouble: { actions.makeDouble($0, store: store, model: model) },
                                             confirmRemoval: { actions.ask($0) })
                                .equatable()
                        }
                        .padding(.top, 8)
                    } else {
                        centrePane(rows, revision: revision)
                    }
                }
                .overlay {
                    FilmLabChromeDrawing(drawings: centre.drawing, moving: phase.moving,
                                         gridRows: full ? model.macLibrary.actionRows : rows)
                        .allowsHitTesting(false)
                }
                .transaction {
                    $0.animation = nil
                    if phase.moving { $0.disablesAnimations = true }
                }
                ZStack {
                    if phase.mounted.column { columnPane(store, rows).transition(.identity) }
                }
                .opacity(Double(phase.column))
                .allowsHitTesting(phase.mounted.column).accessibilityHidden(!phase.mounted.column)
                ZStack {
                    if phase.mounted.band && !full { previewPane(store, rows, primary, phase, side: side) }
                }
                .opacity(Double(phase.band))
                .allowsHitTesting(phase.mounted.band).accessibilityHidden(!phase.mounted.band)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { centre.width = $0 }
        }
        .clipped()
        .onAppear { FilmLabChromeFoldProbe.startIfAsked(model) }
        .onChange(of: primary, initial: true) { _, row in
            if let row { centre.lastPrimary = row }
        }
        .background(Theme.well.ignoresSafeArea())
        .background { if inFront && MacShellPath.split(router.path).stacked.isEmpty { keys(rows) } }
        .overlay(alignment: .bottom) {
            if library.importBanner != nil { importBanner.frame(maxWidth: 560) }
        }
    }

    /// 图库 is in front: no develop on the path (`MacShellPath`). Under 冲洗/编辑 this page stays mounted,
    /// hidden, and its keys are not the window's.
    private var inFront: Bool { MacShellPath.develop(router.path) == nil }

    /// What the page presents over its window: the library's two questions, and the pages a cover takes
    /// whole (The import flow, the export page, the catalog move) — each with the app's objects handed on
    /// again, at the interface scale (InterfaceScale.swift, 2026-10-24). Held apart from `window` so the
    /// type checker keeps its head.
    @ViewBuilder private func presentations<V: View>(_ content: V, _ store: any MacLibraryData) -> some View {
        content
            // One page per request (`MacLibraryBrowser.importRequest`), presented once the last page is off
            // the screen (`importPresented`): a new one is a new flow, never the page a Cancel is still
            // taking down, and a page closes only its own request.
            .fullScreenCover(item: Binding(get: { browser.importPresented }, set: { if $0 == nil, let up = browser.importPresented { browser.closeImport(up.id) } })) { request in
                MacImportFlow(store: store, request: request.id) { browser.closeImport(request.id) }
                    .id(request.id)
                    .interfaceScaled(.macPoints)
                    .appEnvironment(model)
            }
            .fullScreenCover(isPresented: Binding(get: { browser.exportAsked }, set: { browser.exportAsked = $0 })) {
                MacExportPage(store: store, images: store.images.filter { browser.selection.contains($0.id) }) { browser.exportAsked = false }
                    .interfaceScaled(.macPoints)
                    .appEnvironment(model)
            }
            // The SpektraLab Library becoming a catalog, once (`MacLibraryMove`, 2026-10-24): offered at
            // the store's start while the app library has frames no catalog took.
            .fullScreenCover(isPresented: Binding(get: { store.move.showsPage }, set: { if !$0 { store.move.dismiss() } })) {
                MacLibraryMovePage(move: store.move)
                    .interfaceScaled(.macPoints)
                    .appEnvironment(model)
            }
            .onChange(of: store.move.showsPage, initial: true) { _, on in browser.moveShown = on }
            // A check's launch (`--filmlab-library-check`): this page driven from the command line.
            .onAppear { FilmLabLibraryCheck.startIfAsked(store: store, library: library) }
            // A project opening: the bar, the sidebar and the photos arrive (`FilmLabLibraryEntrance`, which watches for it).
            .onAppear { FilmLabLibraryEntrance.shared.watch(store: store, router: router) }
            #if DEBUG
            .onAppear { MacLibraryDriver.startIfAsked(model: model, store: store, open: open, makePair: makePair, crop: crop) }
            #endif
    }

    /// The one line between the sidebar and the grid; dragged, the sidebar's own width (220 to 520 Mac points, kept:
    /// `MacLibraryBrowser.sidebarWidth`). The develop page's grip: the resize cursor, a line while the pointer is on it.
    private var wall: some View {
        Rectangle().fill(Theme.wall).frame(width: 1).ignoresSafeArea()
            .overlay {
                DividerGrip(way: .sideways, value: MacMetric.pt(browser.sidebarWidth),
                            range: MacMetric.pt(MacMetric.sidebarRange.lowerBound)...MacMetric.pt(MacMetric.sidebarRange.upperBound),
                            grows: 1, label: L("Sidebar width"),
                            set: { browser.sidebarWidth = $0 * MacMetric.scale },
                            ended: { browser.saveSidebarWidth() })
                    .frame(width: DividerGrip.reach)
                    .accessibilityIdentifier("filmlab.library.sidebar.grip")
            }
    }

    /// 裁剪 while browsing (`MacLibraryGo.crop`).
    private func crop(_ image: MacImage) { MacLibraryGo.crop(image, model: model) }

    /// The library's column: the catalog's tree (the mode row is the window's bar's since 2026-10-27).
    @ViewBuilder private func columnPane(_ store: any MacLibraryData, _ rows: [MacImage]) -> some View {
        MacLibrarySidebar(store: store, browser: browser, rows: rows, openSettings: openSettings, open: open,
                          openCollection: open(collection:))
            .frame(width: MacMetric.pt(browser.sidebarWidth))
            .overlay(alignment: .trailing) { wall }
    }

    /// FilmLab 暗房 (the owner chose design A, 2026-11-23): 图库's centre is the grid itself, filling the room right of the
    /// column — the grid is the browser here, so there is no strip under it (the strip is 冲洗's, 二级调色's and 导出's).
    /// A double click, or Return, opens the picture in 冲洗.
    ///
    /// FilmLab (2026-11-25, the owner: "选择图像后右侧可以阅览照片"): with a photo chosen it is drawn large at the grid's right
    /// (`FilmLabLibraryPreview`), a line between them that is dragged; with none chosen the grid has the width. The
    /// split is a layout over a kept share, so a window resize writes no state here.
    private func centrePane(_ rows: [MacImage], revision: MacLibraryRowsRevision) -> some View {
        let store = MacLibraryUI.store(model)
        return MacLibraryGrid(store: store, browser: browser, rows: rows, rowsRevision: revision, open: open,
                           lightTable: { MacLibraryGo.putOnLightTable($0, model: model) },
                           makePair: makePair,
                           makeDouble: { actions.makeDouble($0, store: store, model: model) },
                           confirmRemoval: confirmRemoval,
                           bar: .slim, sizeSlider: true, viewer: false, crop: crop, previewToggle: true)
                .equatable()
                .background(Theme.well)
                // The grid takes its width at once: its cells are not flown to their new places.
                .transaction { $0.animation = nil }
                .safeAreaInset(edge: .top, spacing: 0) { FilmLabSourceBanner() }
    }

    private func previewPane(_ store: any MacLibraryData, _ rows: [MacImage], _ primary: MacImage?,
                             _ phase: FilmLabChromePhase, side: CGFloat) -> some View {
        HStack(spacing: 0) {
            FilmLabPreviewGrip(room: { centre.width - (browser.sidebarShown ? side : 0) })
            GeometryReader { geo in
                let held = centre.previewSize.proposal(geo.size, holding: false,
                                                       valid: geo.size.width > 0 && geo.size.height > 0)
                FilmLabLibraryPreview(store: store, rows: rows, open: open)
                    .frame(width: held.width, height: held.height)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .overlay {
                        FilmLabChromeDrawing(drawings: centre.drawing, preview: true, moving: phase.moving, row: primary?.id)
                            .allowsHitTesting(false)
                    }
                    .background {
                        if FilmLabChromeFoldProbe.enabled {
                            Color.clear.onChange(of: held, initial: true) { _, _ in FilmLabChromeFoldProbe.request("libraryPreview") }
                        }
                    }
                    .onDisappear { centre.previewSize.reset() }
            }
            .clipped()
        }
        .transaction { $0.animation = nil }
    }

    /// Opens `image` on the edit page (`MacLibraryGo.open`).
    private func open(_ image: MacImage) { MacLibraryGo.open(image, model: model) }

    /// A collection's pictures (as the filters leave them) into Develop, on the chosen one if it is among
    /// them, else the first. A collection over the carry's limit is refused before its rows are read.
    private func open(collection c: MacCollection) {
        let store = MacLibraryUI.store(model)
        if let n = c.imageCount, n > CatalogSourcesStore.carryLimit {
            actions.refusal = MacLibraryError.tooMany.localizedDescription
            return
        }
        Task {
            if store.selectedCollectionID != c.id { await store.select(collection: c.id) }
            await store.loadAll()
            let rows = store.images
            guard let focus = browser.primary(rows) ?? rows.first else { return }
            if filmLabOpenOffline(focus, ids: rows.map(\.id), mode: .develop, model: model) { return }
            FilmLabMotionFlight.open(focus, mode: .develop, model: model) {
                do { try await store.openInDevelop(rows.map(\.id), focus: focus.id) } catch { actions.refusal = error.localizedDescription }
            }
        }
    }

    /// **组成半格组 Make Half-Frame Pair** (the owner, 2026-10-25), from a picture's menu — the flow is
    /// `MacLibraryActions.makePair`, which the develop page's browser offers too (2026-10-26).
    private func makePair(_ images: [MacImage]) {
        actions.makePair(images, store: MacLibraryUI.store(model), model: model)
    }

    /// Buttons drawn nowhere, so a hardware keyboard reaches them (as the window pages do, `HiddenKeyEquivalent`).
    /// The arrows, Return and Delete stand down while a text field has the keyboard.
    private func keys(_ rows: [MacImage]) -> some View {
        let typing = browser.typing || browser.modal || router.cover != nil || !router.sheets.isEmpty || actions.confirmingRemoval || actions.refusal != nil   // a field has the keys, or the import or export page is up
        let step = max(browser.columns, 1)
        return Group {
            HiddenKeyEquivalent(title: L("Previous"), key: .leftArrow, enabled: !typing) { browser.move(-1, extend: false, in: rows) }
            HiddenKeyEquivalent(title: L("Next"), key: .rightArrow, enabled: !typing) { browser.move(1, extend: false, in: rows) }
            HiddenKeyEquivalent(title: L("Up"), key: .upArrow, enabled: !typing) { browser.move(-step, extend: false, in: rows) }
            HiddenKeyEquivalent(title: L("Down"), key: .downArrow, enabled: !typing) { browser.move(step, extend: false, in: rows) }
            HiddenKeyEquivalent(title: L("Previous"), key: .leftArrow, modifiers: .shift, enabled: !typing) { browser.move(-1, extend: true, in: rows) }
            HiddenKeyEquivalent(title: L("Next"), key: .rightArrow, modifiers: .shift, enabled: !typing) { browser.move(1, extend: true, in: rows) }
            HiddenKeyEquivalent(title: L("Up"), key: .upArrow, modifiers: .shift, enabled: !typing) { browser.move(-step, extend: true, in: rows) }
            HiddenKeyEquivalent(title: L("Down"), key: .downArrow, modifiers: .shift, enabled: !typing) { browser.move(step, extend: true, in: rows) }
            HiddenKeyEquivalent(title: L("Open in Develop"), key: .return, enabled: !typing) {
                if let image = browser.primary(rows) { open(image) }
            }
            HiddenKeyEquivalent(title: L("Remove"), key: .delete, enabled: !typing) {
                let chosen = rows.filter { browser.selection.contains($0.id) }
                actions.removeFromSpektraLab(chosen, frames: Set(chosen.compactMap { $0.develop?.frameID }), store: MacLibraryUI.store(model))
            }
            // Esc: while a field is being edited it ends that (the owner, 2026-10-26); while the viewer's loupe is out
            // it puts that away (`MacLoupe`); otherwise it lets the selection go, as it always has.
            HiddenKeyEquivalent(title: L("Select None"), key: .escape, enabled: !typing) {
                if browser.typing { MacKeyFocus.endEditing() }
                else if MacLoupe.shared.isOpen { MacLoupe.shared.close() }
                else { browser.selectNone() }
            }
            HiddenKeyEquivalent(title: L("Larger Thumbnails"), key: "+", modifiers: .command, enabled: !typing) { browser.resize(by: 1.25) }
            HiddenKeyEquivalent(title: L("Larger Thumbnails"), key: "=", modifiers: .command, enabled: !typing) { browser.resize(by: 1.25) }
            HiddenKeyEquivalent(title: L("Smaller Thumbnails"), key: "-", modifiers: .command, enabled: !typing) { browser.resize(by: 1 / 1.25) }
            // ⌥⌘P: 图库's preview at the right; ⌥⌘V remains Paste to All (the strip is ⌘B).
            HiddenKeyEquivalent(title: L("Preview"), key: "p", modifiers: [.command, .option], enabled: !typing) {
                FilmLabLibraryLayout.shared.previewShown.toggle()
            }
            MacShortcutButton(.libraryTab, enabled: !typing) { browser.show(.library) }
            MacShortcutButton(.filtersTab, enabled: !typing) { browser.show(.filters) }
            MacShortcutButton(.infoTab, enabled: !typing) { browser.show(.info) }
            MacShortcutButton(.filters, enabled: !typing) { browser.show(.filters) }
            // The digits (ratings) are the window's (`MainWindowLayout.ratingKeys`): 冲洗 and 编辑 rate too.
        }
        .accessibilityHidden(true)
    }
}
