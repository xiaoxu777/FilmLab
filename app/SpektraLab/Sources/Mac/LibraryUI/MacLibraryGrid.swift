//  MacLibraryGrid.swift — the grid right of the wall (design/MAC-LIBRARY-UI.md §2, §4, §5).
//
//  Capture One's browser, not Photos': one continuous grid with no breaks by day, a header row with the
//  sort, the count ("9,661 images"), the thumbnails' size and a search field. Each row is as tall as its
//  tallest picture at the column's width (2026-10-27, `MacRowLayout`); a picture is never cut; what is
//  set on it (film, rating, colour label) is one small line directly under it.
//  Click selects; ⌘-click and ⇧-click extend; a drag from the space between pictures draws a marquee
//  (Finder's: ⇧ adds, ⌘ toggles); a click on that space chooses nothing (2026-10-25); a double click
//  opens the frame in edit. With the viewer shown
//  (`BrowserViewerSplit`) the grid is a browser at the right of the chosen picture, under the same header.
//  The cells' arithmetic and the marquee (`MacGridLayout`, `MacMarquee`) are shared with the import
//  page's grid (`Sources/Mac/Import`, 2026-10-24).

import SwiftUI
import UIKit

/// What the browser's own bar shows. `.full` is the library's header — sidebar, viewer, loupe, sort,
/// size, search, the count. `.slim` is the develop page's (the owner, 2026-10-26: the shared bar above
/// the window holds those controls there): the count and the search alone.
enum MacBrowserHeader: Equatable { case full, slim, none }

