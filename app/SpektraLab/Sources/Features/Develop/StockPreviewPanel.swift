import SwiftUI

extension FilmLabModeMotion {
    // The longest card clock is bounded by the existing slide's settling envelope.
    static var remainingColumnMotion: Double {
        guard !still else { return 0 }
        let duration = calm ? 0.15 * slow : FilmLabSpring.settlingTime
        return max(0, switchedAt + duration - CACurrentMediaTime())
    }

    static var remainingColumnExit: Double {
        guard !still else { return 0 }
        return max(0, switchedAt + (calm ? 0.15 : 0.20) * slow - CACurrentMediaTime())
    }
}

private struct FilmLabColumnFrozenKey: EnvironmentKey { static let defaultValue = false }
private struct FilmLabPersonalizeParkedKey: EnvironmentKey { static let defaultValue: Bool? = nil }
extension EnvironmentValues {
    var filmLabPersonalizeParked: Bool? {
        get { self[FilmLabPersonalizeParkedKey.self] }
        set { self[FilmLabPersonalizeParkedKey.self] = newValue }
    }
    var filmLabColumnFrozen: Bool {
        get { self[FilmLabColumnFrozenKey.self] }
        set { self[FilmLabColumnFrozenKey.self] = newValue }
    }
}

/// A few embedded editors own live session bindings all the way down. Retain their outer
/// section and measured space, and let the live controls sleep once the exit is invisible.
struct FilmLabLiveControls<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.filmLabColumnFrozen) private var frozen
    @State private var height: CGFloat = 0
    @State private var parked = false

    var body: some View {
        Group {
            if frozen && parked {
                Color.clear.frame(height: height).accessibilityHidden(true)
            } else {
                content().onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
            }
        }
        .task(id: frozen) {
            guard frozen else { parked = false; return }
            do { try await Task.sleep(for: .seconds(FilmLabModeMotion.remainingColumnExit)) } catch { return }
            if !Task.isCancelled { parked = true }
        }
    }
}

/// A thumbnail lease, not an environment or Observable value. Only request/image code reads it. A hide releases once;
/// late callbacks from the old visible drawing cannot reacquire the strip while the panel is hidden.
@MainActor
final class FilmLabStockPanelActivity {
    private(set) var hidden = false
    private weak var strip: StockStrip?
    private var client: UUID?
    var lastEdit: FrameEdit?
    var hadPair = false

    private var waiting: Task<Void, Never>?
    private var latestDemand: (() -> Void)?

    func pauseRequests() { hidden = true; cancelDemand() }

    func whenSettled(_ demand: @escaping () -> Void) {
        guard !hidden else { return }
        let delay = FilmLabModeMotion.remainingColumnMotion
        guard delay > 0 else { cancelDemand(); demand(); return }
        latestDemand = demand
        guard waiting == nil else { return }
        waiting = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            waiting = nil
            let next = latestDemand
            latestDemand = nil
            if let next { whenSettled(next) }
        }
    }

    private func cancelDemand() {
        waiting?.cancel()
        waiting = nil
        latestDemand = nil
    }

    func setHidden(_ hidden: Bool) {
        guard self.hidden != hidden else { return }
        self.hidden = hidden
        if hidden { release() }
    }

    func claim(_ strip: StockStrip, by client: UUID) {
        guard !hidden else { return }
        if self.strip !== strip || self.client != client { release() }
        self.strip = strip; self.client = client
    }

    func release() {
        cancelDemand()
        if let strip, let client { StripClients.release(strip, by: client) }
        strip = nil; client = nil
    }
}

/// Keep the last visible drawing at its measured size. The shell owns the motion, the
/// leaves stop reading live inputs, and request callbacks relinquish their image lease.
struct FilmLabKeptStockPanel<Content: View>: View, Equatable {
    let shown: Bool
    let mode: WorkspaceMode
    let frameID: LibraryFrame.ID
    var personalizing = false
    @ViewBuilder var content: (FilmLabStockPanelActivity, Int) -> Content
    @Environment(\.filmLabColumnSwitch) private var columnSwitch
    @State private var memory = Memory()
    @State private var thawedVisit = 0
    @State private var parkedCards = false
    @MainActor private final class Memory {
        var size: CGSize?
        var drawing: Content?
        var revision = 0
        var visit = 0
        var returnVisit = 0
        var lastSwitch = FilmLabColumnSwitch()
        private var visible = false
        let activity = FilmLabStockPanelActivity()
        private var last: (shown: Bool, mode: WorkspaceMode, frameID: LibraryFrame.ID)?
        private var arriving = false

        /// Latch until the next input change, not the next layout: resizing must not restart the arrival.
        /// A first drawing or a different photograph is immediately there, even if its remembered mode differs.
        func modeArrival(shown: Bool, mode: WorkspaceMode, frameID: LibraryFrame.ID) -> Bool {
            if last?.shown != shown || last?.mode != mode || last?.frameID != frameID {
                // Back from the 蒙版 page is an arrival in the same mode.
                arriving = shown && last?.shown == false && (last?.mode != mode || FilmLabModeMotion.stepping) && last?.frameID == frameID
                if shown && last?.shown == false && drawing != nil && last?.frameID == frameID { returnVisit += 1 }
                last = (shown, mode, frameID)
            }
            return arriving
        }

        func prepare(_ size: CGSize, shown: Bool, change: FilmLabColumnSwitch, make: (FilmLabStockPanelActivity, Int) -> Content) {
            guard shown, size.width > 0, size.height > 0 else {
                if !shown { visible = false }
                activity.pauseRequests()
                return
            }
            if !visible { visit += 1 }
            // FilmLab (2026-12-20, the owner on an M1 Max: "我拖动窗口有卡顿的感觉"): a step of a window resize changes
            // only the room (the column's height follows the window's), and re-making the drawing for it re-ran every
            // film and paper card's body at every step (`StockCardButton` in a 冲洗 resize, Time Profiler). The same
            // drawing is laid out in the new room (`FilmLabStockPanelContent` compares the size too); it is made again
            // when this panel's own body ran since (its inputs changed), or it was hidden, or the column switched.
            let remake = inputsChanged || !visible || drawing == nil || change != lastSwitch || FilmLabPerfSwitch.off("stockpanel")
            inputsChanged = false
            visible = true
            activity.setHidden(false)
            self.size = size
            guard remake else { return }
            lastSwitch = change
            drawing = make(activity, visit)
            revision += 1
        }
        /// Set by the panel's body (its inputs changed); the room's geometry reader alone runs on a resize step.
        var inputsChanged = true
    }

