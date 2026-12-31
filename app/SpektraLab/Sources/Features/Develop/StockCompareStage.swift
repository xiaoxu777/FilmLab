//  StockCompareStage.swift — 胶片对比, the page: a few films on the same photograph, to keep one.
//
//  The owner, 2026-12-21 (the request is quoted in `Services/StockPreviewCompare.swift`, which holds the rules); shown
//  three mock-ups, "这几种视图都给到用户": the three are one page's three views, switched in its bar.
//
//  - **The way in is the film strip**: a card's ＋ (its picture's foot-left corner — the top left is the CINE pill's,
//    the top right the star's) or its right-click menu puts the film in, and its number takes it out; the film
//    header's button opens the comparison from two films (`StockCompareButton`, `StockCompareMark`), and the bookmark
//    beside it holds the saved sets (`StockCompareSetsMenu`).
//  - **The comparison is a window of its own** (the owner, 2026-12-26: "对比界面单独开窗口吧，不然信息太多了";
//    `StockCompareWindow.swift`): the develop page keeps its picture and its column, and the films are put in and
//    taken out on its cards while the window is open beside it. The window follows the develop page's photograph
//    (`StockCompare.host`); another photograph starts with no films, and the window says how to choose them.
//  - **Side by side** lays the tiles in the grid that shows each largest (`StockCompareGrid`); **Split** puts two on
//    one picture with a line the pointer drags, each side's film chosen under it; **One by one** shows one large,
//    1–4 and ← → switching in place, the others in a strip under it.
//  - **The zoom is linked** (on by default): the wheel over any picture zooms every one to the same place of the
//    photograph, a drag moves them together, a double click is 1× and 2.5×. The pictures are 1,600 px
//    (`StockPreviewSize.compareLongEdge`): the page's own develop is the one to judge grain at 100 %.
//  - **Sharp past the card's pixels** (the owner, 2026-12-21: "要，改清晰"): zoomed past the 1,600 px picture, a tile
//    shows its film's render at full size — the page's own way (`FullView`, an export at Full through the one
//    scheduler, kept on disk), the part on screen read at the screen's pixels once the picture rests
//    (`StockCompareFull`). Until it is here the tile says how far it is; a photograph with a film edge keeps the card's.
//  - **Use This keeps the film** as a tap on its card does (`FilmParams.load(film:)`, undoable), and the comparison is
//    done: its window goes, and the main window is in front with the film on the photograph. The films stay chosen
//    for this photograph, so 对比 has the same comparison back in one click.
//  - **Fast**: nothing is rendered here. The pictures are the strip's `.compare` cards (`StockPreviews`): one
//    scheduler, the strip's one decode, a card's key and disk cache, the ones on screen first; while one is made its
//    tile shows what it last showed, else the film's card, else the photograph, never a blank.

import CoreText
import SwiftUI
import UIKit

/// The comparison's state: the photograph's candidates (`StockCompareChoice`), whether its window is open, its view
/// and its zoom, and the saved sets (`StockCompareSets`).
@MainActor
@Observable
final class StockCompare {
    static let shared = StockCompare()
    static let viewKey = "filmlab.stockCompare.view"
    static let setsKey = "filmlab.stockCompare.sets"