struct MacLibraryGrid: View, Equatable {
    // Actions keep the same page/model owner; row metadata is stable across preview-column refreshes.
    // Internal observation still updates selection, size and each cell independently of this boundary.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.store === b.store && a.browser === b.browser && a.rowsRevision == b.rowsRevision && a.bar == b.bar &&
        a.sizeSlider == b.sizeSlider && a.viewer == b.viewer && a.previewToggle == b.previewToggle
    }

    let store: any MacLibraryData
    let browser: MacLibraryBrowser
    /// The rows the store has loaded, in the query's order.
    let rows: [MacImage]
    let rowsRevision: MacLibraryRowsRevision
    let open: (MacImage) -> Void
    /// The Light Table, with these pictures laid on it (none: as it is).
    let lightTable: ([MacImage]) -> Void
    /// 组成半格组: a half-frame pair of these one or two pictures (`MacLibraryPage.makePair`). Nil where
    /// the page that owns the pair's flow and its refusals is not the one showing the browser.
    var makePair: (([MacImage]) -> Void)? = nil
    /// 合成 › 多重曝光, beside the pair (`MacCombineMenu`); nil where the page does not own its flow.
    var makeDouble: (([MacImage]) -> Void)? = nil
    /// Remove's confirmation, which the library page's own alert asks. Nil: the item is not offered.
    var confirmRemoval: ((Set<LibraryFrame.ID>) -> Void)? = nil
    /// The bar this grid draws itself (`MacBrowserHeader`).
    var bar: MacBrowserHeader = .full
    /// The thumbnails' size in a slim header — the library's floating panel has it, the develop page's
    /// does not (the owner, 2026-10-27: the panel's header is "count · selected · search, and in 图库 the
    /// thumbnail-size slider").
    var sizeSlider = false
    /// Whether the grid draws the viewer and its browser split itself. The pages now stand the viewer and
    /// the floating panel themselves (`WindowToolbar`, `FloatingBrowser`), so neither draws them twice.
    var viewer = true
    /// 裁剪 on a picture — the page's own way to it (the owner, 2026-10-26: it works while browsing).
    /// Nil: the bar shows no Crop.
    var crop: ((MacImage) -> Void)? = nil
    /// 图库's own grid: its slim header carries the switch for the preview at the right (`FilmLabLibraryPreview`).
    var previewToggle = false

    @Environment(AppRouter.self) private var router
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    @FocusState private var searching: Bool
    /// The last click, for a double click: which cell, and when.
    @State private var geometryCache = MacLibraryGeometryCache()
    @State private var menuCache = MacLibraryMenuCache()
    @State private var lastClick: (id: MacImage.ID, at: Date)?
    /// A marquee being drawn, in the grid's own space.
    @State private var marquee: MacMarquee?
    /// Why *New Catalog…* on the empty library did not make one.
    @State private var notMade: String?

    var body: some View {
        let _ = FilmLabPerfTour.mark("grid menu index") { menuCache.rowsChanged(rows, revision: rowsRevision) }
        VStack(spacing: 0) {
            switch bar {
            case .full: header
            case .slim: slimHeader
            case .none: EmptyView()
            }
            if bar != .none { Rectangle().fill(Theme.wall).frame(height: 1) }
            if viewer, browser.viewerShown {
                HStack(spacing: 0) {
                    BrowserViewerSplit(image: browser.primary(rows), open: open, chosen: browser.selection.count)
                    MacBrowserSplit(browser: browser) { content }
                }
            } else {
                content
            }
        }
        .onChange(of: searching) { _, on in browser.typing = on }
        .background {
            // A full-grid browser is in front of the develop page's layer keys.
            if browser.fullGrid, !FilmLabHome.shared.shown {
                HiddenKeyEquivalent(title: L("Remove"), key: .delete,
                                    enabled: !browser.typing && !browser.modal && router.cover == nil && router.sheets.isEmpty
                                        && MacShellPath.split(router.path).stacked.isEmpty && !MacLibraryActions.shared.confirmingRemoval) {
                    let chosen = rows.filter { browser.selection.contains($0.id) }
                    MacLibraryActions.shared.removeFromSpektraLab(chosen, frames: Set(chosen.compactMap { $0.develop?.frameID }), store: store)
                }
            }
        }
    }

    /// The floating panel's header (`MacBrowserHeader.slim`): the count and what is chosen, the
    /// thumbnails' size where `sizeSlider` asks for it, and the search — one line at the window bar's
    /// rhythm (22 pt controls, 12 pt type, the bar's inset). Nothing is cut short: what the panel's width
    /// cannot hold is left off whole, measured in the pass that draws it — the size slider first, then
    /// "N selected"; the count and the search (at its least) stay.
    private var slimHeader: some View {
        GeometryReader { geo in
            let fit = slimFit(width: geo.size.width - MacMetric.pt(12) * 2)
            HStack(spacing: MacMetric.pt(8)) {
                countLine(alwaysSelection: true, showsSelection: fit.selection)
                Spacer(minLength: 0)
                if fit.sort { MacSortControls(store: store) }
                if fit.slider { sizeControl }
                searchField
                if previewToggle { FilmLabPreviewToggle() }
            }
            .padding(.horizontal, MacMetric.pt(12))
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: MacMetric.pt(MacMetric.panelHeader))
        .filmLabArrive(5)
    }

    /// Which of the header's parts fit in `width` (this page's points).
    private func slimFit(width: CGFloat) -> (sort: Bool, slider: Bool, selection: Bool) {
        func w(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight) -> CGFloat {
            ceil((s as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size / MacMetric.scale, weight: weight)]).width)
        }
        let gap = MacMetric.pt(8)
        let count = w(countText, 13, .semibold)
        let picked = w(L("\(browser.selection.count.formatted()) selected"), 12, .regular) + MacMetric.pt(6)
        let search = MacMetric.pt(90)
        let slider = MacMetric.pt(70 + 5 * 2) + w("", 9, .regular) + MacMetric.pt(9 + 13)
        // The size slider first, the count of what is chosen second (the owner, 2026-10-26: the cells are
        // the slider's squares in 冲洗/编辑 too): at 1100 × 700 the panel holds the count, the slider and
        // the search, and "N selected" — which the picture's own frames and the info strip already say —
        // is the part that goes. Both are whole or absent; neither is drawn cut.
        // The order (the owner, 2026-10-27: the sort belongs here too, kept in step with the bar's) goes
        // before the slider and the count of what is chosen.
        let sortLabelWidth = w(MacWords.sort(store.query.sort), 12, .medium)
        let sortChromeWidth = MacMetric.pt(56)
        let sort = sortLabelWidth + sortChromeWidth
        var room = width - count - gap - search - (previewToggle ? MacMetric.pt(24) + gap : 0)
        let sorts = room >= sort + gap
        if sorts { room -= sort + gap }
        let fits = sizeSlider && room >= slider + gap
        if fits { room -= slider + gap }
        let selection = browser.selection.count > 0 && room >= picked
        return (sorts, fits, selection)
    }

    /// The thumbnails' size (`trailingControls`, alone).
    private var sizeControl: some View {
        @Bindable var browser = browser
        return HStack(spacing: MacMetric.pt(5)) {
            Image(systemName: "photo").font(MacMetric.font(9)).foregroundStyle(Theme.dim)
            Slider(value: $browser.cell, in: MacMetric.cellRange)
                .frame(width: MacMetric.pt(70))
                .controlSize(.mini)
                .accessibilityLabel(L("Thumbnail Size"))
            Image(systemName: "photo").font(MacMetric.font(13)).foregroundStyle(Theme.dim)
        }
        .fixedSize()
    }

    // MARK: the header

    private var header: some View {
        // The count sits in the middle of the header whatever the two sides hold: each side takes an equal
        // share of what is left around it.
        return HStack(spacing: MacMetric.pt(8)) {
            HStack(spacing: MacMetric.pt(8)) { leadingControls }
                .frame(maxWidth: .infinity, alignment: .leading)
            countLine()
                .layoutPriority(1)
            HStack(spacing: MacMetric.pt(8)) { trailingControls }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, MacMetric.pt(10))
        .frame(height: MacMetric.pt(MacMetric.gridHeader))
        .background(Theme.panel)
    }

    /// The sidebar, the viewer, the sort and its direction.
    @ViewBuilder private var leadingControls: some View {
        // The window's one group (`MacSharedControls`, the owner, 2026-10-26): the same view the develop
        // page's picture bar wears, in the place it has stood since 2026-10-23.
        let picture = browser.primary(rows)
        MacSharedControls(store: store, browser: browser, columnShown: browser.sidebarShown,
                          toggleColumn: { browser.sidebarShown.toggle() },
                          lightTable: lightTable,
                          fullGrid: { browser.fullGrid.toggle() },
                          crop: crop.map { crop in { if let picture { crop(picture) } } },
                          cropEnabled: picture != nil)
    }

    /// The thumbnails' size and the search field.
    @ViewBuilder private var trailingControls: some View {
        @Bindable var browser = browser
        HStack(spacing: MacMetric.pt(5)) {
            Image(systemName: "photo").font(MacMetric.font(9)).foregroundStyle(Theme.dim)
            Slider(value: $browser.cell, in: MacMetric.cellRange)
                .frame(width: MacMetric.pt(100))
                .controlSize(.mini)
                .accessibilityLabel(L("Thumbnail Size"))
            Image(systemName: "photo").font(MacMetric.font(13)).foregroundStyle(Theme.dim)
        }
        searchField
    }

    /// "9,661 images"; with a filter, "312 of 9,661 images".
    private var countText: String {
        let total = store.total
        let all = store.tree.find(store.selectedCollectionID)?.imageCount ?? total
        return store.query.isFiltered && all != total ? L("\(total.formatted()) of \(all.formatted()) images")
                                                      : L("\(total.formatted()) images")
    }

    /// The count and how many are chosen. `alwaysSelection`: the panel says "1 selected" too, where the
    /// batch it will export is one picture; `showsSelection`: whether there is room to say it at all.
    private func countLine(alwaysSelection: Bool = false, showsSelection: Bool = true) -> some View {
        let picked = browser.selection.count
        return HStack(spacing: MacMetric.pt(6)) {
            Text(countText).font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.text)
            if showsSelection, picked > (alwaysSelection ? 0 : 1) {
                Text(L("\(picked.formatted()) selected")).font(MacMetric.font(12)).foregroundStyle(Theme.dim)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var searchField: some View {
        @Bindable var browser = browser
        return HStack(spacing: MacMetric.pt(4)) {
            Image(systemName: "magnifyingglass").font(MacMetric.font(11)).foregroundStyle(Theme.dim)
            TextField(L("Search"), text: $browser.search)
                .font(MacMetric.font(12))
                .textFieldStyle(.plain)
                .focused($searching)
                .onSubmit { searching = false }          // Return: the text is kept, the field lets go
                .onKeyPress(.escape) { searching = false; return .handled }   // Esc: the same, as a Mac's field
                .onChange(of: MacKeyFocus.shared.pulse) { _, _ in searching = false }   // a click outside
            if !browser.search.isEmpty {
                Button { browser.search = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(MacMetric.font(11)).foregroundStyle(Theme.dim)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("Clear"))
            }
        }
        .padding(.horizontal, MacMetric.pt(7))
        .frame(minWidth: MacMetric.pt(90), idealWidth: MacMetric.pt(170), maxWidth: MacMetric.pt(170))
        .frame(height: MacMetric.pt(22))
        .background(Theme.card, in: RoundedRectangle(cornerRadius: MacMetric.pt(11), style: .continuous))
    }

    // MARK: the grid

    private var content: some View {
        // Empty/loading is an overlay: row refreshes never replace the native scroll view.
        grid.overlay { if rows.isEmpty { emptyContent } }
    }

    @ViewBuilder private var emptyContent: some View {
        VStack(spacing: MacMetric.pt(8)) {
            if let working = store.activity.working {
                ProgressView().controlSize(.small)
                Text(L(shown: working)).font(MacMetric.font(13)).foregroundStyle(Theme.dim)
            } else if let problem = store.activity.problem {
                Text(L("This library cannot be shown")).font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.text)
                Text(L(shown: problem)).font(MacMetric.font(12)).foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            } else if store.sources.isEmpty {
                // No catalog yet (2026-10-24: the SpektraLab Library is the person's catalogs).
                // FilmLab: a folder first. It is read where it is (nothing is copied or moved), so a card's
                // or a disk's folder of 3FR files is open in one step; a catalog stays the second way in.
                Text(L("Import your first photos")).font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.text)
                Text(L("Put the camera's card in this Mac and choose its folder of photos. Each import becomes a project here, like a roll of film."))
                    .font(MacMetric.font(12)).foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                // FilmLab's import: copied to the photo folder, or opened where it is (`FilmLabImport`).
                Button(L("Import Photos…")) {
                    FilmLabImport.shared.importPhotos(store: store, router: router)
                }
                .font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.accent).buttonStyle(.plain)
                Button(L("New Catalog…")) { Task { notMade = await MacCatalogActions.newCatalog(store) } }
                    .font(MacMetric.font(12)).foregroundStyle(Theme.dim).buttonStyle(.plain)
                if let notMade {
                    Text(L(shown: notMade)).font(MacMetric.font(12)).foregroundStyle(Theme.danger)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            } else if store.query.isFiltered {
                Text(L("No image matches the filters.")).font(MacMetric.font(13)).foregroundStyle(Theme.dim)
                Button(L("Clear Filters")) { browser.search = ""; change { $0 = $0.cleared } }
                    .font(MacMetric.font(12, .medium)).foregroundStyle(Theme.accent).buttonStyle(.plain)
            } else {
                Text(L("No images in this collection.")).font(MacMetric.font(13)).foregroundStyle(Theme.dim)
            }
        }
        .padding(MacMetric.pt(24))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }


    /// The browser's cells (the owner, 2026-10-26: "each image, no matter what its aspect ratio is,
    /// occupies one square space and is always centred in that square, and its size is adjusted using the
    /// current slider"): every cell is the slider's square, the picture fitted inside it and centred both
    /// ways, and the dot · ★ · tag on one fixed-height line under it (`MacRowLayout`, `MacBrowserCell`) —
    /// so every row is the same height and the grid does not jump about when a portrait follows a
    /// landscape. The arithmetic, not hit-testing, answers the marquee and the empty click.
    private var grid: some View {
        GeometryReader { geo in
            let layout = FilmLabPerfTour.mark("library grid geometry") { geometryCache.layout(width: geo.size.width, cell: browser.cell, rows: rows, revision: rowsRevision, library: library, model: model) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: layout.spacing) {
                        ForEach(0..<layout.rowCount, id: \.self) { r in
                            MacGridRow(cell: CGSize(width: layout.cellWidth, height: layout.cellHeight), spacing: layout.spacing) {
                                ForEach(layout.indices(ofRow: r), id: \.self) { i in
                                    cell(rows[i], i, layout)
                                }
                            }
                            // Both sides fixed: the lazy stack sizes a row from these numbers alone and never measures its
                            // cells' content (badge lines, chips) — it did, for rows above the view too, on every placement
                            // pass, which stuttered scrolling through a previewed folder of 2,053 (perf5, item 37).
                            .frame(width: layout.rowWidth, height: layout.cellHeight, alignment: .topLeading)
                            .id(MacRowLayout.RowID(r))
                        }
                    }
                    .padding(.horizontal, layout.edge)
                    .padding(.vertical, layout.edge)
                    // The space under the last row is the grid's too: a marquee starts there, as in Finder.
                    .frame(minHeight: geo.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .macMarquee { state, point, flags in
                        if MacMarquee.drive(&marquee, state, point, flags, layout: layout, rows: rows, browser: browser) { searching = false }
                    }
                    .modifier(MacEmptyClick(layout: layout) { searching = false; browser.selectNone() })
                    .overlay(alignment: .topLeading) { MacMarquee.drawn(marquee) }
                    .overlay(alignment: .top) { Color.clear.frame(height: 0).id("library.scroll.top") }
                    .padding(.bottom, MacMetric.pt(24))
                    .background { if MacPerfProbe.enabled || FilmLabPerfTour.enabled { MacPerfGridAnchor() } }
                }
                .scrollIndicators(.automatic)
                .background(Theme.well)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { rect in
                    if bar == .slim, previewToggle { FilmLabPhotosArea.shared.set(rect) }
                }
                .onDisappear { if bar == .slim, previewToggle { FilmLabPhotosArea.shared.set(nil) } }
                .onChange(of: browser.scrollTarget) { _, id in
                    guard let id else { return }
                    if let i = rows.firstIndex(where: { $0.id == id }) { proxy.scrollTo(MacRowLayout.RowID(i / layout.columns)) }
                    browser.scrollTarget = nil
                }
                // Only an actual source/query change resets scrolling; preview refreshes retain it.
                .onChange(of: store.selectedSourceID) { _, _ in proxy.scrollTo("library.scroll.top", anchor: .top) }
                .onChange(of: store.selectedCollectionID) { _, _ in proxy.scrollTo("library.scroll.top", anchor: .top) }
                .onChange(of: store.query) { _, _ in proxy.scrollTo("library.scroll.top", anchor: .top) }
                .onAppear {
                    browser.columns = layout.columns
                    // FilmLab (2026-11-24): a grid made again (the hidden page under 冲洗 is taken out while the window
                    // is resized, `ShellContent`; a new quick filter, below) opens on the photo in focus, not at the top —
                    // or, the focus filtered out, on the first chosen photo still shown (`MacFilterScroll.landing`).
                    if let id = MacFilterScroll.landing(rows: rows.lazy.map(\.id), focus: browser.focus, selection: browser.selection),
                       let i = rows.firstIndex(where: { $0.id == id }) {
                        proxy.scrollTo(MacRowLayout.RowID(i / max(layout.columns, 1)), anchor: .center)
                    }
                }
                .onChange(of: layout.columns) { _, n in browser.columns = n }
            }
            // The roll's quick filters (留用, 不要, 精选, the dots, 隐藏不要的) narrow the rows after the store, so the
            // resets above never saw them: the old offset outlived the shorter list and the grid looked empty (the
            // owner, 2026-12-21). `scrollTo` could not undo it (SwiftUI kept its offset), so a new filter is a new
            // scroll view, at the top, then `.onAppear` above (`MacFilterScroll`).
            .id(FilmLabRollFilterState.shared.scrollScope(rowsRevision))
        }
        .onAppear { MacPerfProbe.shared?.gridLifecycle("gridMounted") }
        .onDisappear { MacPerfProbe.shared?.gridLifecycle("gridUnmounted") }
    }

    /// One picture of a row: its square, the picture fitted and centred in it, and the line under it.
    private func cell(_ image: MacImage, _ i: Int, _ layout: MacRowLayout) -> some View {
        MacLibraryMeasuredCell(image: image, index: i, layout: layout, selected: browser.selection.contains(image.id),
                       focused: browser.focus == image.id && browser.selection.count > 1,
                       flagTargets: { FilmLabFlagTargets.of(image, in: FilmLabRollFilterState.shared.apply(store.images, library: library)) })
            .equatable()
            // A project opening: the photos float in one by one (`FilmLabLibraryEntrance`); at any other time, nothing.
            .filmLabArrive(cell: i)
            // The store pages its rows: the next page when the last one shows.
            .onAppear { if image.id == rows.last?.id, store.hasMore { Task { await store.loadMore() } } }
            .modifier(MacClick { flags in click(image, flags) })
            .contextMenu { MacLibraryMenuContents { menu(image) } }
            #if DEBUG
            .modifier(MacCellFrameProbe(id: image.id))
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(image.fileName)
            .accessibilityAddTraits(browser.selection.contains(image.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { open(image) }
            .accessibilityIdentifier("mac.library.cell")
            .frame(width: layout.cellWidth, height: layout.cellHeight, alignment: .top)
    }

    private func click(_ image: MacImage, _ flags: UIKeyModifierFlags) {
        let command = flags.contains(.command), shift = flags.contains(.shift)
        let now = Date()
        // A second click on the same cell within the system's double-click time: open it.
        if !command, !shift, let last = lastClick, last.id == image.id, now.timeIntervalSince(last.at) < 0.5 {
            lastClick = nil
            open(image)
            return
        }
        lastClick = (image.id, now)
        searching = false
        browser.click(image.id, command: command, shift: shift, in: rows)
    }

    /// The store's query, changed and applied.
    private func change(_ edit: (inout MacImageQuery) -> Void) {
        var q = store.query
        edit(&q)
        Task { await store.apply(q) }
    }

    /// The frame's menu: the window menu's actions through the same router. On a cell among several chosen,
    /// Export, Favourite and Remove are for all the chosen frames.
    @ViewBuilder private func menu(_ image: MacImage) -> some View {
        let many = browser.selection.contains(image.id) && browser.selection.count > 1
        let context = menuCache.context(image, many: many, browser: browser, library: library, model: model, store: store)
        let chosen = context.chosen, frames = context.frames
        Button { open(image) } label: { Label(L("Open in Develop"), systemImage: "slider.horizontal.3") }
        Button { lightTable(chosen) } label: { Label(L("Put on Light Table"), systemImage: "rectangle.on.rectangle") }
        // 旗标: 留用 · 不要 · 取消旗标, for the chosen pictures (`FilmLabFlags`).
        FilmLabFlagItems(images: chosen)
        // A half-frame pair of the one or two chosen photographs (the owner, 2026-10-25): two fill its holes;
        // one asks for the second, as the window library's Pair does. A pair is not a frame of another pair.
        // Not offered where the page showing the browser does not own the pair's flow and its refusals.
        if let makePair {
            // 合成 (PRD-D §3.6): the double exposure and the pair under one name, of the pictures in the order
            // they were picked (`MacLibraryBrowser.picked`).
            let picked = context.picked
            Menu {
                MacCombineItems(chosen: picked, makeDouble: makeDouble, makePair: makePair)
            } label: { Label(L("Combine"), systemImage: "square.2.layers.3d") }
        }
        if let id = image.develop?.frameID, library.containsFrame(id) {
            Button { router.present(.info(id)) } label: { Label(L("Info"), systemImage: "info.circle") }
            Divider()
            Button { router.present(.export(frames)) } label: {
                Label(frames.count > 1 ? L("Export \(frames.count)") : L("Export"), systemImage: "square.and.arrow.up")
            }
            Button { router.present(.copySettings(id)) } label: { Label(L("Copy Settings"), systemImage: "square.on.square") }
            // 编辑历史 (PRD-F §4): one picture's history; not offered for several, whose histories are each their own.
            if !many {
                Button { router.present(.history(id)) } label: { Label(L("Edit History…"), systemImage: "clock.arrow.circlepath") }
                    .accessibilityIdentifier("library.menu.history")
            }
            pasteItem(chosen)
            // Previews of an edit they no longer have, made again (a Stop, or the app quit mid-way). Which
            // of them are owed is asked when it is pressed (`developPreviews`): a menu is built with its cell,
            // on every render, and a stamp per chosen frame there was hundreds per render after ⌘A.
            if context.canDevelop {
                Button { MacLibraryActions.shared.developPreviews(of: frames, model: model) } label: {
                    Label(frames.count > 1 ? L("Develop Previews") : L("Develop Preview"), systemImage: "arrow.triangle.2.circlepath")
                }
            }
            let favourite = context.favourite
            Button {
                for f in frames { library.update(f) { $0.isFavourite = !favourite } }
            } label: {
                Label(favourite ? L("Unfavourite") : L("Favourite"), systemImage: favourite ? "heart.slash" : "heart")
            }
        } else {
            // Never opened: nothing to copy yet, but a paste makes its frame (`MacLibraryActions.pasteSettings`).
            Divider()
            pasteItem(chosen)
        }
        // 从 SpektraLab 中移除 for every picture, edited or not: it goes into its source's 回收站 (an edited
        // one's frame asked about first, `MacLibraryActions.removeFromSpektraLab`). In 回收站, and only
        // there, 放回 and 移到废纸篓 instead. Offered where the page has the library's dialogs.
        if confirmRemoval != nil {
            let actions = MacLibraryActions.shared
            Divider()
            if image.isTrashed || store.tree.find(store.selectedCollectionID)?.kind == .trash {
                Button { actions.putBack(chosen, store: store) } label: { Label(L("Put Back"), systemImage: "arrow.uturn.backward") }
                Button(role: .destructive) { actions.askDiscard(chosen, store: store) } label: {
                    Label(L("Move to Trash"), systemImage: "trash")
                }
            } else {
                // Capture One's own pictures with nothing of SpektraLab's: greyed, the reason under it (2026-11-16).
                let made = context.existing
                let refused = context.removeRefusal
                Button(role: .destructive) {
                    actions.removeFromSpektraLab(chosen, frames: made, store: store)
                } label: { Label(L("Remove from SpektraLab"), systemImage: "trash") }
                .disabled(refused != nil)
                if let refused { Text(refused) }
            }
        }
    }

    /// 粘贴设置 beside 拷贝设置 (the owner, 2026-11-05: the menu had Copy and never Paste): onto every chosen
    /// picture when the cell is one of several chosen, as Export is; greyed with nothing copied.
    @ViewBuilder private func pasteItem(_ chosen: [MacImage]) -> some View {
        Button { MacLibraryActions.shared.pasteSettings(onto: chosen, store: store, model: model) } label: {
            Label(chosen.count > 1 ? L("Paste Settings to \(chosen.count)") : L("Paste Settings"), systemImage: "doc.on.clipboard")
        }
        .disabled(library.clipboard == nil)
    }
}

/// One cell: the picture fitted in a square, and under it what is set on it.
struct MacGridCell: View {
    let image: MacImage
    let side: CGFloat
    let selected: Bool
    /// The cell the keys move from, among several chosen.
    var focused = false
    var frameBorder: ExportRecipe.FrameBorder? = nil
    var exportFrameID: LibraryFrame.ID? = nil
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model

    /// The picture's margin in its cell, and the badge line under it (the marquee's arithmetic reads them).
    static var inset: CGFloat { MacMetric.pt(6) }
    static var badges: CGFloat { MacMetric.pt(14) }
    private var inset: CGFloat { Self.inset }
    private var badges: CGFloat { Self.badges }

    var body: some View {
        let box = CGSize(width: side - inset * 2, height: side - inset * 2 - badges)
        VStack(spacing: 0) {
            picture(in: box)
                .opacity(FilmLabSourceStatus.shared.isOffline(image.url) ? 0.6 : 1)
                .frame(width: box.width, height: box.height)
            badgeLine.frame(height: badges)
        }
        .padding(inset)
        .frame(width: side, height: side)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: MacMetric.pt(4), style: .continuous).fill(Theme.card)
                    .overlay(RoundedRectangle(cornerRadius: MacMetric.pt(4), style: .continuous)
                        .strokeBorder(Theme.selectionFrame, lineWidth: focused ? 2 : 1.5))
            }
        }
        .contentShape(Rectangle())
    }

    /// A picture opened in Develop is drawn as its frame (its develop); any other by its file's embedded preview.
    @ViewBuilder private func picture(in box: CGSize) -> some View {
        if FilmLabSourceStatus.shared.isOffline(image.url), let frame = library.frame(image.develop?.frameID) {
            FilmLabOfflinePicture(frame: frame)
        } else if let id = (frameBorder?.enabled == true ? exportFrameID : nil) ?? image.develop?.frameID,
                  let kept = library.frame(id) {
                let frame = MacShownFrame.of(kept, model: model)
                let a = MacShownFrame.aspect(frame)
                let fit = box.width / box.height > a ? CGSize(width: box.height * a, height: box.height)
                                                     : CGSize(width: box.width, height: box.width / a)
                let paper = FilmLabFramePreviewFit(border: frameBorder, aspect: a, box: box, bare: fit)
                FrameView(frame: frame, pointSize: max(fit.width, fit.height), contentMode: .fit)
                    .frame(width: paper.picture.width, height: paper.picture.height)
                    .overlay { MacDevelopVeil(frame: frame, ring: MacMetric.pt(18)) }
                    .padding(paper.inset)
                    .background(paper.colour)
        } else {
            MacFileThumb(url: image.url, box: box)
        }
    }

    private var badgeLine: some View { MacBadgeLine(image: image) }
}