    // Hidden mode changes still reach the small memory; the cached drawing keeps its own Equatable boundary.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        !a.shown && !b.shown && a.mode == b.mode && a.frameID == b.frameID
    }

    var body: some View {
        let arriving = memory.modeArrival(shown: shown, mode: mode, frameID: frameID)
        let _ = memory.inputsChanged = true
        let visit = memory.returnVisit
        let live = shown && visit == thawedVisit
        return GeometryReader { room in
            let _ = memory.prepare(room.size, shown: live, change: columnSwitch, make: content)
            if let size = memory.size, let drawing = memory.drawing {
                FilmLabStockPanelContent(owner: ObjectIdentifier(memory), revision: memory.revision, size: size, content: drawing).equatable()
                    .environment(\.filmLabColumnFrozen, !live)
                    .environment(\.filmLabColumnSwitch, memory.lastSwitch)
            }
        }
        // Protect the complete contents, including GeometryReader, before animating its ONE composited layer.
        // Keep that layer even before the first cached drawing, so a launch in 个性化 can animate its first 冲洗.
        .transaction { if !personalizing || !live { $0.animation = nil; $0.disablesAnimations = true } }
        .transformPreference(FilmLabColumnEntrance.Bounds.self) { if !shown { $0.removeAll() } }
        .compositingGroup()
        .modifier(FilmLabKeptStockArrival(shown: shown, arriving: arriving && (!personalizing || visit > 0)))
        .environment(\.filmLabPersonalizeParked, personalizing ? parkedCards : nil)
        .allowsHitTesting(live)
        .accessibilityHidden(!shown)
        // pauseRequests() above is plain storage; observable image releases happen outside body evaluation.
        .onChange(of: shown) { _, on in if !on { memory.activity.release() } }
        .task(id: shown) {
            guard shown else {
                guard personalizing, memory.drawing != nil else { return }
                do { try await Task.sleep(for: .seconds(FilmLabModeMotion.remainingColumnExit)) } catch { return }
                if !Task.isCancelled { parkedCards = true }
                return
            }
            guard visit != thawedVisit else { return }
            await withCheckedContinuation { continuation in
                AfterFrame.run(after: 2) { continuation.resume() }
            }
            guard !Task.isCancelled else { return }
            parkedCards = false
            // The kept drawing is what moves. Its fresh inputs wait until it has landed.
            do { try await Task.sleep(for: .seconds(min(0.35 * FilmLabModeMotion.slow, FilmLabModeMotion.remainingColumnMotion))) } catch { return }
            if !Task.isCancelled { thawedVisit = visit }
        }
        .onDisappear { memory.activity.pauseRequests(); memory.activity.release() }
    }
}

/// Use the same fixed-size retained layer and visibility clock as the stock column.
/// A new photograph gets its own scroll position, staged rows and last valid miniatures.
struct FilmLabWarmColumn<Content: View>: View {
    let shown: Bool
    let mode: WorkspaceMode
    let frameID: LibraryFrame.ID
    @ViewBuilder var content: () -> Content

    var body: some View {
        FilmLabKeptStockPanel(shown: shown, mode: mode, frameID: frameID, personalizing: true) { _, _ in content() }
            .equatable()
            .id(frameID)
    }
}

private struct FilmLabStockPanelContent<Content: View>: View, Equatable {
    let owner: ObjectIdentifier
    let revision: Int
    let size: CGSize
    let content: Content
    nonisolated static func == (a: Self, b: Self) -> Bool { a.owner == b.owner && a.revision == b.revision && a.size == b.size }
    var body: some View { content.frame(width: size.width, height: size.height, alignment: .topLeading) }
}

/// Small values only, never images or sessions. StockCatalog.shared is an immutable catalogue snapshot (there is no
/// mutable catalogue revision); a cache owns that snapshot. Shelves expire on favourites changes, words on language.
@MainActor
final class StockPanelMemo {
    static let shared = StockPanelMemo()
    private let catalog = StockCatalog.shared
    lazy var films = StockPreviewRules.filmStrip(catalog)
    private var papers: [String: [StockPreviewCard]] = [:]
    private var live: [String: Set<StockPreviewCard>] = [:]
    private struct ShelfKey: Hashable { let cards: [StockPreviewCard]; let shelf: StockShelf }
    private var shelves: [ShelfKey: [StockPreviewCard]] = [:]
    private var grouped: [[StockPreviewCard]: [StockBrandGroup]] = [:]
    private var revision = -1
    private var language: AppLanguage?
    private var displays: [StockPreviewCard: Display] = [:]
    private var colours: [String: Color] = [:]

    struct Display {
        let name: String, fullName: String
        let colour: Color, filmColour: Color
        let cine: Bool, recommended: Bool, starable: Bool
    }

    func paperShelf(under film: String) -> [StockPreviewCard] {
        if let kept = papers[film] { return kept }
        let made = StockPreviewRules.paperShelf(under: film, catalog)
        papers[film] = made
        return made
    }

    func livePapers(under film: String) -> Set<StockPreviewCard> {
        if let kept = live[film] { return kept }
        let made = Set(StockPreviewRules.paperStrip(under: film, catalog))
        live[film] = made
        return made
    }

    func cards(_ cards: [StockPreviewCard], on shelf: StockShelf) -> [StockPreviewCard] {
        let now = StockPersonal.shared.revision
        if revision != now { revision = now; shelves.removeAll(); grouped.removeAll() }
        let key = ShelfKey(cards: cards, shelf: shelf)
        if let kept = shelves[key] { return kept }
        let made = shelf.cards(cards, catalog)
        shelves[key] = made
        return made
    }

    func groups(_ cards: [StockPreviewCard]) -> [StockBrandGroup] {
        if let kept = grouped[cards] { return kept }
        let made = StockPreviewRules.groups(cards, catalog)
        grouped[cards] = made
        return made
    }

    private func colour(_ id: String) -> Color {
        if let kept = colours[id] { return kept }
        let made = catalog.stock(id)?.color ?? Theme.card
        colours[id] = made
        return made
    }

    func display(_ card: StockPreviewCard) -> Display {
        let now = Language.shared.current
        if language != now { language = now; displays.removeAll() }
        if let kept = displays[card] { return kept }
        let stock = catalog.stock(card.stock)
        let name = stock?.shortName ?? (card.isDigitalIntermediate ? L("Digital Intermediate") : card.isNoPaper ? L("No Paper") : card.stock)
        let made = Display(name: name, fullName: stock?.name ?? name,
                           colour: colour(card.stock), filmColour: colour(card.film),
                           cine: stock?.isCine ?? false,
                           recommended: card.strip == .paper && catalog.isRecommendedPairing(film: card.film, paper: card.stock),
                           starable: stock != nil)
        displays[card] = made
        return made
    }
}

/// How many times a stock panel has come onto a page, for a check (`drag_follow_check`'s switch rule): a change of
/// photograph on a kept page mounts none.
@MainActor enum StockPanelMounts { static var count = 0 }