    /// The films, and the photograph they are of: another photograph starts with none (the owner, 2026-12-26).
    private(set) var choice = StockCompareChoice()
    var list: StockCompareList { choice.list }
    /// The comparison's window is open, or on its way in or out (`StockCompareWindow`).
    private(set) var isOpen = false
    /// The view last chosen, kept across launches.
    var view: StockCompareView {
        didSet { defaults.set(view.rawValue, forKey: Self.viewKey) }
    }
    /// One zoom for every picture (the default), or each its own.
    var linkedZoom = true {
        didSet { viewports = [:] }
    }
    /// The split's line, 0…1 of the picture's width.
    var split = 0.5
    /// The zoom by film; "" is the linked one.
    private(set) var viewports: [String: StockCompareViewport] = [:]
    /// The films saved under a name, kept across launches (`setsKey`).
    private(set) var sets: StockCompareSets {
        didSet { if sets != oldValue { defaults.set(sets.data, forKey: Self.setsKey) } }
    }
    /// Said once, in an alert, where a set is applied or saved: a film the catalogue no longer has, a set that could
    /// not be kept.
    var notice: Notice?
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var message: String
    }

    /// The develop page's photograph: what the comparison's window shows its films on (`host`).
    struct Source {
        let session: OpenFrameSession
        let strip: StockStrip
    }
    private(set) var source: Source?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var hosts = 0
    /// How many of the pages are on each strip (`appeared`).
    @ObservationIgnored private var pages: [ObjectIdentifier: Int] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        view = defaults.string(forKey: Self.viewKey).flatMap(StockCompareView.init(rawValue:)) ?? .sideBySide
        sets = StockCompareSets(data: defaults.data(forKey: Self.setsKey))
    }

    @discardableResult
    func toggle(_ film: String) -> StockCompareList.Toggled {
        let done = choice.list.toggle(film)
        viewports[film] = nil
        return done
    }

    /// None chosen.
    func clear() {
        choice.list.removeAll()
        viewports = [:]
    }

    /// Opened on the frame whose film is `current` (`StockCompareList.open(on:)`), at the fit. The window itself is
    /// `StockCompareWindow`'s to bring.
    func open(on current: String) {
        guard list.canOpen else { return }
        choice.list.open(on: current)
        viewports = [:]
        split = 0.5
        isOpen = true
    }

    /// The window on its way out (`StockCompareWindow.close`): Done, Esc, Use This.
    func close() { StockCompareWindow.shared.close() }
    /// The window is gone.
    func closed() { isOpen = false }

    func put(_ film: String, on side: StockCompareSide) { choice.list.put(film, on: side) }
    func show(_ film: String) { choice.list.show(film) }
    func show(number: Int) { choice.list.show(number: number) }
    func step(_ by: Int) { choice.list.step(by) }

    func viewport(_ film: String) -> StockCompareViewport { viewports[linkedZoom ? "" : film] ?? .fit }
    func setViewport(_ v: StockCompareViewport, for film: String) { viewports[linkedZoom ? "" : film] = v }

    // MARK: the photograph

    /// The develop page shows `session`'s photograph (`StockCompareHost`): the window follows it, and where it is
    /// another photograph its films are none — chosen again, or had from a saved set.
    func host(_ session: OpenFrameSession, _ strip: StockStrip) {
        if source?.session !== session || source?.strip !== strip { source = Source(session: session, strip: strip) }
        if choice.belongs(to: session.frameID.uuidString) { viewports = [:]; split = 0.5 }
    }
    func hosted() { hosts += 1 }
    /// The develop page is gone: gone from everywhere (the Library, the home page) the window closes; gone and made
    /// again at once it stays.
    func unhosted() {
        hosts -= 1
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hosts <= 0 else { return }
            self.hosts = 0
            self.source = nil
            StockCompareWindow.shared.close(animated: false)
        }
    }

    // MARK: the saved sets

    private var catalog: StockCatalog { .shared }

    /// The films now in, kept under `name` (a set that has the name holds them from now).
    func save(as name: String) {
        let films = list.films.map { StockCompareSet.Film(id: $0, name: catalog.stock($0)?.shortName ?? $0) }
        if case .refused = sets.save(name: name, films: films) {
            notice = Notice(title: L("This set was not saved"),
                            message: sets.sets.count >= StockCompareSets.most ? L("There are \(StockCompareSets.most) saved sets already. Delete one first.")
                                : L("A set needs a name and two to four films."))
        }
    }

    func rename(_ id: String, to name: String) {
        if !sets.rename(id, to: name), let clean = StockCompareSets.clean(name) {
            notice = Notice(title: L("This name is taken"), message: L("Another saved set is called “\(clean)”."))
        }
    }

    func delete(_ id: String) { sets.delete(id) }

    #if DEBUG
    /// A set kept as it is given (`--stock-compare-check`: one with a film the catalogue does not have).
    func keep(_ name: String, films: [StockCompareSet.Film]) -> String? {
        if case .added(let id) = sets.save(name: name, films: films) { return id }
        return nil
    }
    #endif

    /// A saved set's films on this photograph, in one click. A film the catalogue no longer has is said by name.
    func apply(_ id: String, current: String) {
        guard let set = sets.set(id), let applied = sets.applied(id, has: { catalog.stock($0) != nil }) else { return }
        choice.list.replace(with: applied.films)
        choice.list.open(on: current)
        viewports = [:]
        if !applied.missing.isEmpty {
            let names = applied.missing.joined(separator: L(", ", as: "a list"))
            notice = Notice(title: L("“\(set.name)” has films that are gone"),
                            message: applied.films.count >= StockCompareList.fewest
                                ? L("\(names): no longer in the film library, so not put in. The other \(applied.films.count) are.")
                                : L("\(names): no longer in the film library, so not put in. Fewer than two are left to compare."))
        }
    }

    /// The films the photograph before had in, on this one.
    func takeBefore(current: String) {
        choice.takeBefore()
        choice.list.open(on: current)
        viewports = [:]
    }

    // MARK: the pages on a strip

    /// The strip lets go of the comparison's cards when the last page on it goes: at a change of photograph the next
    /// frame's page is made more than once, and the one that went cleared what the one that stayed had just asked for,
    /// so its tiles were never rendered (2026-12-23, seen in a check copy: asked for, then none, for as long as it was open).
    func appeared(on strip: StockStrip) {
        pages[ObjectIdentifier(strip), default: 0] += 1
    }
    func disappeared(from strip: StockStrip) {
        let left = (pages[ObjectIdentifier(strip)] ?? 1) - 1
        pages[ObjectIdentifier(strip)] = left > 0 ? left : nil
        if left <= 0 { strip.compare([]) }
    }
}

/// The develop page tells the comparison whose photograph it shows (`StockCompare.host`): on the page whatever its
/// step, so the comparison's window follows the photograph and closes when the page is left. It draws nothing.
struct StockCompareHost: View {
    let session: OpenFrameSession
    let strip: StockStrip

    private struct Shown: Equatable { let session: ObjectIdentifier; let strip: ObjectIdentifier }

    var body: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onAppear { StockCompare.shared.hosted(); StockCompare.shared.host(session, strip) }
            .onDisappear { StockCompare.shared.unhosted() }
            .onChange(of: Shown(session: ObjectIdentifier(session), strip: ObjectIdentifier(strip))) { _, _ in
                StockCompare.shared.host(session, strip)
            }
    }
}

// MARK: - the way in, in the film strip

/// The film header's button: the comparison's window, from two films (brought forward where it is open already);
/// with fewer, what to do first.
struct StockCompareButton: View {
    let session: OpenFrameSession
    @State private var hint = false
    @Environment(\.openWindow) private var openWindow
    private var compare: StockCompare { .shared }