/// Only what is set, each in a place of its own so one never moves or covers another: the film's round
/// dot at the left, the rating's stars in the middle, the colour label (a square, never read as a film)
/// and an original that is away at the right. One line, `MacGridCell.badges` tall.
struct MacBadgeLine: View {
    let image: MacImage
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        // Let the rating shrink as a whole when the cell is narrow.
        ViewThatFits(in: .horizontal) {
            row(compactStars: false)
            row(compactStars: true)
        }
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityHidden(true)
    }

    private func row(compactStars: Bool) -> some View {
        let stale = image.develop.flatMap { library.presentationFrame($0.frameID) }
            .map { MacPreviewStaleness.outOfDate($0, model: model) } ?? false
        let stars = compactStars ? (image.rating > 0 ? "★\(image.rating)" : "") : "five separate stars"
        let keys = ["left|\(stale)", "stars|\(stars)", "right|\(image.colorLabel?.rawValue ?? 0)|\(image.isOffline)"]
            .map { MacBadgeIntrinsicKey(text: $0, fontSize: 9 / MacMetric.scale, displayScale: displayScale) }
        return MacBadgeRow(gap: MacMetric.pt(4), intrinsicKeys: keys) {
            HStack(spacing: MacMetric.pt(4)) {
                if stale {
                    Image(systemName: "arrow.triangle.2.circlepath").font(MacMetric.font(9)).foregroundStyle(Theme.secondaryText)
                }
            }
            .fixedSize()
            // FilmLab 暗房 (design A): five stars, the rated ones amber, so a rating is a click away and read at a glance.
            if compactStars {
                Text(image.rating > 0 ? "★\(image.rating)" : "")
                    .font(MacMetric.font(9)).foregroundStyle(Theme.accent)
                    .fixedSize()
            } else {
                HStack(spacing: MacMetric.pt(1)) {
                    ForEach(1...5, id: \.self) { n in
                        Text("★").font(MacMetric.font(9))
                            .foregroundStyle(n <= image.rating ? Theme.accent : Theme.starOff)
                    }
                }
                .fixedSize()
            }
            HStack(spacing: MacMetric.pt(4)) {
                MacColorTag(label: image.colorLabel)
                if image.isOffline || FilmLabSourceStatus.shared.isOffline(image.url) {
                    Image(systemName: "externaldrive.badge.xmark").font(MacMetric.font(9)).foregroundStyle(Theme.danger)
                }
            }
            .fixedSize()
        }
    }
}