struct StockPreviewPanel: View {
    let session: OpenFrameSession
    let strip: StockStrip
    var compact = false
    /// Opens Crop from here (the owner, 2026-10-19: crop has a place in Develop
    /// too, and the develop is cut before the meter, so every card and the
    /// page's own develop are of the cropped picture); nil shows no button.
    var crop: (() -> Void)? = nil
    /// The rows each strip is laid in. One is the host's: the two pills on one line over the film
    /// row and the paper row. More is a wide window's column (the owner, 2026-10-21): the film's pill,
    /// its cards in that many rows, then the paper's pill and its cards, so more of each is seen
    /// at once and still scrolls sideways (`height(rows:compact:)` says what the column can hold).
    var rows = 1
    /// Decode, under the two strips (`DecodeSection`, 2026-10-24): Film Exposure, the white balance
    /// and the curve on the scene, in the place the Film Exposure slider had. Nil draws the slider
    /// alone, as before (a page with no frame to decode).
    var decode: DecodeSection? = nil
    /// The page's status line under the Apply Film Emulation switch: a wide window's, and only with
    /// the film applied (`DevelopWorkspace.developStatusFoot`); nil on the host's page.
    var status: DevelopStatus? = nil
    /// each strip under its own
    /// folding header — since 2026-11-11 Edit › Adjust's (`ColumnSectionHeader`: the chevron at the left, "Film" or
    /// "Paper", its shelf's small pill at the right) — kept across launches (`DevelopPanelPrefs`). A wide window's;
    /// the host's two pills share a line. The column's rows are tight: no gap between them, the cards' row with 8 pt
    /// under it, Apply Film Emulation a 32 pt row with a small switch.
    var foldable = false
    /// The desktop's column (the owner, 2026-11-16; `StockPreviewGrid.swift`, `StockGridPanel.swift`): the height the
    /// column shows of this panel at once, and the column's width. With them the two strips are **grids that
    /// scroll up and down**, each as tall as it was dragged (`StripSplit`); the column still scrolls the panel as
    /// one, Decode under the strips. Nil: the rows, as before.
    var room: CGFloat? = nil
    var width: CGFloat = 0
    private var heights: StockGridHeights { .shared }
    private var prefs: DevelopPanelPrefs { .shared }
    private var filmFolded: Bool { foldable && prefs.filmRowCollapsed }
    private var paperFolded: Bool { foldable && prefs.paperRowCollapsed }
    @State private var visible: Set<String> = []
    // Keep demand through the fold; the fold releases it after the close finishes.
    @State private var filmClosing = false
    @State private var paperClosing = false
    /// The shelf each strip is narrowed to (`StockShelf`) by kind; All when the page opens. Favourites is the row's
    /// own and stays once chosen (`StockShelfMemory`), so the shelf a row shows is `filmShelf` / `paperShelf`.
    @State private var filmKind = StockShelf.all
    @State private var paperKind = StockShelf.all
    private var memory: StockShelfMemory { .shared }
    private var filmShelf: StockShelf { memory.shelf(.film, otherwise: filmKind) }
    private var paperShelf: StockShelf { memory.shelf(.paper, otherwise: paperKind) }
    /// This page's claim on what the strip shows (`StripClients`).
    @State private var client = UUID()
    @State private var ownActivity = FilmLabStockPanelActivity()
    @State private var mounted = false
    var panelActivity: FilmLabStockPanelActivity? = nil
    var panelVisit = 0
    private var activity: FilmLabStockPanelActivity { panelActivity ?? ownActivity }
    @Environment(\.filmLabColumnFrozen) private var frozen
    private var panelHidden: Bool { frozen || activity.hidden }
    private var hasPair: Bool { panelHidden ? activity.hadPair : session.pair != nil }
    private var displayEdit: FrameEdit {
        if panelHidden, let kept = activity.lastEdit { return kept }
        return session.edit
    }

    private var memo: StockPanelMemo { .shared }
    private var filmCards: [StockPreviewCard] { memo.cards(memo.films, on: filmShelf) }
    /// Every paper, those that cannot print the film greyed (`StockPreviewRules.paperShelf`);
    /// live are `strip.paperCards` that also print a film on the film row's shelf.
    private var paperCards: [StockPreviewCard] { memo.cards(allPaperCards, on: paperShelf) }
    /// The row before its shelf: what the pill's menu is dimmed by, whatever shelf is chosen.
    private var allPaperCards: [StockPreviewCard] {
        memo.paperShelf(under: displayEdit.params.filmStock)
    }
    private func serves(_ card: StockPreviewCard) -> Bool {
        card.strip == .film || StockPreviewRules.paperServes(card.stock, filmShelf: filmShelf)
    }
    private var cards: [StockPreviewCard] {
        let papers = memo.livePapers(under: displayEdit.params.filmStock)
        return (filmCards + paperCards).filter { ($0.strip == .film || papers.contains($0)) && serves($0) }
    }
    private var chosenPaper: String { StockPreviewRules.chosenPaper(displayEdit.params) }
    /// Under a foldable strip's cards, before the next header.
    static let stripGap: CGFloat = 8
    /// Apply Film Emulation's row in the foldable column: its hairline and its 32 pt line.
    static var switchHeight: CGFloat { FoldRule.height + FoldHeader<EmptyView, EmptyView>.height }

    /// Apply Film Emulation (`FrameEdit.appliesFilm`): off, the film and the paper are greyed and the
    /// frame is Apple's own decode. A half-frame pair is a piece of film: it has no switch.
    private var appliesFilm: Bool { displayEdit.appliesFilm }

    var body: some View {
        FilmLabSwitchTiming.measure("stock.panel.body") { panel }
    }

    private var panel: some View {
        if !panelHidden { activity.lastEdit = session.edit; activity.hadPair = session.pair != nil }
        return Group {
            if displayEdit.filmLocked { FilmLabJPEGNote() } else if room != nil, foldable { gridColumn } else { rowsColumn }
        }
        .onChange(of: panelHidden ? nil : session.edit, initial: true) { _, edit in
            guard mounted, !activity.hidden, let edit, strip.edit != edit else { return }
            if FilmLabModeMotion.remainingColumnMotion > 0 { show() }
            else { strip.edit = edit }
        }
        .onChange(of: visible) { _, _ in show() }
        .onChange(of: filmShelf) { _, _ in show() }
        .onChange(of: displayEdit.params.filmStock) { _, _ in show() }
        .onChange(of: appliesFilm) { _, _ in show() }
        .onChange(of: paperShelf) { _, _ in show() }
        // A star put on or taken off changes what the Favourites shelf holds.
        .onChange(of: StockPersonal.shared.revision) { _, _ in show() }
        .onChange(of: filmFolded) { _, folded in filmClosing = folded; show() }
        .onChange(of: paperFolded) { _, folded in paperClosing = folded; show() }
        // SwiftUI may retain this panel and its unchanged geometry when a
        // different step covers it. Keep the viewport, but release the card
        // references/jobs; on return no preference change is guaranteed.
        .onAppear { mounted = true; StockPanelMounts.count += 1; show() }
        .onDisappear { mounted = false; release() }
        .onChange(of: panelVisit) { _, _ in show() }
        // Another frame on the kept page (2.4.0 A2b): its strip, given the edit and asked for the cards on screen; the
        // last frame's strip was let go with its session (`StockStrip.leave`). The shelves back to All, as a page made
        // for the frame opened; the rows' sideways places are kept (the same cards, in the same order).
        .onChange(of: ObjectIdentifier(strip)) { _, _ in
            guard !panelHidden else { return }
            filmKind = .all; paperKind = .all
            show()
        }
    }

    /// The rows: each strip a row of cards that scrolls sideways, Decode and the switch under them.
    private var rowsColumn: some View {
        VStack(spacing: foldable ? 0 : (compact ? 6 : 10)) {
            // A foldable strip greys its pill and cards itself: its fold still works with the film off.
            Group { strips }.rowEnabled(appliesFilm || foldable)
            rest
        }
        .padding(.top, foldable ? 0 : 8)
    }