    var body: some View {
        let n = compare.list.count, ready = compare.list.canOpen
        Button {
            // Open already (its films taken out, or another photograph's): brought forward, to choose from there.
            if ready || compare.isOpen {
                if ready { compare.open(on: session.edit.params.filmStock) }
                StockCompareWindow.shared.show { openWindow(id: StockCompareWindow.sceneID) }
            } else { hint = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.split.2x1").font(.system(size: 10, weight: .semibold))
                Text(n > 0 ? L("Compare \(n)") : L("Compare"))
                    .font(Theme.Font.ui(11.5, .semibold)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .foregroundStyle(ready ? Theme.onSelection : Theme.secondaryText)
            .background(Capsule().fill(ready ? Theme.accent : Theme.card))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(ready ? L("Compare these films on this photo") : L("Put two to four films in with the ＋ on their cards"))
        .accessibilityLabel(L("Compare Films"))
        .accessibilityValue(n > 0 ? L("\(n) films to compare") : "")
        .accessibilityIdentifier("v5.develop.stock-compare")
        #if DEBUG && targetEnvironment(macCatalyst)
        // `--stock-compare-check` presses the button: its place is the header's, which a posted press does not find.
        .onAppear {
            if StockCompareProbe.on {
                StockCompareProbe.pressCompare = { [openWindow] film in
                    let compare = StockCompare.shared
                    guard compare.list.canOpen || compare.isOpen else { return }
                    if compare.list.canOpen { compare.open(on: film) }
                    StockCompareWindow.shared.show { openWindow(id: StockCompareWindow.sceneID) }
                }
            }
        }
        #endif
        .popover(isPresented: $hint) {
            Text(L("Put two to four films in with the ＋ on their cards, then compare them here."))
                .font(Theme.Font.ui(12.5)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 240).padding(14)
        }
    }
}

/// The saved sets' menu (the owner, 2026-12-26: "也可以让用户保存对比预设"), beside the film header's button and in the
/// comparison's bar: a set applied in one click, the films now in saved under a name, a set renamed or deleted.
struct StockCompareSetsMenu: View {
    let session: OpenFrameSession
    /// The film header's is the size of its button; the bar's of its chips.
    var height: CGFloat = 22
    /// In the comparison's window (`StockCompareNotice`).
    var side = false

    private enum Naming: Equatable { case save, rename(String) }
    @State private var naming: Naming?
    @State private var name = ""
    @State private var deleting: StockCompareSet?
    private var compare: StockCompare { .shared }

    var body: some View {
        let sets = compare.sets.sets, current = session.edit.params.filmStock
        Menu {
            ForEach(sets) { set in
                Button { compare.apply(set.id, current: current) } label: {
                    Text(verbatim: set.name + "  ·  " + L("\(set.films.count) films", as: "to compare"))
                }
            }
            if !compare.choice.before.isEmpty, compare.choice.before != compare.list.films {
                Button(L("The Last Photo’s Films")) { compare.takeBefore(current: current) }
            }
            if !sets.isEmpty || !compare.choice.before.isEmpty { Divider() }
            Button(L("Save These Films…")) {
                name = compare.sets.freeName(L("Compare", as: "a saved set"))
                naming = .save
            }
            .disabled(!compare.list.canOpen)
            if !sets.isEmpty {
                Menu(L("Rename")) {
                    ForEach(sets) { set in Button { name = set.name; naming = .rename(set.id) } label: { Text(verbatim: set.name) } }
                }
                Menu(L("Delete")) {
                    ForEach(sets) { set in Button(role: .destructive) { deleting = set } label: { Text(verbatim: set.name) } }
                }
            }
            if !compare.list.films.isEmpty {
                Divider()
                Button(L("Clear the Chosen Films")) { compare.clear() }
            }
        } label: {
            Image(systemName: "bookmark").font(.system(size: height * 0.48, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: height + 4, height: height)
                .background(Capsule().fill(Theme.card))
                .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .help(L("Saved sets of films to compare"))
        .accessibilityLabel(L("Saved Compare Sets"))
        .accessibilityIdentifier("v5.develop.stock-compare.sets")
        .alert(naming == .save ? L("Save These Films") : L("Rename"), isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField(L("Name"), text: $name)
            Button(L("Save")) {
                switch naming {
                case .save: compare.save(as: name)
                case .rename(let id): compare.rename(id, to: name)
                case nil: break
                }
                naming = nil
            }
            Button(L("Cancel"), role: .cancel) { naming = nil }
        } message: {
            if naming == .save { Text(L("A set with the same name is replaced.")) }
        }
        .alert(L("Delete “\(deleting?.name ?? "")”?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(L("Delete"), role: .destructive) { if let deleting { compare.delete(deleting.id) }; deleting = nil }
            Button(L("Cancel"), role: .cancel) { deleting = nil }
        }
        .modifier(StockCompareNotice(side: side))
    }
}

/// What the comparison has to say once (`StockCompare.notice`): on the window that asked.
struct StockCompareNotice: ViewModifier {
    /// In the comparison's window; false: the main one. One of the two says it: the one in front.
    let side: Bool
    func body(content: Content) -> some View {
        let compare = StockCompare.shared
        let mine = StockCompareWindow.shared.isKey == side
        content.alert(compare.notice?.title ?? "", isPresented: Binding(get: { compare.notice != nil && mine }, set: { if !$0 { compare.notice = nil } })) {
            Button(L("OK")) { compare.notice = nil }
        } message: {
            Text(verbatim: compare.notice?.message ?? "")
        }
    }
}

/// A film card's mark for the compare, in its picture's foot-left corner: its number while it is a candidate (a click
/// takes it out), a ＋ while it is not and there is room — under the pointer, and on every card while films are being
/// put in (one is in already, or the comparison's window is open), so the second and the third need no hover.
///
/// **The whole corner is the mark's** (`zone`; the owner, 2026-12-26: "有时候点击加号的时候会点不上"). Measured in a
/// check copy that day (`--stock-compare-check`, a press every 3 pt): of the 18 pt disc that was drawn, only some 13 pt
/// about a point 3 pt left of its middle took the press; everywhere else on the disc, and anywhere a pixel off it, the
/// press went through to the card under it and chose that film for the photograph instead. So the mark is a zone that
/// reaches the picture's own corner, every press in it the mark's and none the card's.
struct StockCompareMark: View {
    let film: String
    let hovered: Bool
    private var compare: StockCompare { .shared }

    /// The corner of the picture that is the mark's, and the disc drawn in it.
    static let zone = CGSize(width: 32, height: 30)
    static let disc: CGFloat = 20
    static let inset: CGFloat = 4

    var body: some View {
        let number = compare.list.number(of: film)
        let picking = !compare.list.films.isEmpty || compare.isOpen
        if number != nil || ((hovered || picking) && !compare.list.isFull) {
            ZStack(alignment: .bottomLeading) {
                Color.clear
                Group {
                    if let number {
                        StockCompareNumber(number: number, size: Self.disc)
                    } else {
                        Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                            .frame(width: Self.disc, height: Self.disc)
                            .background(Circle().fill(Color.black.opacity(0.62)))
                            .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.2))
                            // Quieter on the cards the pointer is not over.
                            .opacity(hovered ? 1 : 0.6)
                    }
                }
                .padding(.leading, Self.inset).padding(.bottom, Self.inset)
                .allowsHitTesting(false)
            }
            .frame(width: Self.zone.width, height: Self.zone.height)
            .contentShape(Rectangle())
            .onTapGesture { compare.toggle(film) }
            .help(number != nil ? L("Remove from Compare") : L("Add to Compare"))
            .accessibilityElement()
            .accessibilityLabel(number != nil ? L("Remove from Compare") : L("Add to Compare"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { compare.toggle(film) }
        }
    }
}

/// A candidate's number: the accent's disc, its number in the selection's ink — **its ink in the disc's middle** (the
/// owner, 2026-12-26: "选择胶片后数字有点偏移"). As text the digit was centred by its line box and its advance: a line
/// box is taller above the digits than under them and a "1" is narrower than its advance, so each digit sat a little
/// off, and by another amount at each size. It is drawn as its glyph's outline, the outline's own box centred.
struct StockCompareNumber: View {
    let number: Int
    var size: CGFloat = 18
    var body: some View {
        StockCompareDigit(number: number)
            .fill(Color.black.opacity(0.85))
            .frame(width: size, height: size)
            .background(Circle().fill(Theme.accent))
            .shadow(color: .black.opacity(0.45), radius: 1.5, y: 0.5)
            .accessibilityLabel(Text(verbatim: "\(number)"))
    }
}

/// A number's outline in the system's rounded heavy face, its own box in the middle of the frame, 0.62 of the frame tall
/// as a font (the digits' height is some 0.44 of the disc).
struct StockCompareDigit: Shape {
    let number: Int

    func path(in rect: CGRect) -> Path {
        let outline = Self.outline("\(number)", fontSize: min(rect.width, rect.height) * 0.62)
        let box = outline.boundingRect
        guard !box.isEmpty else { return Path() }
        return outline.offsetBy(dx: rect.midX - box.midX, dy: rect.midY - box.midY)
    }

    /// The glyphs' outlines side by side, y down.
    static func outline(_ text: String, fontSize: CGFloat) -> Path {
        let base = UIFont.systemFont(ofSize: fontSize, weight: .heavy)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: fontSize) } ?? base
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var path = Path()
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &places)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let any = attributes[kCTFontAttributeName as String] else { continue }
            let runFont = any as! CTFont
            for i in 0..<count {
                // Core Text's y runs up: turned over, each glyph at its place on the line.
                var turn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: places[i].x, ty: -places[i].y)
                if let glyph = CTFontCreatePathForGlyph(runFont, glyphs[i], &turn) { path.addPath(Path(glyph)) }
            }
        }
        return path
    }
}

// MARK: - the page

struct StockCompareStage: View {
    let session: OpenFrameSession
    let strip: StockStrip
    private var compare: StockCompare { .shared }
    private var catalog: StockCatalog { .shared }