/// The badge line's three parts — what is at the left, the rating, what is at the right — laid out so that none covers
/// another: the rating in the middle of the line where it clears both sides (as it always was), else in the middle of
/// the room between them. Its ideal width is the least that holds all three apart, so `ViewThatFits` can tell when a
/// line does not hold them and take a shorter form.
/// A grid row: its cells side by side, each offered exactly its fixed square-and-line size, once, and the row as wide
/// and tall as the arithmetic says. An `HStack` here asked every cell several sizes on each pass (its flexible sharing),
/// so no cell's measurement stayed cached and each pass re-measured every badge line — on a previewed folder of 2,053
/// that froze scrolling for a second at a time (perf5, item 37).
struct MacGridRow: Layout {
    let cell: CGSize
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let n = CGFloat(subviews.count)
        return CGSize(width: proposal.width ?? (n * cell.width + max(n - 1, 0) * spacing), height: cell.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offer = ProposedViewSize(cell)
        for (i, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(i) * (cell.width + spacing), y: bounds.minY),
                          anchor: .topLeading, proposal: offer)
        }
    }
}

struct MacBadgeIntrinsicKey: Hashable, Sendable {
    var text: String
    var fontSize: CGFloat
    var displayScale: CGFloat
}

/// Layout can rebuild its local cache without remeasuring identical badge text. Keep SwiftUI's
/// exact intrinsic sizes, including symbol/HStack spacing; the lock protects this bounded dictionary.
private final class MacBadgeIntrinsicSizes: @unchecked Sendable {
    static let shared = MacBadgeIntrinsicSizes()
    private let lock = NSLock()
    private var sizes: [MacBadgeIntrinsicKey: CGSize] = [:]
    func size(_ key: MacBadgeIntrinsicKey, measure: () -> CGSize) -> CGSize {
        lock.lock(); let kept = sizes[key]; lock.unlock()
        if let kept { return kept }
        let size = measure() // Never enter SwiftUI layout with the cache lock held.
        lock.lock()
        if sizes.count >= 2048 { sizes.removeAll(keepingCapacity: true) }
        sizes[key] = size
        lock.unlock()
        return size
    }
}

struct MacBadgeRow: Layout {
    /// The least room between two parts (`MacMetric.pt(4)`, the line's own spacing).
    let gap: CGFloat
    let intrinsicKeys: [MacBadgeIntrinsicKey]

    struct Cache { var keys: [MacBadgeIntrinsicKey]; var sizes: [CGSize] }
    func makeCache(subviews: Subviews) -> Cache {
        Cache(keys: intrinsicKeys, sizes: subviews.enumerated().map { i, subview in
            guard intrinsicKeys.indices.contains(i) else { return subview.sizeThatFits(.unspecified) }
            return MacBadgeIntrinsicSizes.shared.size(intrinsicKeys[i]) { subview.sizeThatFits(.unspecified) }
        })
    }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = makeCache(subviews: subviews) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if cache.keys != intrinsicKeys { cache = makeCache(subviews: subviews) }
        let w = cache.sizes.map(\.width)
        let height = cache.sizes.map(\.height).max() ?? 0
        let middle = w.count > 1 ? w[1] : 0
        let least = w.reduce(0, +) + (middle > 0 ? gap * 2 : gap)
        return CGSize(width: proposal.width ?? least, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if cache.keys != intrinsicKeys { cache = makeCache(subviews: subviews) }
        guard subviews.count == 3, cache.sizes.count == 3 else { return }
        let w = cache.sizes.map(\.width)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        let left = bounds.minX + w[0] + (w[0] > 0 ? gap : 0), right = bounds.maxX - w[2] - (w[2] > 0 ? gap : 0)
        var x = bounds.midX - w[1] / 2
        if x < left || x + w[1] > right { x = (left + right) / 2 - w[1] / 2 }
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
    }
}