    /// Under the strips: Decode (or the slider alone), Apply Film Emulation, the status line.
    @ViewBuilder private var rest: some View {
        if let decode {
            FilmLabLiveControls { decode }.filmLabColumnSection(.decode)
        } else {
            EditSlider(title: L("Film Exposure"), value: session.binding(\.params.exposureCompensationEV),
                       range: -8...8, text: { Fmt.signed($0) + " EV" }, detentAtRest: true, editing: session.editing(.shoot))
                .padding(.horizontal, 16)
                .rowEnabled(appliesFilm)
                .filmLabColumnSection(.decode)
        }
        if !hasPair { filmSwitch }
        if let status { StatusFoot(status: status) }
    }

    // MARK: the desktop's grids

    /// What the two heights are decided in (`StripSplit`): the room the column shows, the two headers and the open
    /// strips' grips, each strip from a maker's header over one row to its cards, and what is left on screen under
    /// strips nobody dragged — Decode's header and its shortest part (its header alone when folded), the switch.
    private var gridRoom: StripSplit.Room { gridRoom(filmFolded: filmFolded, paperFolded: paperFolded) }

    private func gridRoom(filmFolded: Bool, paperFolded: Bool) -> StripSplit.Room {
        let w = Double(max(0, width - 8))
        func section(_ cards: [StockPreviewCard], folded: Bool, dragged: Double?, standard: Double) -> StripSplit.Section {
            let groups = memo.groups(cards).map { (headed: !$0.brand.isEmpty, count: $0.cards.count) }
            return .init(open: !folded, min: StockGridRule.minHeight(width: w),
                         content: StockGridRule.contentHeight(groups: groups, width: w), dragged: dragged, standard: standard)
        }
        let header = ColumnSectionHeader<EmptyView>.height
        let grips = (filmFolded ? 0 : StripSplitGrip.height + StockShelfChips.height) + (paperFolded ? 0 : StripSplitGrip.height)
        let decodeLeast: CGFloat = decode == nil ? 60 : prefs.decodeCollapsed ? DecodeSection.foldedHeight : DecodeSection.stackedHeight
        let foot = (hasPair ? 0 : Self.switchHeight) + (status == nil ? 0 : StatusFoot.height)
        return StripSplit.Room(room: Double(room ?? 0), chrome: Double(2 * header + grips + 12), lead: Double(header + StripSplitGrip.height),
                               restMin: Double(decodeLeast + foot + (decode == nil ? 0 : 6)),
                               film: section(filmCards, folded: filmFolded, dragged: heights.film, standard: StockGridRule.defaultFilm(width: w)),
                               paper: section(paperCards, folded: paperFolded, dragged: heights.paper, standard: StockGridRule.defaultPaper(width: w)))
    }

    /// The film (0) or the paper (1) as Copy Settings names them, for its section's folded header (design A).
    private func chosenText(_ part: Int) -> String? {
        // `StockCatalog.pairText` joins the two with a plain " · ".
        let parts = ClipboardGroup.filmAndPaper.summary(of: displayEdit).components(separatedBy: " · ")
        return part < parts.count ? parts[part] : nil
    }

    private var gridColumn: some View {
        let layout = gridRoom
        let split = StripSplit.resolve(layout)
        // A folded grid still gets its expanded viewport. StripSplit correctly returns zero for
        // layout, but feeding that zero into the retained grid would unmount rows/forget images.
        let filmHeight = filmFolded ? StripSplit.resolve(gridRoom(filmFolded: false, paperFolded: paperFolded)).film : split.film
        let paperHeight = paperFolded ? StripSplit.resolve(gridRoom(filmFolded: filmFolded, paperFolded: false)).paper : split.paper
        return VStack(spacing: 0) {
            // FilmLab 暗房 (design A): the film's shelves as a row of chips under its header, not a menu.
            VStack(spacing: 0) {
            FilmLabSectionHeader(title: L("Film"), folded: filmFolded, id: "film", value: chosenText(0),
                                toggleFold: { prefs.filmRowCollapsed.toggle() }) {
                // 胶片对比 (`StockCompareStage.swift`): a photograph's films; a pair's and a double's too, as their cards.
                StockCompareSetsMenu(session: session).rowEnabled(appliesFilm)
                StockCompareButton(session: session).rowEnabled(appliesFilm)
                if let crop { cropButton(crop).rowEnabled(appliesFilm) }
            }
            .filmLabColumnTag("stock.firstSection")
            .filmLabColumnSection(.film)
            FilmLabStockFoldBody(open: !filmFolded,
                                 height: filmHeight + StockShelfChips.height + StripSplitGrip.height,
                                 didClose: { filmClosing = false; show() }) { fullHeight in
                StockShelfChips(shelves: StockShelf.film, shelf: memory.binding(.film, kind: $filmKind), all: memo.films)
                    .rowEnabled(appliesFilm)
                filmGrid.frame(height: max(0, fullHeight - StockShelfChips.height - StripSplitGrip.height)).rowEnabled(appliesFilm)
                grip(.film, layout, shown: split.film).filmLabColumnSection(.film)
            }
            }
            .filmLabAdjustmentCard()
            .filmLabFoldCheck("develop", section: "film", open: !filmFolded) { prefs.filmRowCollapsed.toggle() }
            VStack(spacing: 0) {
            FilmLabSectionHeader(title: L("Paper"), folded: paperFolded, id: "paper", value: chosenText(1),
                                toggleFold: { prefs.paperRowCollapsed.toggle() }) {
                paperPill(small: true).rowEnabled(appliesFilm)
            }
            .filmLabColumnSection(.paper)
            FilmLabStockFoldBody(open: !paperFolded, height: paperHeight + StripSplitGrip.height,
                                 didClose: { paperClosing = false; show() }) { fullHeight in
                paperGrid.frame(height: max(0, fullHeight - StripSplitGrip.height)).rowEnabled(appliesFilm)
                grip(.paper, layout, shown: split.paper).filmLabColumnSection(.paper)
            }
            }
            .filmLabAdjustmentCard()
            rest
        }
        // All three folds change the film/paper split. Scope this below the kept panel's animation firewall.
        .filmLabFoldAnimation(value: [filmFolded, paperFolded, prefs.decodeCollapsed])
    }

    // A new shelf is a new grid: it starts at its chosen card, or at its first.
    private var filmGrid: some View {
        StockGrid(session: session, strip: strip, cards: filmCards, selected: displayEdit.params.filmStock,
                  width: max(0, width - 8), name: "film", visible: $visible, active: appliesFilm, panelActivity: activity, panelVisit: panelVisit).id(filmShelf)
    }
    private var paperGrid: some View {
        StockGrid(session: session, strip: strip, cards: paperCards, selected: chosenPaper,
                  width: max(0, width - 8), name: "paper", visible: $visible, serves: serves, active: appliesFilm, panelActivity: activity, panelVisit: panelVisit).id(paperShelf)
    }