    /// A wheel's or a pinch's start, and a drag's.
    @State private var zoomBase: StockCompareViewport?
    @State private var dragBase: StockCompareViewport?
    /// The strip this page appeared on: the one it lets go of.
    @State private var mine: StockStrip?
    #if SPK_ENGINE
    /// The candidates' renders at full size, made as the zoom asks (`StockCompareFull`).
    @State private var full = StockCompareFull()
    #endif

    private static let gap: CGFloat = 18
    private static let label: CGFloat = 46
    private static let margin: CGFloat = 22

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(Theme.rule).frame(height: 0.5)
            GeometryReader { room in
                Group {
                    if compare.list.canOpen { content(room.size) } else { choose }
                }
                .frame(width: room.size.width, height: room.size.height)
            }
            if compare.list.canOpen { hintLine }
        }
        .background(Theme.well)
        .background { keys }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("v5.develop.stock-compare.page")
        .onAppear { mine = strip; compare.appeared(on: strip); ask() }
        .onDisappear {
            #if SPK_ENGINE
            full.closeAll()
            #endif
            compare.disappeared(from: mine ?? strip)
            mine = nil
        }
        .onChange(of: compare.list) { _, l in
            ask()
            #if SPK_ENGINE
            full.keep(Set(l.films))
            #endif
        }
        .onChange(of: compare.view) { _, _ in ask() }
        .onChange(of: session.edit, initial: true) { _, edit in
            if strip.edit != edit { strip.edit = edit }
        }
        .onChange(of: session.edit.appliesFilm) { _, on in if !on { compare.close() } }
    }

    /// Fewer than two films (another photograph, or the films taken out): how to choose them, and the saved sets to
    /// have in one click.
    private var choose: some View {
        let sets = compare.sets.sets, before = compare.choice.before, current = session.edit.params.filmStock
        let n = compare.list.count
        return VStack(spacing: 14) {
            Image(systemName: "square.split.2x1").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.dim)
            Text(n == 1 ? L("Choose one more film") : L("Choose films for this photo"))
                .font(Theme.Font.ui(17, .semibold)).foregroundStyle(Theme.text)
            Text(L("In the main window, click the ＋ on two to four film cards."))
                .font(Theme.Font.ui(13)).foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if !sets.isEmpty || !before.isEmpty {
                VStack(spacing: 8) {
                    Text(L("Or use a saved set")).font(Theme.Font.ui(11.5, .medium)).foregroundStyle(Theme.dim)
                    StockCompareFlow(spacing: 8) {
                        if !before.isEmpty {
                            setChip(L("The Last Photo’s Films"), symbol: "clock.arrow.circlepath") { compare.takeBefore(current: current) }
                                .accessibilityIdentifier("v5.develop.stock-compare.before")
                        }
                        ForEach(sets) { set in
                            setChip(set.name, symbol: "bookmark") { compare.apply(set.id, current: current) }
                        }
                    }
                    .frame(maxWidth: 560)
                }
                .padding(.top, 10)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("v5.develop.stock-compare.choose")
    }

    private func setChip(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Theme.dim)
                Text(verbatim: title).font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            }
            .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(Theme.card))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The candidates' pictures, the ones this view shows first.
    private func ask() {
        let l = compare.list
        let first: [String] = switch compare.view {
        case .sideBySide: l.films
        case .split: [l.left, l.right].compactMap { $0 }
        case .single: [l.showing].compactMap { $0 }
        }
        let order = first + l.films.filter { !first.contains($0) }
        strip.compare(order.map(StockPreviewRules.compareCard))
    }

    // MARK: the bar

    private var bar: some View {
        HStack(spacing: 12) {
            Text(L("Compare Films")).font(Theme.Font.ui(14, .bold)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
            Text(subtitle).font(Theme.Font.ui(12.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
            Spacer(minLength: 8)
            if compare.list.canOpen {
                viewPicker
                // The side-by-side's alone (the split and the one-by-one show one picture); its room kept, so the
                // bar does not move as the views change.
                chip(L("Linked Zoom"), on: compare.linkedZoom) { compare.linkedZoom.toggle() }
                    .help(L("Zoom every picture to the same place"))
                    .opacity(compare.view == .sideBySide ? 1 : 0)
                    .allowsHitTesting(compare.view == .sideBySide)
                    .accessibilityHidden(compare.view != .sideBySide)
            }
            StockCompareSetsMenu(session: session, height: 26, side: true)
            Button { compare.close() } label: {
                Text(L("Done")).font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).frame(height: 26)
                    .overlay(Capsule().stroke(Theme.rule, lineWidth: 1))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(L("Close Compare") + " (esc)")
            .accessibilityIdentifier("v5.develop.stock-compare.done")
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(Theme.background)
    }

    private var subtitle: String {
        let l = compare.list
        guard l.canOpen else { return "" }
        switch compare.view {
        case .sideBySide: return L("\(l.count) films · the same photo, the same settings")
        case .split: return L("Drag the line between them")
        case .single:
            let at = l.showing.flatMap { l.number(of: $0) } ?? 1
            return L("\(at) of \(l.count)")
        }
    }

    private var viewPicker: some View {
        HStack(spacing: 2) {
            ForEach(StockCompareView.allCases, id: \.self) { v in
                let on = compare.view == v
                Button { compare.view = v } label: {
                    HStack(spacing: 5) {
                        Image(systemName: Self.symbol(v)).font(.system(size: 11, weight: .semibold))
                        Text(Self.title(v)).font(Theme.Font.ui(12, on ? .semibold : .medium)).lineLimit(1).fixedSize()
                    }
                    .padding(.horizontal, 10).frame(height: 24)
                    .foregroundStyle(on ? Theme.onSelection : Theme.secondaryText)
                    .background(Capsule().fill(on ? Theme.selection : Color.clear))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("v5.develop.stock-compare.view." + v.rawValue)
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.card))
    }

    static func title(_ v: StockCompareView) -> String {
        switch v {
        case .sideBySide: L("Side by Side")
        case .split: L("Split", as: "a compare")
        case .single: L("One by One")
        }
    }

    private static func symbol(_ v: StockCompareView) -> String {
        switch v {
        case .sideBySide: "square.grid.2x2"
        case .split: "rectangle.split.2x1"
        case .single: "photo"
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Theme.Font.ui(12, .semibold))
                .foregroundStyle(on ? Theme.accent : Theme.secondaryText)
                .padding(.horizontal, 10).frame(height: 24)
                .overlay(Capsule().stroke(on ? Theme.accent : Theme.rule, lineWidth: 1.2))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var hintLine: some View {
        let n = compare.list.count
        let text: String = switch compare.view {
        case .sideBySide: L("Scroll over any picture to zoom · Double-click to zoom in and back · 1–\(n) shows one alone")
        case .split: L("Drag the line · Choose each side's film under the picture · 1–\(n) puts a film on the right")
        case .single: L("1–\(n) or ← → switch in place · Return keeps this film")
        }
        return HStack {
            Text(text).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 28)
        .background(Theme.background)
    }

    // MARK: the views

    @ViewBuilder private func content(_ room: CGSize) -> some View {
        switch compare.view {
        case .sideBySide: sideBySide(room)
        case .split: split(room)
        case .single: single(room)
        }
    }

    private func sideBySide(_ room: CGSize) -> some View {
        let films = compare.list.films
        let plan = StockCompareGrid.plan(count: films.count, aspect: Double(aspect),
                                         width: Double(room.width - 2 * Self.margin), height: Double(room.height - 2 * Self.margin),
                                         gap: Double(Self.gap), label: Double(Self.label))
        let size = CGSize(width: plan.width, height: plan.height)
        let rows = stride(from: 0, to: films.count, by: max(plan.columns, 1)).map { Array(films[$0..<min($0 + plan.columns, films.count)]) }
        return VStack(spacing: Self.gap) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: Self.gap) {
                    ForEach(row, id: \.self) { film in tile(film, size: size) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tile(_ film: String, size: CGSize) -> some View {
        VStack(spacing: 0) {
            zoomable(picture(film, size: size), film: film, size: size)
                .overlay(alignment: .topLeading) {
                    if let n = compare.list.number(of: film) { StockCompareNumber(number: n, size: 20).padding(9).allowsHitTesting(false) }
                }
                .overlay(alignment: .topTrailing) {
                    Button { compare.toggle(film) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.9))
                            .frame(width: 22, height: 22).background(Circle().fill(Color.black.opacity(0.55)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain).padding(8)
                    .help(L("Remove from Compare"))
                    .accessibilityLabel(L("Remove from Compare"))
                }
            caption(film).frame(width: size.width, height: Self.label)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name(film))
    }

    private func caption(_ film: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: name(film)).font(Theme.Font.ui(13.5, .bold)).foregroundStyle(Theme.text).lineLimit(1)
                    // No 当前 here: the button at this line's end reads 已在用 for the same film, which is the same
                    // thing said once (2026-12-26). 分割 and 单张 have no such button and keep the word.
                }
                Text(verbatim: paper(film)).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            keepButton(film)
        }
        .padding(.top, 8)
    }

    private var currentTag: some View {
        // The film already on the photograph: a fact, not something to act on, so a quiet outline and not the amber
        // plate an alert would wear (2026-12-26).
        Text(L("Current")).font(Theme.Font.ui(10.5, .semibold)).foregroundStyle(Color.white.opacity(0.85))
            .padding(.horizontal, 6).frame(height: 16)
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
            .fixedSize()
    }

    private func keepButton(_ film: String, title: String? = nil) -> some View {
        let current = isCurrent(film)
        return Button { keep(film) } label: {
            Text(current ? L("In Use") : (title ?? L("Use This")))
                .font(Theme.Font.ui(12, .semibold))
                .foregroundStyle(current ? Theme.dim : Theme.accent)
                .padding(.horizontal, 11).frame(height: 26)
                .overlay(Capsule().stroke(current ? Theme.rule : Theme.accent, lineWidth: 1.2))
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .disabled(current)
        .accessibilityIdentifier("v5.develop.stock-compare.keep." + film)
    }

    // MARK: split

    private func split(_ room: CGSize) -> some View {
        let l = compare.list
        let under: CGFloat = 52
        let size = fitted(aspect, in: CGSize(width: room.width - 2 * Self.margin, height: room.height - 2 * Self.margin - under))
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if let left = l.left, let right = l.right {
                splitPicture(left: left, right: right, size: size)
                HStack(spacing: 10) {
                    sidePicker(.left, film: left)
                    Spacer(minLength: 8)
                    sidePicker(.right, film: right)
                }
                .frame(width: size.width, height: under)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func splitPicture(left: String, right: String, size: CGSize) -> some View {
        let x = size.width * compare.split
        return ZStack(alignment: .topLeading) {
            zoomable(picture(right, size: size), film: right, size: size, linked: true)
            picture(left, size: size)
                .mask(alignment: .leading) { Rectangle().frame(width: x) }
                .allowsHitTesting(false)
            // The line and its knob; the drag is the knob's whole height, 28 pt wide.
            Rectangle().fill(Color.white).frame(width: 2, height: size.height)
                .shadow(color: .black.opacity(0.6), radius: 3)
                .offset(x: x - 1)
                .allowsHitTesting(false)
            Image(systemName: "chevron.left.chevron.right")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(Color.black.opacity(0.8))
                .frame(width: 32, height: 32).background(Circle().fill(Color.white))
                .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                .offset(x: x - 16, y: size.height / 2 - 16)
                .allowsHitTesting(false)
            Color.clear.frame(width: 28, height: size.height).contentShape(Rectangle())
                .offset(x: x - 14)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("stock-compare.split")).onChanged { v in
                    compare.split = min(max(Double(v.location.x / max(size.width, 1)), 0.02), 0.98)
                })
                .accessibilityElement()
                .accessibilityLabel(L("Split line"))
                .accessibilityValue("\(Int((compare.split * 100).rounded())) %")
                .accessibilityAdjustableAction { d in
                    compare.split = min(max(compare.split + (d == .increment ? 0.05 : -0.05), 0.02), 0.98)
                }
            sideLabel(left, alignment: .leading).padding(10).allowsHitTesting(false)
            sideLabel(right, alignment: .trailing).padding(10).frame(width: size.width, alignment: .trailing).allowsHitTesting(false)
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "stock-compare.split")
        .clipped()
    }

    private func sideLabel(_ film: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: name(film)).font(Theme.Font.ui(13, .bold))
                if isCurrent(film) { currentTag }
            }
            Text(verbatim: paper(film)).font(Theme.Font.ui(11)).opacity(0.75)
        }
        .foregroundStyle(Color.white)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.6)))
    }

    /// A side's film, chosen among the candidates, and Use This beside it.
    private func sidePicker(_ side: StockCompareSide, film: String) -> some View {
        let menu = Menu {
            ForEach(compare.list.films, id: \.self) { f in
                Button {
                    compare.put(f, on: side)
                } label: {
                    if f == film { Label(name(f), systemImage: "checkmark") } else { Text(verbatim: name(f)) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(side == .left ? L("Left") : L("Right")).foregroundStyle(Theme.dim)
                Text(verbatim: name(film)).foregroundStyle(Theme.text)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
            }
            .font(Theme.Font.ui(12.5, .semibold))
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(Theme.card))
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .accessibilityLabel(side == .left ? L("Left") : L("Right"))
        .accessibilityValue(name(film))
        return HStack(spacing: 8) {
            if side == .left { menu; keepButton(film) } else { keepButton(film); menu }
        }
    }

    // MARK: one by one

    private func single(_ room: CGSize) -> some View {
        let l = compare.list
        let strip: CGFloat = 118
        let size = fitted(aspect, in: CGSize(width: room.width - 2 * Self.margin, height: room.height - 2 * Self.margin + 8 - strip))
        return VStack(spacing: 0) {
            ZStack {
                if let film = l.showing {
                    zoomable(picture(film, size: size), film: film, size: size, linked: true)
                        .overlay(alignment: .bottom) {
                            HStack(spacing: 6) {
                                Text(verbatim: name(film)).font(Theme.Font.ui(14, .bold))
                                Text(verbatim: paper(film)).font(Theme.Font.ui(12)).opacity(0.75)
                                if isCurrent(film) { currentTag }
                            }
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14).frame(height: 32)
                            .background(Capsule().fill(Color.black.opacity(0.62)))
                            .padding(.bottom, 14)
                            .allowsHitTesting(false)
                        }
                        .overlay(alignment: .topTrailing) { keepButton(film).background(Capsule().fill(Theme.background.opacity(0.85))).padding(10) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 14) {
                ForEach(l.films, id: \.self) { film in thumb(film) }
            }
            .frame(maxWidth: .infinity)
            .frame(height: strip)
            .background(Theme.background.opacity(0.6))
        }
    }

    private func thumb(_ film: String) -> some View {
        let on = compare.list.showing == film
        let p = pictures(film)
        return Button { compare.show(film) } label: {
            VStack(spacing: 6) {
                ZStack {
                    Theme.card
                    if let shown = p.image ?? p.placeholder { Image(uiImage: shown).resizable().scaledToFill() }
                }
                .frame(width: 92, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(on ? Theme.accent : Color.clear, lineWidth: 2.5))
                .overlay(alignment: .topLeading) {
                    if let n = compare.list.number(of: film) { StockCompareNumber(number: n, size: 17).padding(4) }
                }
                Text(verbatim: name(film)).font(Theme.Font.ui(11.5, on ? .bold : .medium))
                    .foregroundStyle(on ? Theme.accent : Theme.secondaryText).lineLimit(1)
                    .frame(width: 104)
            }
            .opacity(on ? 1 : 0.8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name(film))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: the pictures

    private func picture(_ film: String, size: CGSize) -> some View {
        let p = pictures(film)
        #if SPK_ENGINE
        // Only over the made picture, whose pixels it goes past; never over a stand-in.
        let sharp = p.image == nil ? nil : StockPreviewRules.compareFullEdit(film, from: session.edit).map { full.view(film, edit: $0, session: session) }
        return StockComparePicture(image: p.image, placeholder: p.placeholder, rendering: p.rendering,
                                   viewport: compare.viewport(film), size: size, full: sharp)
        #else
        return StockComparePicture(image: p.image, placeholder: p.placeholder, rendering: p.rendering,
                                   viewport: compare.viewport(film), size: size)
        #endif
    }

    /// A candidate's picture where it is made; else what stands in for it — its last, the film's card, the photograph.
    private func pictures(_ film: String) -> (image: UIImage?, placeholder: UIImage?, rendering: Bool) {
        let state = strip.state(StockPreviewRules.compareCard(film))
        if case .ready(let image) = state { return (image, nil, false) }
        let card = StockPanelMemo.shared.films.first { $0.film == film }.flatMap { strip.state($0).image }
        return (nil, state.image ?? card ?? photograph, state != .failed)
    }

    private var photograph: UIImage? {
        guard let frame = session.frame else { return nil }
        let picture = session.developed?.picture ?? frame.shownDevelop?.picture ?? frame.picture
        return ThumbnailStore.shared.cachedAny(picture) ?? (picture == frame.picture ? nil : ThumbnailStore.shared.cachedAny(frame.picture))
    }

    /// The photograph's shape as the candidates show it: a made picture's, else a card's (cut to the card's cover, it
    /// keeps the picture's shape), else the stand-in's.
    private var aspect: CGFloat {
        for film in compare.list.films {
            let p = pictures(film)
            if let i = p.image ?? p.placeholder, i.size.height > 0 { return i.size.width / i.size.height }
        }
        return 1.5
    }

    private func fitted(_ aspect: CGFloat, in room: CGSize) -> CGSize {
        let w = max(room.width, 1), h = max(room.height, 1)
        return w / h > aspect ? CGSize(width: h * aspect, height: h) : CGSize(width: w, height: w / aspect)
    }

    // MARK: the zoom

    /// The wheel, a pinch, a drag and a double click on a picture; `linked`: the view has one picture's viewport
    /// whatever the setting (the split's two films are one picture, the one-by-one's one at a time).
    private func zoomable<V: View>(_ view: V, film: String, size: CGSize, linked: Bool = false) -> some View {
        let key = linked ? "" : film
        func get() -> StockCompareViewport { linked ? (compare.viewports[""] ?? .fit) : compare.viewport(key) }
        func set(_ v: StockCompareViewport) {
            if linked, !compare.linkedZoom { compare.linkedZoom = true }
            compare.setViewport(v, for: key)
        }
        return view
            .macScrollZoom { phase, travel, at in
                switch phase {
                case .began: zoomBase = get()
                case .changed:
                    guard let base = zoomBase else { return }
                    set(base.zoomed(to: base.scale * exp(Double(travel) * 0.006), aboutX: Double(at.x), y: Double(at.y),
                                    width: Double(size.width), height: Double(size.height)))
                case .ended: zoomBase = nil
                }
            }
            .gesture(SpatialTapGesture(count: 2).onEnded { tap in
                let now = get()
                let next = now.scale > 1.01 ? StockCompareViewport.fit
                    : now.zoomed(to: 2.5, aboutX: Double(tap.location.x), y: Double(tap.location.y),
                                 width: Double(size.width), height: Double(size.height))
                withAnimation(.easeOut(duration: 0.18)) { set(next) }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 3).onChanged { drag in
                let base = dragBase ?? get()
                guard base.scale > 1.001 else { return }
                if dragBase == nil { dragBase = base }
                set(StockCompareViewport.panned(base, dx: Double(drag.translation.width), dy: Double(drag.translation.height),
                                                width: Double(size.width), height: Double(size.height)))
            }.onEnded { _ in dragBase = nil })
            .simultaneousGesture(MagnifyGesture().onChanged { m in
                let base = zoomBase ?? get()
                if zoomBase == nil { zoomBase = base }
                set(base.zoomed(to: base.scale * Double(m.magnification), aboutX: Double(m.startLocation.x), y: Double(m.startLocation.y),
                                width: Double(size.width), height: Double(size.height)))
            }.onEnded { _ in zoomBase = nil })
    }

    // MARK: keeping one

    private func isCurrent(_ film: String) -> Bool { film == session.edit.params.filmStock }

    /// As a tap on the film's card: the film loaded, on its own paper (`StockPreviewRules.pick`).
    private func keep(_ film: String) {
        guard case .film(let id)? = StockPreviewRules.pick(StockPreviewRules.compareCard(film), film: session.edit.params.filmStock, paper: "") else { return }
        session.change { $0.params.load(film: id) }
        if let stock = catalog.stock(id) { FilmLabTelemetry.send(.stockApplied, ["stock": stock.shortName]) }
        // Chosen: the comparison is done, and the main window is in front with the film on the photograph.
        compare.close()
    }

    private func name(_ film: String) -> String { catalog.stock(film)?.shortName ?? film }

    /// The paper a candidate is printed on, as the film header names it (No Paper, the DI, a slide's scan).
    private func paper(_ film: String) -> String {
        let edit = StockPreviewRules.edit(StockPreviewRules.compareCard(film), from: session.edit)
        let parts = ClipboardGroup.filmAndPaper.summary(of: edit).components(separatedBy: " · ")
        return parts.count > 1 ? parts[1] : ""
    }

    // MARK: the keys

    /// The window's keys, its alone while it is in front (`MacShortcutRegistry.side`: the main window's keys are
    /// not pressed from here, nor these from there): Esc closes, 1–4 are the candidates, ← → and Return the one-by-one's.
    @ViewBuilder private var keys: some View {
        let l = compare.list
        MacKeyRegistration(specs: [MacKeySpec(input: UIKeyCommand.inputEscape)], title: L("Close Compare"), enabled: true) { compare.close() }
            .frame(width: 0, height: 0)
        ForEach(1...StockCompareList.most, id: \.self) { n in
            MacKeyRegistration(specs: [MacKeySpec(input: "\(n)")], title: L("Compare Film \(n)"), enabled: l.canOpen && n <= l.count) { number(n) }
                .frame(width: 0, height: 0)
        }
        MacKeyRegistration(specs: [MacKeySpec(input: UIKeyCommand.inputLeftArrow)], title: L("Previous Film"),
                           enabled: l.canOpen && compare.view == .single) { compare.step(-1) }
            .frame(width: 0, height: 0)
        MacKeyRegistration(specs: [MacKeySpec(input: UIKeyCommand.inputRightArrow)], title: L("Next Film"),
                           enabled: l.canOpen && compare.view == .single) { compare.step(1) }
            .frame(width: 0, height: 0)
        MacKeyRegistration(specs: [MacKeySpec(input: "\r")], title: L("Use This Film"),
                           enabled: l.canOpen && compare.view == .single) { if let f = compare.list.showing { keep(f) } }
            .frame(width: 0, height: 0)
    }

    private func number(_ n: Int) {
        guard n >= 1, n <= compare.list.count else { return }
        let film = compare.list.films[n - 1]
        switch compare.view {
        case .sideBySide:
            compare.show(film)
            compare.view = .single
        case .split:
            compare.put(film, on: .right)
        case .single:
            compare.show(number: n)
        }
    }
}

/// One candidate's picture in its frame, zoomed by its viewport: the made picture, or its stand-in under a small
/// spinner at the foot (the spinner never over the place being compared); zoomed past the picture's own pixels, the
/// part on screen of its film's render at full size over it (`full`).
struct StockComparePicture: View {
    let image: UIImage?
    let placeholder: UIImage?
    let rendering: Bool
    let viewport: StockCompareViewport
    let size: CGSize
    #if SPK_ENGINE
    var full: FullView? = nil
    @Environment(\.displayScale) private var screenScale
    #endif

    var body: some View {
        let shown = image ?? placeholder
        let o = viewport.offset(width: Double(size.width), height: Double(size.height))
        ZStack(alignment: .topLeading) {
            Theme.card
            if let shown {
                Image(uiImage: shown).resizable().interpolation(.high)
                    .frame(width: size.width * viewport.scale, height: size.height * viewport.scale)
                    .offset(x: o.x, y: o.y)
                    .frame(width: size.width, height: size.height)
            }
            #if SPK_ENGINE
            if let d = shownDetail {
                let at = viewport.placed((Double(d.rect.minX), Double(d.rect.minY), Double(d.rect.width), Double(d.rect.height)),
                                         width: Double(size.width), height: Double(size.height))
                Image(decorative: d.image, scale: 1).resizable().interpolation(.high)
                    .frame(width: at.width, height: at.height)
                    .offset(x: at.x, y: at.y)
                    .allowsHitTesting(false)
            }
            #endif
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay(alignment: .bottomTrailing) {
            if image == nil, rendering {
                ProgressView().controlSize(.small).tint(.white)
                    .padding(6).background(Circle().fill(Color.black.opacity(0.5))).padding(8)
                    .accessibilityLabel(L("Developing"))
            }
        }
        #if SPK_ENGINE
        .overlay(alignment: .bottomLeading) {
            if let words = fullWords {
                Text(words).font(Theme.Font.ui(11, .medium)).foregroundStyle(Color.white)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(Color.black.opacity(0.62))).padding(8)
                    .allowsHitTesting(false)
            }
        }
        // Asked once the picture rests: the render found or made, then the part on screen read at the screen's pixels.
        .task(id: FullKey(viewport: viewport, size: size, wanted: wantsFull, ready: full?.state == .ready)) {
            guard let full else { return }
            guard wantsFull else { full.unwant(); return }
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            full.want()
            let v = viewport.visible
            full.show(FullView.Ask(rect: CGRect(x: v.x, y: v.y, width: v.width, height: v.height),
                                   pixels: PixelSize(width: max(1, Int((size.width * screenScale).rounded(.up))),
                                                     height: max(1, Int((size.height * screenScale).rounded(.up)))),
                                   adjustments: Adjustments()))
        }
        #endif
        .contentShape(Rectangle())
    }

    #if SPK_ENGINE
    private struct FullKey: Equatable {
        var viewport: StockCompareViewport
        var size: CGSize
        var wanted: Bool
        var ready: Bool
    }

    /// Past the made picture's own pixels.
    private var wantsFull: Bool {
        guard let image, full != nil else { return false }
        return viewport.needsFull(width: Double(size.width), screenScale: Double(screenScale), pixels: Double(image.size.width * image.scale))
    }

    /// The detail, where it is of this picture: the render's shape is the card's (a render of another framing is never laid
    /// over it), and the zoom still past the card's pixels.
    private var shownDetail: FullView.Detail? {
        guard wantsFull, let full, let d = full.detail, let image, let made = full.finishedSize, made.height > 0, image.size.height > 0 else { return nil }
        let a = Double(made.width) / Double(made.height), b = Double(image.size.width / image.size.height)
        return abs(a / b - 1) < 0.01 ? d : nil
    }

    /// How far the render at full size is, while the zoom waits on it.
    private var fullWords: String? {
        guard wantsFull, let full else { return nil }
        switch full.state {
        case .rendering(let f):
            let done = "\(Int((f * 100).rounded()))%"
            return L("Developing full size · \(done)")
        case .waiting(let why): return L(shown: why)
        case .failed: return L("Full size unavailable")
        case .ready: return full.detail == nil ? nil : L("Full size")
        case .off: return nil
        }
    }
    #endif
}

#if SPK_ENGINE
/// The candidates' renders at full size: one `FullView` a film, of its candidate's edit (`StockPreviewRules.compareFullEdit`),
/// made again when that edit moves; each a file of the renders' cache, kept from its limit while the page holds it
/// (`FullView.comparePinned`).
@MainActor
@Observable
final class StockCompareFull {
    @ObservationIgnored private var views: [String: (edit: FrameEdit, view: FullView)] = [:]
    @ObservationIgnored private static var open: [ObjectIdentifier: StockCompareFull] = [:]

    init() {
        FullView.comparePinned = {
            Set(StockCompareFull.open.values.flatMap { $0.views.values.compactMap(\.view.pinnedName) })
        }
    }

    func view(_ film: String, edit: FrameEdit, session: OpenFrameSession) -> FullView {
        Self.open[ObjectIdentifier(self)] = self
        if let kept = views[film], kept.edit == edit { return kept.view }
        views[film]?.view.close()
        let made = session.fullView(of: edit)
        views[film] = (edit, made)
        return made
    }

    /// Only these films' renders go on: the others' jobs are let go (their files stay, the cache's).
    func keep(_ films: Set<String>) {
        for (film, kept) in views where !films.contains(film) {
            kept.view.close()
            views[film] = nil
        }
    }

    func closeAll() {
        for kept in views.values { kept.view.close() }
        views = [:]
        Self.open[ObjectIdentifier(self)] = nil
    }
}
#endif

/// Chips laid in rows, each row centred: the saved sets on the window's empty page.
struct StockCompareFlow: Layout {
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews, width: CGFloat) -> [(items: [(Int, CGSize)], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [(Int, CGSize)], width: CGFloat, height: CGFloat)] = []
        for (i, v) in subviews.enumerated() {
            let size = v.sizeThatFits(.unspecified)
            if var last = rows.last, last.width + spacing + size.width <= width {
                last.items.append((i, size)); last.width += spacing + size.width; last.height = max(last.height, size.height)
                rows[rows.count - 1] = last
            } else {
                rows.append(([(i, size)], size.width, size.height))
            }
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let laid = rows(subviews, width: width)
        let height = laid.map(\.height).reduce(0, +) + spacing * CGFloat(max(laid.count - 1, 0))
        return CGSize(width: min(width, laid.map(\.width).max() ?? 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.midX - row.width / 2
            for (i, size) in row.items {
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
}