/// A file not yet a frame: its camera's embedded preview (`ThumbnailStore`: a RAW's own preview, decoded
/// off the main thread, at the size it is drawn), fitted.
struct MacFileThumb: View {
    let url: URL
    let box: CGSize
    /// A preview that had to be made (not one already in memory) fades in over its placeholder: the grid's cells
    /// (2026-11-25, the owner: "照片也是慢慢一张张浮现"). One in memory is drawn at once, as everywhere else.
    var fades = false
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?
    /// ImageIO could not make one (a file it cannot read, or cannot reach): said, not left loading.
    @State private var failed = false
    /// The picture shown first was made, not found in memory: it fades in (`fades`).
    @State private var arrived = false
    @State private var loadedURL: URL?

    var body: some View {
        let status = FilmLabSourceStatus.shared
        let offline = status.isOffline(url)
        let tracked = status.isTracked(url)
        let px = max(tracked ? 512 : 1, PictureLoading.maxPixel(points: max(box.width, box.height), scale: scale) ?? 256)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                    .transition(.opacity)
            } else {
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Theme.plot)
                    .frame(width: box.width * 0.9, height: box.width * 0.6)
                    .overlay {
                        if offline || failed {
                            Image(systemName: offline ? "externaldrive" : "photo.badge.exclamationmark")
                                .font(MacMetric.font(16)).foregroundStyle(Theme.faint)
                        }
                    }
                    .transition(.opacity)
            }
        }
        .frame(width: box.width, height: box.height)
        .filmLabFlightBitmap(image)
        .animation(fades && arrived ? .easeOut(duration: 0.22) : nil, value: image != nil)
        .task(id: "\(url.path)@\(px)|\(tracked)|\(offline)") {
            // The frame the camera cropped to (`CameraCrop`: a Leica Q3's digital zoom), as the frame made
            // of this file will open with it in Develop. Cut here and not in `ThumbnailStore`, whose
            // picture of a file is the whole source a frame's crop is drawn over (`CroppedPicture`, the
            // crop page).
            if loadedURL != url { image = nil; failed = false; arrived = false; loadedURL = url }
            let known = MacCameraCrops.shared.known(url)
            let hit = ThumbnailStore.shared.cached(.file(url), maxPixel: px) ?? ThumbnailStore.shared.cachedAny(.file(url))
            // A picture already in memory is drawn at once — cut where the crop is known, whole until
            // the header has said (a DNG's first sight this session) — never the placeholder first.
            if let hit {
                image = MacCameraCrops.cut(hit, known)
                if known != nil { MacThumbAspects.shared.learn(url, image?.size ?? hit.size) }
            }
            if offline {
                if hit == nil, image == nil {
                    let kept = await FilmLabSourceThumbs.shared.read(url)
                    guard !Task.isCancelled else { return }
                    image = kept
                    if let kept { MacThumbAspects.shared.learn(url, kept.size) }
                }
                return
            }
            failed = false
            // Nil: not read (the header could not be): the picture is shown whole, and asked again next time.
            let reading: CameraCrop.Reading?
            if let known { reading = known } else { reading = await MacCameraCrops.shared.read(url) }
            guard !Task.isCancelled else { return }
            if known == nil, let hit { image = MacCameraCrops.cut(hit, reading) }
            let made = await ThumbnailStore.shared.image(.file(url), maxPixel: px)
            guard !Task.isCancelled else { return }
            if image == nil, made != nil { arrived = true }
            if let made {
                image = MacCameraCrops.cut(made, reading)
                if tracked, let image { Task(priority: .utility) { await FilmLabSourceThumbs.shared.save(image, for: url) } }
            } else {
                _ = await status.readFailed(url, trigger: "thumb")
                if !Task.isCancelled, image == nil { failed = true }
            }
            if let image { MacThumbAspects.shared.learn(url, image.size) }
        }
    }
}

/// The camera's crop of each file a cell has shown (`CameraCrop`), its header read once off the main
/// thread. `known` is nil for a file whose header has not been read; only a header that was read is
/// kept — one that could not be (a disk away, no access) is asked again by the next cell that shows the
/// file, so a disk mounted later is not taken for a file with no crop until the app quits.
@MainActor
final class MacCameraCrops {
    static let shared = MacCameraCrops()
    private var kept: [URL: CameraCrop.Reading] = [:]

    /// Only a DNG carries DefaultUserCrop: any other file is known to have none without a read.
    func known(_ url: URL) -> CameraCrop.Reading? {
        url.pathExtension.lowercased() == "dng" ? kept[url] : CameraCrop.Reading.uncropped
    }

    /// The file's header, read now; nil where it could not be read, which is not kept.
    func read(_ url: URL) async -> CameraCrop.Reading? {
        let reading = await Task.detached(priority: .utility) { CameraCrop.reading(url) }.value
        if let reading { kept[url] = reading }
        return reading
    }

    /// `image` (a file's preview, turned as the file says) cut to the camera's crop; as it is with none,
    /// with no reading, and where the preview is already of the crop and not of the whole picture (a
    /// camera that wrote its preview cut: `CameraCrop.previewIsCut`).
    static func cut(_ image: UIImage, _ reading: CameraCrop.Reading?) -> UIImage {
        guard let reading, let crop = reading.crop, let cg = image.cgImage else { return image }
        guard !CameraCrop.previewIsCut(width: cg.width, height: cg.height, reading) else { return image }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let r = CGRect(x: crop.x * w, y: crop.y * h, width: crop.width * w, height: crop.height * h).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard r.width >= 1, r.height >= 1, let out = cg.cropping(to: r) else { return image }
        return UIImage(cgImage: out, scale: image.scale, orientation: image.imageOrientation)
    }
}

// MARK: - the grid's arithmetic and its marquee, shared with the import page's grid (2026-10-24)

/// A grid of square cells as both grids lay it out: fixed columns of `side`, `gap` apart and `gap` in
/// from the edge, as many as the asked cell size fits. A marquee reads which cells it touches from this
/// arithmetic, not from hit-testing (a lazy grid has no views for the rows scrolled away).
/// What a marquee and an empty click ask of a grid's arithmetic (`MacGridLayout`'s square cells, the
/// browser's rows `MacRowLayout`).
@MainActor
protocol MacGridGeometry {
    /// Whether `p` is on a picture (not a margin, a badge line or a gap).
    func onPicture(_ p: CGPoint) -> Bool
    /// The index of the cell `p` is in; nil in a gap, beside the last row, or under it.
    func cell(at p: CGPoint) -> Int?
    /// The indices of the cells `rect` touches.
    func cells(in rect: CGRect) -> [Int]
}

struct MacGridLayout: MacGridGeometry {
    let side: CGFloat
    let gap: CGFloat
    let columns: Int
    /// How many cells there are.
    let count: Int

    /// `cell`: the asked side, Mac points (`MacLibraryBrowser.cell`).
    @MainActor
    init(width: CGFloat, cell: Double, count: Int) {
        gap = MacMetric.pt(MacMetric.cellGap)
        let asked = MacMetric.pt(CGFloat(cell))
        columns = max(1, Int(((width - gap) / (asked + gap)).rounded(.down)))
        side = max(((width - gap) / CGFloat(columns) - gap).rounded(.down), 1)
        self.count = count
    }

    var items: [GridItem] { Array(repeating: GridItem(.fixed(side), spacing: gap), count: columns) }

    /// Whether `p` is on a picture (not its cell's margin, its badge line or a gap).
    @MainActor
    func onPicture(_ p: CGPoint) -> Bool {
        let pitch = side + gap
        let c = Int(((p.x - gap) / pitch).rounded(.down)), r = Int(((p.y - gap) / pitch).rounded(.down))
        guard c >= 0, c < columns, r >= 0, r * columns + c < count else { return false }
        let inset = MacGridCell.inset, badges = MacGridCell.badges
        let box = CGRect(x: gap + CGFloat(c) * pitch + inset, y: gap + CGFloat(r) * pitch + inset,
                         width: side - inset * 2, height: side - inset * 2 - badges)
        return box.contains(p)
    }

    /// The index of the cell `p` is in (its margin and badge line included, as a click on a cell takes them);
    /// nil in a gap, beside the last row, or under it.
    func cell(at p: CGPoint) -> Int? {
        let pitch = side + gap
        let c = Int(((p.x - gap) / pitch).rounded(.down)), r = Int(((p.y - gap) / pitch).rounded(.down))
        guard c >= 0, c < columns, r >= 0, r * columns + c < count else { return nil }
        let box = CGRect(x: gap + CGFloat(c) * pitch, y: gap + CGFloat(r) * pitch, width: side, height: side)
        return box.contains(p) ? r * columns + c : nil
    }