    /// A strip's grip, under its cards: it sizes the strip above it and nothing else (`StripSplit.drag`). Each step
    /// tells the height when the press began and the pointer's travel since, in the page's points (round 4: read in the
    /// window, `StripSplitGrip`). What a drag leaves is kept when it ends.
    private func grip(_ which: StripSplit.Grip, _ layout: StripSplit.Room, shown: Double) -> some View {
        StripSplitGrip(label: which == .film ? L("Film list height") : L("Paper list height"), value: shown,
                       began: {},
                       moved: { start, travel in
                           let height = StripSplit.drag(which, in: layout, from: start, travel: travel)
                           heights.drag(film: which == .film ? height : nil, paper: which == .paper ? height : nil)
                       },
                       ended: { heights.save() })
            .accessibilityIdentifier("v5.develop.grip." + (which == .film ? "film" : "paper"))
    }

    /// The owner, 2026-10-21: "a on / off switch under film exposure called 'apply film emulation'".
    /// In the foldable column a 32 pt row under the hairline, its switch small (2026-11-11, Edit's size).
    @ViewBuilder private var filmSwitch: some View {
        let applies = Binding(get: { appliesFilm }, set: { on in session.change { $0.setAppliesFilm(on) } })
        let toggle = SpkToggle(isOn: applies, size: foldable ? .compact : .regular)
            .accessibilityLabel(L("Apply Film Emulation"))
            .accessibilityIdentifier("v5.develop.apply-film")
        if foldable {
            VStack(spacing: 0) {
                HStack {
                    Text(L("Apply Film Emulation")).font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    toggle
                }
                .padding(.horizontal, 16)
                .frame(height: FoldHeader<EmptyView, EmptyView>.height)
                // The row's one thing to do, wherever it is clicked (`View.switchRow`).
                .switchRow(applies)
            }
            .filmLabAdjustmentCard()
        } else {
            HStack {
                Text(L("Apply Film Emulation")).font(Theme.Font.ui(13, .semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                toggle
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .switchRow(applies)
        }
    }

    @ViewBuilder private var strips: some View {
            if foldable {
                // Edit › Adjust's folding headers (2026-11-11): the chevron at the left, the strip's name, its
                // shelf's small pill at the right. The pill greys with the film off; the fold still works.
                FilmLabSectionHeader(title: L("Film"), folded: filmFolded, id: "film", value: chosenText(0),
                                    toggleFold: { prefs.filmRowCollapsed.toggle() }) {
                    filmPill(small: true).rowEnabled(appliesFilm)
                    if let crop { cropButton(crop).rowEnabled(appliesFilm) }
                }
                FilmLabFold(open: !filmFolded, didClose: { filmClosing = false; show() }) {
                    filmRow.rowEnabled(appliesFilm).padding(.bottom, Self.stripGap)
                }
                FilmLabSectionHeader(title: L("Paper"), folded: paperFolded, id: "paper", value: chosenText(1),
                                    toggleFold: { prefs.paperRowCollapsed.toggle() }) {
                    paperPill(small: true).rowEnabled(appliesFilm)
                }
                FilmLabFold(open: !paperFolded, didClose: { paperClosing = false; show() }) {
                    paperRow.rowEnabled(appliesFilm).padding(.bottom, Self.stripGap)
                }
            } else if rows > 1 {
                HStack(spacing: 8) {
                    filmPill
                    Spacer(minLength: 0)
                    if let crop { cropButton(crop) }
                }.padding(.horizontal, 16)
                filmRow
                HStack {
                    paperPill
                    Spacer(minLength: 0)
                }.padding(.horizontal, 16)
                paperRow
            } else {
                // Both pills whole, and Crop in words where they fit beside it; where they do not
                // (Japanese at an reference device's width: フィルム · すべて, 印画紙 · すべて), Crop is its glyph
                // alone, never a pill cut to "…". English and Chinese always take the first.
                ViewThatFits(in: .horizontal) {
                    pillsRow(cropInWords: true)
                    pillsRow(cropInWords: false)
                }.padding(.horizontal, 16)
                filmRow
                paperRow
            }
    }

    private var filmPill: some View { filmPill(small: false) }
    private var paperPill: some View { paperPill(small: false) }
    private func filmPill(small: Bool) -> some View {
        StockShelfPill(title: L("Film"), shelves: StockShelf.film, shelf: memory.binding(.film, kind: $filmKind), all: strip.filmCards, small: small)
    }
    private func paperPill(small: Bool) -> some View {
        StockShelfPill(title: L("Paper"), shelves: StockShelf.paper, shelf: memory.binding(.paper, kind: $paperKind), all: allPaperCards, small: small)
    }
    // A new shelf is a new row: it starts at its chosen card, or at its first.
    private var filmRow: some View {
        StockPreviewRow(session: session, strip: strip, cards: filmCards, selected: displayEdit.params.filmStock,
                        compact: compact, rows: rows, visible: $visible, active: appliesFilm).id(filmShelf)
    }
    // Always there: under a slide, or a film shelf no paper serves, every card greyed.
    private var paperRow: some View {
        StockPreviewRow(session: session, strip: strip, cards: paperCards, selected: chosenPaper,
                        compact: compact, rows: rows, visible: $visible, serves: serves, active: appliesFilm).id(paperShelf)
    }

    /// The cards on screen are asked for; none while the film is off — they would be pictures of a film not applied.
    private func show() {
        guard mounted, !activity.hidden else { return }
        guard appliesFilm else {
            release()
            if strip.edit != session.edit { strip.edit = session.edit }
            return
        }
        activity.whenSettled {
            guard mounted, !activity.hidden, appliesFilm else { return }
            FilmLabSwitchTiming.measure("stock.demand") {
                activity.claim(strip, by: client)
                if strip.edit != session.edit { strip.edit = session.edit }
                StripClients.show(cards.filter {
                    visible.contains($0.slot) && ($0.strip == .film ? !filmFolded || filmClosing : !paperFolded || paperClosing)
                }, on: strip, by: client)
            }
        }
    }

    private func release() { activity.release() }

    private func pillsRow(cropInWords: Bool) -> some View {
        HStack(spacing: 8) {
            filmPill
            paperPill
            Spacer(minLength: 0)
            if let crop { cropButton(crop, inWords: cropInWords) }
        }
    }

    private func cropButton(_ action: @escaping () -> Void, inWords: Bool = true) -> some View {
        Button(action: action) {
            Group {
                if inWords { Label(L("Crop"), systemImage: "crop") }
                else { Label(L("Crop"), systemImage: "crop").labelStyle(.iconOnly) }
            }
                .font(Theme.Font.ui(13, .semibold)).lineLimit(1)
                .foregroundStyle(Theme.text).padding(.horizontal, 12).frame(height: 30)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(L("Crop"))
        .accessibilityIdentifier("v5.develop.crop")
    }
}

/// The Enlarger page's papers (the owner, 2026-10-20: "the paper display fix
/// that acts like the paper selection in develop, instead of the current,
/// not-uniformed way"): Develop's paper row itself — each card the frame
/// through the chosen film on that paper, the film's own paper wearing its
/// dot, the shelf its pill chose — asking the strip for the cards it shows.
/// Under a slide every paper is there greyed, as in Develop.
struct EnlargerPaperRow: View {
    let session: OpenFrameSession
    let strip: StockStrip
    let shelf: StockShelf
    var compact = false
    @State private var visible: Set<String> = []
    @State private var client = UUID()

    private var cards: [StockPreviewCard] {
        shelf.cards(StockPreviewRules.paperShelf(under: session.edit.params.filmStock))
    }

    var body: some View {
        StockPreviewRow(session: session, strip: strip, cards: cards, selected: StockPreviewRules.chosenPaper(session.edit.params),
                        compact: compact, visible: $visible, active: session.edit.appliesFilm)
            .id(shelf)
            .onChange(of: session.edit, initial: true) { _, edit in strip.edit = edit }
            .onChange(of: visible) { _, _ in show() }
            .onChange(of: strip.paperCards) { _, _ in show() }
            .onChange(of: shelf) { _, _ in show() }
            .onChange(of: StockPersonal.shared.revision) { _, _ in show() }
            .onAppear { show() }
            .onDisappear { StripClients.release(strip, by: client) }
            // Another frame on the kept page (2.4.0 A2b): its strip, given the edit and asked for the cards on screen.
            .onChange(of: ObjectIdentifier(strip)) { _, _ in strip.edit = session.edit; show() }
    }

    private func show() {
        // None while the film is off (Apply Film Emulation): pictures of a film not applied.
        guard session.edit.appliesFilm else { StripClients.release(strip, by: client); return }
        StripClients.show(cards.filter { strip.isLive($0) && visible.contains($0.slot) }, on: strip, by: client)
    }
}

/// Which page last asked a strip for its cards. Two pages show the strip's
/// cards — Develop's Film & Paper and the Enlarger — and SwiftUI may bring the
/// next one on before it lets the last one go: a page that leaves takes its
/// cards off the strip only while they are still its own, so it never empties
/// what the page after it has just asked for.
@MainActor
enum StripClients {
    private static var owners: [ObjectIdentifier: UUID] = [:]

    static func show(_ cards: [StockPreviewCard], on strip: StockStrip, by client: UUID) {
        #if DEBUG && SPK_ENGINE
        TransitionMarks.mark("strip.show>")
        defer { TransitionMarks.mark("strip.show<") }
        #endif
        owners[ObjectIdentifier(strip)] = client
        strip.show(cards)
    }

    static func release(_ strip: StockStrip, by client: UUID) {
        let key = ObjectIdentifier(strip)
        guard owners[key] == client else { return }
        owners[key] = nil
        strip.show([])
    }
}

extension StockStrip {
    /// Whether a card can be chosen and is rendered: every film card, and a
    /// paper card that can print the chosen film (a colour paper under a
    /// black-and-white film is shown greyed, never asked for).
    func isLive(_ card: StockPreviewCard) -> Bool { card.strip == .film || paperCards.contains(card) }
}

/// A strip's pill, as the Library's collection pill: what it holds and the
/// shelf it is on, a chevron, and the shelves in a menu. A shelf with no
/// card under this film is there and dimmed (a black-and-white film's
/// papers are silver alone). Develop's two strips and the Enlarger's papers wear it.
extension StockShelfMemory {
    /// The pill's shelf: Favourites from the memory, a kind from the page's own state. Choosing a kind ends
    /// Favourites; choosing Favourites leaves the kind alone (All, once it is left).
    func binding(_ row: Row, kind: Binding<StockShelf>) -> Binding<StockShelf> {
        Binding(get: { self.shelf(row, otherwise: kind.wrappedValue) }, set: { chosen in
            self.choose(chosen, on: row)
            kind.wrappedValue = chosen == .favourites ? .all : chosen
        })
    }
}

/// FilmLab 暗房 (design A): a strip's shelves as chips in a row — the chosen one filled — scrolling sideways where the
/// column is too narrow for them all. A shelf with no card of the strip is dimmed.
struct StockShelfChips: View {
    let shelves: [StockShelf]
    @Binding var shelf: StockShelf
    let all: [StockPreviewCard]
    static let height: CGFloat = 32

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(shelves) { s in
                    let on = s == shelf
                    let offered = StockPanelMemo.shared.cards(all, on: s).contains { !$0.isNoPaper }
                    Button { shelf = s } label: {
                        Text(s.title).font(Theme.Font.ui(11.5, on ? .semibold : .medium)).lineLimit(1)
                            .foregroundStyle(on ? Theme.onSelection : Theme.secondaryText)
                            .padding(.horizontal, 10).frame(height: 22)
                            .background(on ? Theme.selection : Theme.card, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!offered)
                    .opacity(offered ? 1 : Theme.disabledOpacity)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .frame(height: Self.height, alignment: .top)
        .accessibilityIdentifier("v5.develop.film-shelves")
    }
}

struct StockShelfPill: View {
    let title: String
    let shelves: [StockShelf]
    @Binding var shelf: StockShelf
    /// Every card of the strip: a shelf with none of them is dimmed.
    let all: [StockPreviewCard]
    /// The Mac column's (2026-11-11): on its strip's folding header, which already names the strip, the shelf alone in
    /// Edit's pill size — 22 pt tall, 11.5 pt type.
    var small = false

    var body: some View {
        Menu {
            ForEach(shelves) { s in
                Button { shelf = s } label: {
                    if s == shelf { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                }
                .disabled(!s.holdsStock(in: all))
            }
        } label: {
            if small {
                HStack(spacing: 4) {
                    Text(shelf.title).font(Theme.Font.ui(11.5, .medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(Theme.text).padding(.horizontal, 9).frame(height: 22)
                .background(Theme.card, in: Capsule())
                .contentShape(Capsule())
                .fixedSize()
            } else {
                HStack(spacing: 6) {
                    Text(title + " · " + shelf.title).font(Theme.Font.ui(13, .semibold)).lineLimit(1)
                    Icon(.chevronDown, size: 11)
                }
                .foregroundStyle(Theme.text).padding(.horizontal, 12).frame(height: 30)
                .background(Theme.card, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(shelf.title)
        // The last favourite taken off while on its shelf: this row goes back to All. Only Favourites can come to hold
        // nothing under the user's hand; `initial`, as a kept one can open so, and not before the strip has its cards.
        .onChange(of: shelf.holdsStock(in: all), initial: true) { _, holds in
            if !holds, shelf == .favourites, !all.isEmpty { shelf = .all }
        }
    }
}

/// One strip of cards, each the frame through its film and paper: Develop's
/// film and paper rows, and the Enlarger page's papers. Its scrolling is
/// `StripScroller`'s and its card's frame `StripCard`'s, which Format's 尺寸
/// Size strip wears too (`FilmSizeSection`, 2026-11-11).
struct StockPreviewRow: View {
    let session: OpenFrameSession
    let strip: StockStrip
    /// The row's cards, its shelf's, in the strip's order.
    let cards: [StockPreviewCard]
    /// The stock chosen on this row: the frame's film, or its paper.
    let selected: String
    var compact = false
    /// The rows the cards are laid in, top to bottom and then along, as one strip that scrolls sideways.
    var rows = 1
    /// The slots of the cards on screen; the page that holds the row asks for those.
    @Binding var visible: Set<String>
    /// Whether a card is offered beyond what the strip can render (the film row's shelf, for
    /// the papers): one it does not serve is greyed, as a paper that cannot print the film.
    var serves: (StockPreviewCard) -> Bool = { _ in true }
    /// False with Apply Film Emulation off: every card is still and grey — no picture asked for, no
    /// spinner (the owner, 2026-10-21: "It still says it's rotating and that's causing a lot of confusion").
    var active = true
    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = 11

    /// The row's height: its cards', 8 pt between them, and the 3 pt either side the selection frame needs.
    static func height(compact: Bool, rows: Int = 1) -> CGFloat {
        StripScroller<String, EmptyView>.height(cardHeight: StripCard<EmptyView>.size(compact: compact).height, rows: rows)
    }

    var body: some View {
        // The scroll target is the stock, not the rendered pair.
        // Changing film keeps paper targets laid out, so scrollTo
        // can reveal its new recommendation in the same update.
        let byStock = Dictionary(cards.map { ($0.stock, $0) }, uniquingKeysWith: { a, _ in a })
        // The strip's papers once a row, not once a card's question: `paperCards` filters the catalog each time it is
        // read, and each card asked it four times (~40 ms of a switch to another photograph's row, Debug, `sample`).
        let papers = strip.paperCards
        let live: (StockPreviewCard) -> Bool = { [active, serves] card in
            active && (card.strip == .film || papers.contains(card)) && serves(card)
        }
        return StripScroller(ids: cards.map(\.stock), selected: selected,
                             cardHeight: StripCard<EmptyView>.size(compact: compact).height, rows: rows,
                             onPlace: { stock, place in
                                 guard let card = byStock[stock] else { return }
                                 // A greyed card is never asked for: nothing is rendered on a paper that cannot print the film.
                                 if place != .off, live(card) { visible.insert(card.slot) } else { visible.remove(card.slot) }
                             }) { stock in
            if let card = byStock[stock] {
                let chosen = card.stock == selected
                StockCardButton(session: session, strip: strip, card: card, selected: chosen, live: live(card)) { state, starred in
                    cardView(card, state: state, starred: starred, selected: chosen, live: live(card))
                }
            }
        }
    }

    private func cardView(_ card: StockPreviewCard, state: StockPreviewState?, starred: Bool, selected: Bool, live: Bool) -> some View {
        let stock = StockCatalog.shared.stock(card.stock)
        let size = StripCard<EmptyView>.size(compact: compact)
        return StripCard(compact: compact, selected: selected, live: live) {
            StockCardImage(session: session, card: card, state: state, swatch: stock?.color ?? Theme.card)
                .frame(width: size.width, height: size.height).clipped()
            StripCardCaption(title: card.shownName,
                             size: labelSize) {
                if card.strip == .paper, StockCatalog.shared.isRecommendedPairing(film: card.film, paper: card.stock) {
                    Circle().fill(StockCatalog.shared.stock(card.film)?.color ?? .white).frame(width: 5, height: 5).padding(.bottom, 3)
                }
            }
            if state?.isRendering == true {
                ProgressView().tint(.white).scaleEffect(0.65).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // The card's top right holds a failed card's arrow and a favourite's star, the arrow on the star's left.
            HStack(spacing: 3) {
                if state == .failed { Image(systemName: "arrow.clockwise").font(.system(size: 10)) }
                if starred { StockStar() }
            }
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }
}

/// The image layer shared by the strip and grid, below their progress rings.
struct StockCardImage: View {
    let session: OpenFrameSession
    let card: StockPreviewCard
    let state: StockPreviewState?
    let swatch: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let image = state?.image
        return swatch.overlay {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .transition(.identity)
                }
                if image == nil {
                    // Fade the whole loading face to reveal the real image underneath.
                    swatch.overlay {
                        if let placeholder {
                            Image(uiImage: DisplayPicture.drawn(placeholder)).resizable().scaledToFill()
                                .overlay { if StockCardLoadingFace.veil > 0 { Color.black.opacity(StockCardLoadingFace.veil) } }
                        }
                    }
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .animation(image != nil ? .easeOut(duration: reduceMotion ? 0.15 : 0.2) : nil,
                       value: image != nil)
            // The kept panel suppresses inherited motion. Allow this image layer's fade.
            .transaction { if image != nil { $0.disablesAnimations = false } }
        }
    }

    private var placeholder: UIImage? {
        guard case .rendering(previous: nil)? = state, let frame = session.frame else { return nil }
        let picture = session.developed?.picture ?? frame.shownDevelop?.picture ?? frame.picture
        let store = ThumbnailStore.shared
        return store.cachedAny(picture) ?? (picture == frame.picture ? nil : store.cachedAny(frame.picture))
    }
}

extension StockPreviewCard {
    /// The name on the card: the stock's short name, or the words of a card that is no stock's (the Digital
    /// Intermediate's, No Paper's).
    var shownName: String {
        StockCatalog.shared.stock(stock)?.shortName
            ?? (isDigitalIntermediate ? L("Digital Intermediate") : isNoPaper ? L("No Paper") : stock)
    }
}

/// A stock card's button, whatever face it wears: a strip's row (`StockPreviewRow`) and the desktop's grid
/// (`StockGrid`) have the one tap, right-click menu and VoiceOver element (out of `StockPreviewRow`, 2026-11-16).
struct StockCardButton<Face: View>: View {
    let session: OpenFrameSession
    let strip: StockStrip
    let card: StockPreviewCard
    let selected: Bool
    /// False: greyed, never chosen and never rendered (a paper that cannot print the film, the film not applied).
    let live: Bool
    /// Told as a live card is tapped, before what the tap chooses: the grid tells a card chosen under the pointer
    /// from one chosen elsewhere (`StockGridLayout.reveal`).
    var tapped: () -> Void = {}
    /// The card drawn, from what it shows (nil while greyed: nothing is asked for) and whether it is starred.
    @ViewBuilder let face: (StockPreviewState?, Bool) -> Face
    var panelActivity: FilmLabStockPanelActivity? = nil
    private var panelHidden: Bool { panelActivity?.hidden ?? false }

    var body: some View {
        // A mounted but hidden panel must not retain images or keep observing another client's thumbnail arrivals.
        Button(action: pick) { face(live && !panelHidden ? strip.state(card) : nil, isStarred) }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityName)
            .accessibilityIdentifier("stock-preview." + card.slot)
            .accessibilityValue(live && !panelHidden && strip.state(card).isRendering ? L("Developing") : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityActions {
                if card.canBeStarred() { Button(favouriteWord) { toggleFavourite() } }
                if card.strip == .film { Button(compareWord) { StockCompare.shared.toggle(card.film) } }
                if live { Button(L("Retry")) { strip.refresh() } }
            }
            .contextMenu { menu }
    }

    private func pick() {
        // A greyed card is not chosen. It is not `.disabled` either: a disabled button may take its context menu
        // with it, and a greyed card keeps its Favourite (the rule: "a greyed card still has its menu").
        guard live else { return }
        tapped()
        // The chosen card again changes nothing (`StockPreviewRules.pick`).
        let p = session.edit.params
        switch StockPreviewRules.pick(card, film: p.filmStock, paper: StockPreviewRules.chosenPaper(p)) {
        case .film(let film):
            session.change { $0.params.load(film: film) }
            if let stock = catalog.stock(film) { FilmLabTelemetry.send(.stockApplied, ["stock": stock.shortName]) }
        case .paper(let paper): session.change { $0.params.print(on: paper) }
        case .digitalIntermediate: session.change { $0.params.scanFilm = false; $0.params.digitalIntermediate = true }
        // The paper stays as it was: "which paper" and "is there a paper" are two questions, as for the DI.
        case .noPaper: session.change { $0.params.scanFilm = true; $0.params.digitalIntermediate = false }
        case nil: break
        }
    }

    private var catalog: StockCatalog { .shared }
    private var isStarred: Bool { StockPanelMemo.shared.display(card).starable && catalog.isFavourite(card.stock) }
    private var favouriteWord: String { isStarred ? L("Unfavourite") : L("Favourite") }
    private func toggleFavourite() {
        guard card.canBeStarred() else { return }
        catalog.setFavourite(card.stock, !isStarred)
    }

    /// The right-click menu (2026-11-15): Favourite on every card of a stock, above Retry
    /// where the card is live. The Digital Intermediate's and No Paper's cards are no stock's: Retry alone, or none.
    @ViewBuilder private var menu: some View {
        if card.canBeStarred() {
            Button { toggleFavourite() } label: {
                Label(favouriteWord, systemImage: isStarred ? "star.slash" : "star")
            }
        }
        // 胶片对比 (`StockCompareStage.swift`): a film card's, beside its star; greyed when four are in.
        if card.strip == .film {
            let compare = StockCompare.shared, inside = compare.list.contains(card.film)
            Button { compare.toggle(card.film) } label: {
                Label(compareWord, systemImage: inside ? "minus.square" : "plus.square")
            }
            .disabled(!inside && compare.list.isFull)
        }
        if live { Button(L("Retry")) { strip.refresh() } }
    }

    private var compareWord: String {
        StockCompare.shared.list.contains(card.film) ? L("Remove from Compare") : L("Add to Compare")
    }

    /// The card's name; a cine stock says so, on a paper card the film's recommended paper says so, and a star.
    private var accessibilityName: String {
        let display = StockPanelMemo.shared.display(card)
        var name = display.fullName
        if display.cine { name += L(", cine") }
        if display.recommended { name += L(", the film's own paper") }
        return name + (isStarred ? L(", favourite") : "")
    }
}

/// A strip's sideways row of cards (out of `StockPreviewRow`, 2026-11-11, so Format's 尺寸 Size strip is
/// the film and paper rows' own): laid in `rows` rows, scrolled by the wheel and the trackpad, opened on its
/// chosen card, and moved only when a newly chosen card cannot be seen (`StockPreviewRules.reveal`).
struct StripScroller<ID: Hashable, Cell: View>: View {
    let ids: [ID]
    /// The chosen card's id; nil when no card is (a size the strip has no card for).
    let selected: ID?
    let cardHeight: CGFloat
    var rows = 1
    /// Each laid-out card's place in the row's viewport, as it changes: a stock row asks for the cards on screen.
    var onPlace: (ID, StripPlacement) -> Void = { _, _ in }
    @ViewBuilder let cell: (ID) -> Cell
    /// Each laid-out card's place in its row's viewport, by id: whether a
    /// change of the chosen card moves the row (`StockPreviewRules.reveal`).
    @State private var placement: [ID: StripPlacement] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The row's height: its cards', 8 pt between them, and the 3 pt either side the selection frame needs.
    static func height(cardHeight: CGFloat, rows: Int = 1) -> CGFloat {
        CGFloat(rows) * cardHeight + CGFloat(max(rows - 1, 0)) * 8 + 6
    }

    var body: some View {
        GeometryReader { viewport in
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                Group {
                    if rows > 1 {
                        LazyHGrid(rows: Array(repeating: GridItem(.fixed(cardHeight), spacing: 8), count: rows),
                                  spacing: 8) { cells(width: viewport.size.width) }
                    } else {
                        LazyHStack(spacing: 8) { cells(width: viewport.size.width) }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 3)
                // the wheel and the trackpad move the
                // row, wheel down to the right (`MacWheelRow.swift`).
                .macWheelScrollsRow()
            }
            .scrollIndicators(.hidden)
            .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            // Only a chosen card the finger cannot see moves (`StockPreviewRules.reveal`):
            // re-centring a tapped card slid its neighbour under the finger. Decided
            // after the update's layout, so a paper row just laid out for a new film
            // reads its cards' places as they now are.
            .onChange(of: selected) { _, id in
                guard let id else { return }
                DispatchQueue.main.async {
                    switch StockPreviewRules.reveal(placement[id]) {
                    case .stay: break
                    case .nearest: withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                    case .centre: proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        }.frame(height: Self.height(cardHeight: cardHeight, rows: rows))
    }

    /// The cards, laid by the row or the grid that holds them.
    @ViewBuilder private func cells(width: CGFloat) -> some View {
        ForEach(ids, id: \.self) { id in
            cell(id).id(id)
                .onGeometryChange(for: StripPlacement.self) { geo in
                    let rect = geo.frame(in: .scrollView(axis: .horizontal))
                    return .of(minX: rect.minX, maxX: rect.maxX, width: width)
                } action: { place in
                    placement[id] = place
                    onPlace(id, place)
                }
                // A card the lazy row lets go of has no place: a choice of it is brought to the middle.
                .onDisappear { placement[id] = nil }
        }
    }
}

/// A strip's card: its picture under the content, cut to the card's rounded corners, the chosen one
/// ringed, a greyed one still and grey. Develop's film and paper cards, and Format's size cards.
struct StripCard<Content: View>: View {
    var compact = false
    let selected: Bool
    let live: Bool
    @ViewBuilder let content: () -> Content

    static func size(compact: Bool) -> CGSize { compact ? CGSize(width: 96, height: 64) : CGSize(width: 100, height: 84) }

    var body: some View {
        let size = Self.size(compact: compact)
        ZStack(alignment: .bottomLeading) { content() }
            .frame(width: size.width, height: size.height)
            .clipped().clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(selected ? Theme.selectionFrame : .clear, lineWidth: 2) }
            .saturation(live ? 1 : 0)
            .opacity(live ? 1 : Theme.disabledOpacity)
    }
}

/// A strip card's name: white on the shade at its foot, after whatever leads it (a paper's film dot).
struct StripCardCaption<Leading: View>: View {
    let title: String
    let size: CGFloat
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            HStack(alignment: .bottom, spacing: 3) {
                leading()
                Text(title).font(Theme.Font.ui(size, .semibold))
                    .foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }.padding(6)
        }
    }
}

extension StripCardCaption where Leading == EmptyView {
    init(title: String, size: CGFloat) { self.init(title: title, size: size) { EmptyView() } }
}