    /// The indices of the cells `rect` touches.
    func cells(in rect: CGRect) -> [Int] {
        guard count > 0, columns > 0 else { return [] }
        let pitch = side + gap
        let lastRow = (count - 1) / columns
        let r0 = max(0, Int(((rect.minY - gap) / pitch).rounded(.down)))
        let r1 = min(lastRow, Int(((rect.maxY - gap) / pitch).rounded(.down)))
        let c0 = max(0, Int(((rect.minX - gap) / pitch).rounded(.down)))
        let c1 = min(columns - 1, Int(((rect.maxX - gap) / pitch).rounded(.down)))
        guard r0 <= r1, c0 <= c1 else { return [] }
        var out: [Int] = []
        for r in r0...r1 {
            for c in c0...c1 {
                let i = r * columns + c
                guard i < count else { continue }
                let cell = CGRect(x: gap + CGFloat(c) * pitch, y: gap + CGFloat(r) * pitch, width: side, height: side)
                if cell.intersects(rect) { out.append(i) }
            }
        }
        return out
    }
}

/// The browser's cells (the owner, 2026-10-26: "each image, no matter what its aspect ratio is, occupies
/// one square space and is always centred in that square, and its size is adjusted using the current
/// slider"): fixed columns, every cell the same square `side` — as many as the asked thumbnail size fits,
/// the squares taking the width between them, as `MacGridLayout` does — with the picture aspect-fitted
/// and centred in its square both ways, and the dot · ★ · tag line a fixed height directly under it. Every
/// row is therefore the same height, and the grid does not move when a portrait follows a landscape.
///
/// A cell's frame is the square and its line with `pad` round them, so a click anywhere on a cell —
/// including the band beside a portrait — chooses that picture, while a marquee may start in that band
/// (`onPicture` is the picture alone) and, as in Finder, in the gaps and under the last row.
struct MacRowLayout: MacGridGeometry {
    /// A row's id in the scroll view (`ScrollViewReader` scrolls to rows, which a lazy stack keeps).
    struct RowID: Hashable { let row: Int; init(_ row: Int) { self.row = row } }

    /// The square's side; a cell is this wide and this tall plus the line, each size with `pad` round it.
    let side: CGFloat
    let columns: Int
    /// Between two cells, across and down; and the grid's margin.
    let spacing: CGFloat
    let edge: CGFloat
    /// The selection frame's margin round the square and its line.
    let pad: CGFloat
    let line: CGFloat
    /// Each picture's drawn size — its aspect fitted in the square, centred in it.
    let count: Int
    private let aspectAt: @MainActor (Int) -> CGFloat
    @MainActor var sizes: [CGSize] { (0..<count).map { pictureSize($0) } }
    var cellWidth: CGFloat { side + pad * 2 }
    var cellHeight: CGFloat { side + line + pad * 2 }
    /// A full row's width: `columns` cells and the spacing between them (the last row is left-aligned in it).
    var rowWidth: CGFloat { CGFloat(columns) * cellWidth + CGFloat(max(columns - 1, 0)) * spacing }
    var rowCount: Int { (count + columns - 1) / columns }
    var rowTops: [CGFloat] { (0..<rowCount).map { edge + CGFloat($0) * (cellHeight + spacing) } }
    var rowHeights: [CGFloat] { Array(repeating: cellHeight, count: rowCount) }

    /// `cell`: the asked square, Mac points (`MacLibraryBrowser.cell`); `aspects`: width ÷ height.
    @MainActor
    init(width: CGFloat, cell: Double, aspects: [CGFloat]) {
        self.init(width: width, cell: cell, count: aspects.count, aspectAt: { aspects[$0] })
    }

    @MainActor
    init(width: CGFloat, cell: Double, count: Int, aspectAt: @escaping @MainActor (Int) -> CGFloat) {
        self.count = count; self.aspectAt = aspectAt
        spacing = MacMetric.pt(3)
        pad = MacMetric.pt(4)
        edge = MacMetric.pt(5)
        line = MacGridCell.badges
        let asked = MacMetric.pt(CGFloat(cell)) + MacMetric.pt(4) * 2
        columns = max(1, Int(((width - edge * 2 + spacing) / (asked + spacing)).rounded(.down)))
        let square = max(((width - edge * 2 + spacing) / CGFloat(columns) - spacing - pad * 2).rounded(.down), 1)
        side = square
    }

    func indices(ofRow r: Int) -> [Int] { Array((r * columns)..<min((r + 1) * columns, count)) }
    @MainActor func pictureSize(_ i: Int) -> CGSize {
        let a = max(aspectAt(i), 0.05)
        return a >= 1 ? CGSize(width: side, height: (side / a).rounded())
                      : CGSize(width: (side * a).rounded(), height: side)
    }

    /// The cell's frame — its square, the line under it, `pad` round both — in the grid's space.
    func hug(_ i: Int) -> CGRect {
        let r = i / columns, c = i % columns
        return CGRect(x: edge + CGFloat(c) * (cellWidth + spacing),
                      y: edge + CGFloat(r) * (cellHeight + spacing),
                      width: cellWidth, height: cellHeight)
    }

    /// The picture alone: its size, centred in the square both ways.
    @MainActor func picture(_ i: Int) -> CGRect {
        let f = hug(i), s = pictureSize(i)
        return CGRect(x: f.minX + pad + (side - s.width) / 2, y: f.minY + pad + (side - s.height) / 2,
                      width: s.width, height: s.height)
    }

    private func candidate(_ p: CGPoint) -> Int? {
        let c = Int(((p.x - edge) / (cellWidth + spacing)).rounded(.down))
        let r = Int(((p.y - edge) / (cellHeight + spacing)).rounded(.down))
        guard c >= 0, c < columns, r >= 0 else { return nil }
        let i = r * columns + c
        return i < count ? i : nil
    }

    func onPicture(_ p: CGPoint) -> Bool {
        guard let i = candidate(p) else { return false }
        return picture(i).contains(p)
    }

    func cell(at p: CGPoint) -> Int? {
        guard let i = candidate(p) else { return nil }
        return hug(i).contains(p) ? i : nil
    }

    func cells(in rect: CGRect) -> [Int] {
        guard count > 0 else { return [] }
        var out: [Int] = []
        for r in 0..<rowCount where rowTops[r] <= rect.maxY && rowTops[r] + cellHeight >= rect.minY {
            for i in indices(ofRow: r) where hug(i).intersects(rect) { out.append(i) }
        }
        return out
    }

    /// The shape a cell is drawn in (trap 33: the canvas's frame where the picture has one): a frame's
    /// develop, through Edit's crop; else the file's preview as it was seen (`MacThumbAspects`); else the
    /// size the library read; else 3 : 2.
    @MainActor
    static func aspect(of image: MacImage, library: FrameCatalog, model: AppServices) -> CGFloat {
        if let id = image.develop?.frameID, let kept = library.frame(id) {
            return MacShownFrame.aspect(MacShownFrame.of(kept, model: model))
        }
        if let seen = MacThumbAspects.shared.aspect(image.url) { return seen }
        if let p = image.pixelSize, p.width > 0, p.height > 0 { return CGFloat(p.aspect) }
        return 1.5
    }
}

/// The shapes of file previews as they were decoded (orientation applied, which a file's stored pixel
/// size may not have), so a row learns its height from the picture it shows.
@MainActor
@Observable
final class MacThumbAspects {
    static let shared = MacThumbAspects()
    private(set) var seen: [URL: CGFloat] = [:]
    @MainActor @Observable fileprivate final class Cell { var value: CGFloat? }
    @ObservationIgnored fileprivate var cells: [URL: Cell] = [:]
    func aspect(_ url: URL) -> CGFloat? {
        if let cell = cells[url] { return cell.value }
        let cell = Cell(); cell.value = seen[url]; cells[url] = cell; return cell.value
    }
    func learn(_ url: URL, _ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let a = size.width / size.height
        if let old = seen[url], abs(old - a) < 0.01 { return }
        seen[url] = a
        if let cell = cells[url] { cell.value = a }
    }
}

/// One picture in the browser's grid (the owner, 2026-10-26): a square `side` with the picture
/// aspect-fitted and centred in it both ways, the dot · ★ · tag line a fixed height under the square, and
/// the selection frame round the square and its line (`pad`). Every cell is the same size, so nothing
/// moves when the rows change shape.
struct MacBrowserCell: View {
    let image: MacImage
    /// The square the picture is fitted in — the same for every cell.
    let side: CGFloat
    /// The picture's drawn size in it (`MacRowLayout.pictureSize`).
    let picture: CGSize
    let pad: CGFloat
    let line: CGFloat
    let selected: Bool
    var focused = false
    /// The pictures a press on this cell's flag acts on (`FilmLabFlagTargets`); nil: the cell shows no flag (a grid
    /// that is not the library's).
    var flagTargets: (() -> [MacImage])? = nil
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    @State private var hovering = false

    var body: some View {
        // FilmLab 暗房 (design A): the picture with rounded corners, a ring round the picture itself when chosen (not a
        // card behind the cell), the film it was developed with on a small dark chip at its foot.
        let radius = MacMetric.pt(4)
        // 留用 / 不要 (`FilmLabFlags`): the flag at the picture's top corner — both while the pointer is on the cell, the
        // one set otherwise — and a photo not wanted dimmed, except where the roll is narrowed to those.
        let flag = flagTargets == nil ? nil : FilmLabFlags.shared.flag(image)
        let dimmed = flag == .reject && FilmLabRollFilterState.shared.current != .rejected
        VStack(spacing: 0) {
            shown.frame(width: picture.width, height: picture.height)
                .filmLabFlightSource(image, role: .cell, enabled: selected && (MacLibraryBrowser.shared.focus == image.id || MacLibraryBrowser.shared.selection.count == 1))
                .opacity(dimmed ? 0.3 : 1)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .bottomLeading) { filmChip }
                .overlay(alignment: .topLeading) {
                    if let flagTargets, hovering || flag != nil, picture.width >= MacMetric.pt(54) {
                        FilmLabFlagDiscs(flag: flag, both: hovering,
                                         press: { FilmLabFlags.shared.toggle($0, on: image, among: flagTargets()) },
                                         size: picture.width >= MacMetric.pt(96) ? 20 : 16)
                            .padding(MacMetric.pt(5))
                    }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: radius + MacMetric.pt(3), style: .continuous)
                            .strokeBorder(Theme.selectionFrame, lineWidth: focused ? 2.5 : 2)
                            .padding(-MacMetric.pt(4))
                    }
                }
                .frame(width: side, height: side)
            MacBadgeLine(image: image).frame(width: side, height: line)
        }
        .padding(pad)
        .contentShape(Rectangle())
        .onHover { if flagTargets != nil { hovering = $0 } }
        // A check's launch: this cell drawn as under the pointer (`FilmLabLibraryCheck.hoverName`).
        .onAppear { if let name = FilmLabLibraryCheck.hoverName, flagTargets != nil, image.fileName.hasPrefix(name) { hovering = true } }
    }

    /// The film's short name, where the picture was developed with one and the cell has room for it.
    @ViewBuilder private var filmChip: some View {
        if picture.width >= MacMetric.pt(90), let id = image.develop?.frameID, let frame = library.presentationFrame(id),
           frame.edit.appliesFilm, let stock = StockCatalog.shared.stock(frame.edit.params.filmStock) {
            Text(stock.shortName)
                .font(MacMetric.font(9, .medium)).foregroundStyle(Color.white.opacity(0.92)).lineLimit(1)
                .padding(.horizontal, MacMetric.pt(5)).padding(.vertical, MacMetric.pt(1.5))
                .background(Color.black.opacity(0.6), in: Capsule())
                .padding(MacMetric.pt(5))
                .allowsHitTesting(false)
        }
    }

    private var shown: some View {
        let frame = image.develop.flatMap { library.presentationFrame($0.frameID) }.map { MacShownFrame.of($0, model: model) }
        return MacStableLibraryPicture(image: image, frame: frame, box: picture)
            .id(image.id)
            .overlay { if let id = image.develop?.frameID { MacLibraryPreviewVeil(frameID: id) } }
    }

}

/// Progress is this overlay's dependency, not the picture, its badge line or the lazy row builder's.
private struct MacLibraryPreviewVeil: View {
    let frameID: UUID
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    var body: some View {
        if let frame = library.frame(frameID) {
            MacDevelopVeil(frame: MacShownFrame.of(frame, model: model), ring: MacMetric.pt(18))
        }
    }
}

/// Keep the camera thumbnail mounted through frame adoption, and the previous developed picture
/// through a paste. Only replace it after the new thumbnail has decoded off-main into the cache.
struct MacStableLibraryPicture: View {
    private struct DisplayKey: Equatable {
        var row: MacImage.ID
        var picture: PictureRef?
        var pixels: Int?
        var plainStrip: Bool
        var edit: FrameEdit?
    }
    let image: MacImage
    let frame: LibraryFrame?
    let box: CGSize
    var plainStrip = false
    @Environment(AppServices.self) private var model
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var shown: LibraryFrame?
    @State private var usesCamera: Bool
    init(image: MacImage, frame: LibraryFrame?, box: CGSize, plainStrip: Bool = false) {
        self.image = image; self.frame = frame; self.box = box; self.plainStrip = plainStrip
        let hasFramePicture = frame?.shownDevelop != nil || frame?.isDemo == true || frame?.isComposite == true
        _shown = State(initialValue: hasFramePicture ? frame : nil)
        _usesCamera = State(initialValue: !hasFramePicture)
    }
    var body: some View {
        let clean = frame.flatMap { plainStrip ? Layer2Copies.shared.stripThumbnail($0, model: model) : nil }
        let ref = clean?.picture ?? frame.flatMap { Layer2Copies.shared.served($0) ?? $0.shownDevelop?.picture }
        let px = PictureLoading.maxPixel(points: max(box.width, box.height), scale: scale)
        ZStack {
            // Already-developed cells never pay for a second RAW/file thumbnail while scrolling.
            if FilmLabSourceStatus.shared.isOffline(image.url), let frame {
                FilmLabOfflinePicture(frame: frame, maxPixel: px ?? 512)
            } else if usesCamera { MacFileThumb(url: image.url, box: box, fades: true) }
            if !FilmLabSourceStatus.shared.isOffline(image.url), let shown {
                if plainStrip, let source = Layer2Copies.shared.stripThumbnail(shown, model: model) {
                    FrameThumbnail(source: source, pointSize: max(box.width, box.height))
                } else {
                    FrameView(frame: shown, pointSize: max(box.width, box.height), contentMode: .fit)
                        .transformPreference(FilmLabFlightPixels.self) { $0?.frame = shown }
                }
            }
        }
        .frame(width: box.width, height: box.height)
        .opacity(FilmLabSourceStatus.shared.isOffline(image.url) ? 0.6 : 1)
        // Display-only edits (notably printCrop) must refresh the held frame even with the same pixels.
        .task(id: DisplayKey(row: image.id, picture: ref, pixels: px, plainStrip: plainStrip, edit: frame?.edit)) {
            guard !FilmLabSourceStatus.shared.isOffline(image.url), let frame, frame.shownDevelop != nil, let ref, let px else { return }
            if shown?.developed?.picture == frame.developed?.picture, shown?.edit == frame.edit { return }
            guard await PictureLoading.picture(ref, maxPixel: px) != nil, !Task.isCancelled else { return }
            withAnimation(reduce ? nil : .easeOut(duration: 0.16)) { shown = frame; usesCamera = false }
        }
        .onChange(of: image.id) { _, _ in shown = frame?.shownDevelop == nil ? nil : frame; usesCamera = shown == nil }
    }
}

/// Finder's marquee over a grid: drawn from the space between and under the pictures (one that starts on
/// a picture is not a marquee: pictures are not dragged out yet); ⇧ adds to what was chosen, ⌘ toggles,
/// neither replaces.
struct MacMarquee {
    var start: CGPoint
    var now: CGPoint
    /// What was chosen when it began, and how it combines.
    var base: Set<MacImage.ID>
    var flags: UIKeyModifierFlags
    var rect: CGRect {
        CGRect(x: min(start.x, now.x), y: min(start.y, now.y), width: abs(now.x - start.x), height: abs(now.y - start.y))
    }

    /// One step of a drag (`MacMarqueeRecognizer`) over `rows` laid out as `layout`, choosing in `browser`.
    /// True when a marquee began (the grid then takes the keyboard back from a field).
    @MainActor
    static func drive(_ marquee: inout MacMarquee?, _ state: UIGestureRecognizer.State, _ point: (now: CGPoint, start: CGPoint),
                      _ flags: UIKeyModifierFlags, layout: any MacGridGeometry, rows: [MacImage], browser: MacLibraryBrowser) -> Bool {
        switch state {
        case .began:
            guard !layout.onPicture(point.start) else { marquee = nil; return false }
            marquee = MacMarquee(start: point.start, now: point.now, base: browser.selection, flags: flags)
            return true
        case .changed:
            guard var m = marquee else { return false }
            m.now = point.now
            marquee = m
            let ids = layout.cells(in: m.rect).filter { $0 < rows.count }.map { rows[$0].id }
            let set = Set(ids)
            if m.flags.contains(.command) {
                browser.selection = m.base.symmetricDifference(set)
            } else if m.flags.contains(.shift) {
                browser.selection = m.base.union(set)
            } else {
                browser.selection = set
            }
            if let first = ids.first { browser.anchor = first; browser.focus = first }
            return false
        default:
            marquee = nil
            return false
        }
    }

    /// The marquee as drawn over the grid (in the grid's own space), or nothing.
    @ViewBuilder static func drawn(_ marquee: MacMarquee?) -> some View {
        if let r = marquee?.rect {
            Rectangle().fill(Theme.accent.opacity(0.12))
                .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.7), lineWidth: 1))
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX, y: r.minY)
                .allowsHitTesting(false)
        }
    }
}

/// A click with the modifier keys held as it landed (the event's own, through UIKit's tap recogniser).
struct MacClick: ViewModifier {
    let action: (UIKeyModifierFlags) -> Void
    func body(content: Content) -> some View {
        content.macClick(action)
    }
}

/// A mouse or trackpad drag (a click held and moved; a scroll is the scroll view's): where it is now and
/// where it began, in the view's own space, with the modifier keys.
@available(iOS 18.0, *)
struct MacMarqueeRecognizer: UIGestureRecognizerRepresentable {
    let action: (UIGestureRecognizer.State, (now: CGPoint, start: CGPoint), UIKeyModifierFlags) -> Void
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        return pan
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let now = context.converter.localLocation
        let moved = recognizer.translation(in: recognizer.view)
        action(recognizer.state, (now, CGPoint(x: now.x - moved.x, y: now.y - moved.y)), recognizer.modifierFlags)
    }
}

/// A click on a grid's empty space — a gap, beside the last row, under it — lets the selection go
/// (the owner, 2026-10-25: "in every library, the user should be able to click onto an empty part to
/// de-select"). Finder's and Capture One's way. A click on a cell is the cell's own (`MacClick`), and a
/// drag is the marquee's: a tap recogniser fails as soon as the pointer moves, so neither is taken from.
struct MacEmptyClick: ViewModifier {
    let layout: any MacGridGeometry
    let clear: () -> Void
    func body(content: Content) -> some View {
        content.macPointClick { point in if layout.cell(at: point) == nil { clear() } }
    }
}

/// A click and where it landed, in the view's own space.
@available(iOS 18.0, *)
struct MacPointClickRecognizer: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void
    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer { UITapGestureRecognizer() }
    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action(context.converter.localLocation) }
    }
}

/// The viewer-and-browser switch's glyph (the library's, the import page's, the export page's): a large
/// picture with a column of thumbnails beside it, as the layout it switches is. It was
/// `rectangle.lefthalf.inset.filled` until 2026-10-25, which the owner read as the develop page's Compare
/// (`rectangle.lefthalf.filled`): "we need to change that icon, as it is the same one as the before and
/// after". `squares.leading.rectangle`, mirrored, so the thumbnails are at the right as the browser is.
struct MacViewerGlyph: View {
    let on: Bool
    var body: some View {
        Image(systemName: "squares.leading.rectangle").font(MacMetric.font(14))
            .scaleEffect(x: -1, y: 1)
            .foregroundStyle(on ? Theme.accent : Theme.secondaryText)
            .frame(width: MacMetric.pt(26), height: MacMetric.pt(22)).contentShape(Rectangle())
    }
}

@available(iOS 18.0, *)
struct MacClickRecognizer: UIGestureRecognizerRepresentable {
    let action: (UIKeyModifierFlags) -> Void
    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer { UITapGestureRecognizer() }
    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action(recognizer.modifierFlags) }
    }
}


/// Geometry depends on width, cell size and row identity, not anyone's render progress. Aspect reads
/// are deferred into a mounted cell (or a hit test), so the parent never subscribes to all frame cells.
@MainActor private final class MacLibraryGeometryCache {
    private var rows: [MacImage] = []
    private var width: CGFloat = -1, cell: Double = -1
    private var cached: MacRowLayout?
    private var rowsRevision: MacLibraryRowsRevision?
    private var aspects: [MacImage.ID: (LibraryFrame?, CGFloat?, CGFloat)] = [:]
    func layout(width: CGFloat, cell: Double, rows: [MacImage], revision: MacLibraryRowsRevision, library: FrameCatalog, model: AppServices) -> MacRowLayout {
        let identitiesChanged = rowsRevision?.identities != revision.identities || rowsRevision?.filter != revision.filter
        if rowsRevision != revision { self.rows = rows; rowsRevision = revision }
        if identitiesChanged { aspects.removeAll(keepingCapacity: true) }
        if cached == nil || self.width != width || self.cell != cell || identitiesChanged {
            self.width = width; self.cell = cell
            cached = MacRowLayout(width: width, cell: cell, count: rows.count) { [weak self] i in
                guard let self, self.rows.indices.contains(i) else { return 1.5 }
                let image = self.rows[i]
                var frame = image.develop.flatMap { library.presentationFrame($0.frameID) }.map { MacShownFrame.of($0, model: model) }
                frame?.develop = .developed // A changing progress fraction never changes a picture's shape.
                let fileAspect = frame == nil ? MacThumbAspects.shared.aspect(image.url) : nil
                if let kept = self.aspects[image.id], kept.0 == frame, kept.1 == fileAspect { return kept.2 }
                let a = frame.map { MacShownFrame.aspect($0) } ?? fileAspect ?? image.pixelSize.map { CGFloat($0.aspect) } ?? 1.5
                self.aspects[image.id] = (frame, fileAspect, a)
                return a
            }
        }
        return cached!
    }
}

private struct MacLibraryMeasuredCell: View, Equatable {
    let image: MacImage
    let index: Int
    let layout: MacRowLayout
    let selected: Bool
    let focused: Bool
    let flagTargets: () -> [MacImage]
    // Store column refreshes can replace `rows`; unchanged cells keep their bodies and own observations.
    // The flag action reads the live store, so omitting its closure from equality cannot retain old rows.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.image == b.image && a.index == b.index && a.selected == b.selected && a.focused == b.focused &&
        a.layout.side == b.layout.side && a.layout.pad == b.layout.pad && a.layout.line == b.layout.line
    }
    var body: some View {
        MacBrowserCell(image: image, side: layout.side, picture: layout.pictureSize(index), pad: layout.pad,
                       line: layout.line, selected: selected, focused: focused, flagTargets: flagTargets)
    }
}

private struct MacLibraryMenuContents<Content: View>: View {
    let content: () -> Content
    var body: some View { content() }
}

/// SwiftUI can build context menus during cell evaluation. Selection-sized work belongs here once,
/// including eligibility checks; copying the resulting arrays into each menu is copy-on-write.
@MainActor private final class MacLibraryMenuCache {
    struct Context {
        var chosen: [MacImage], picked: [MacImage]
        var frames: [UUID], existing: Set<UUID>
        var canDevelop: Bool, favourite: Bool
        var removeRefusal: String?
    }
    private struct Key: Equatable {
        var rows: Int, selection: Int, structure: Int
        var language: AppLanguage
        var sources: [MacSource]
        var batch: UUID, exporting: Bool
        var open: UUID?
    }
    private var rows: [MacImage] = []
    private var rowsRevision = 0, selectedRowsRevision = -1, selectedRevision = -1, orderedRevision = -1
    private var rowStamp: MacLibraryRowsRevision?
    private var orderedIDs: [MacImage.ID] = []
    private var selected: [MacImage] = [], picked: [MacImage] = []
    private var selectedFrames: [UUID] = []
    private var key: Key?
    private var entries: [MacImage.ID?: Context] = [:]
    func rowsChanged(_ rows: [MacImage], revision: MacLibraryRowsRevision) {
        guard rowStamp != revision else { return }
        if rowStamp?.identities != revision.identities || rowStamp?.filter != revision.filter { orderedRevision = -1 }
        rowStamp = revision; self.rows = rows; rowsRevision &+= 1
    }
    func context(_ image: MacImage, many: Bool, browser: MacLibraryBrowser, library: FrameCatalog,
                 model: AppServices, store: any MacLibraryData) -> Context {
        if many, selectedRowsRevision != rowsRevision || selectedRevision != browser.selectionRevision {
            selected = rows.filter { browser.selection.contains($0.id) }
            selectedFrames = selected.compactMap { $0.develop?.frameID }
            if orderedRevision != browser.selectionRevision {
                orderedIDs = browser.picked(in: rows).map(\.id)
                orderedRevision = browser.selectionRevision
            }
            let byID = Dictionary(selected.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            picked = orderedIDs.compactMap { byID[$0] }
            selectedRowsRevision = rowsRevision; selectedRevision = browser.selectionRevision
        }
        let now = Key(rows: rowsRevision, selection: browser.selectionRevision, structure: library.structureRevision,
                      language: Language.shared.current, sources: store.sources,
                      batch: model.exporter.batchIdentity, exporting: model.exporter.isExporting,
                      open: MacShellBar.shared.develop?.frameID)
        if now != key { entries.removeAll(keepingCapacity: true); key = now }
        let id: MacImage.ID? = many ? nil : image.id
        let chosen = many ? selected : [image]
        let frames = many ? selectedFrames : image.develop.map { [$0.frameID] } ?? []
        // Short-circuit on narrow availability flags: a pixel landing/progress fraction is not menu news.
        let canDevelop = frames.contains { library.containsFrame($0) && !library.isBusyFrame($0) && model.openSession($0) == nil }
        let favourite = frames.allSatisfy { !library.containsFrame($0) || library.isFavouriteFrame($0) }
        if let cached = entries[id], cached.canDevelop == canDevelop, cached.favourite == favourite { return cached }
        let existing = Set(frames.filter { library.containsFrame($0) })
        let ready = Context(chosen: chosen, picked: many ? picked : [image], frames: frames, existing: existing,
                            canDevelop: canDevelop, favourite: favourite,
                            removeRefusal: MacLibraryActions.removeRefusal(chosen, frames: existing, store: store))
        entries[id] = ready
        return ready
    }
}
