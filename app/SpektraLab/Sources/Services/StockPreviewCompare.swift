//  StockPreviewCompare.swift — 胶片对比: a few films on the same photograph, side by side, to keep one.
//
//  The owner, 2026-12-21: "我有时候选胶片的样式会有点选择困难症，能不能搞个对比的页面啊，可以选择几款心仪的，然后可以对比"; and,
//  shown three mock-ups (side by side, a split line, one large with a strip under it): "这几种视图都给到用户" — all three,
//  the person's to switch between. This file is the part with no pixel and no page in it, so
//  `tools/stock_compare_selftest.swift` holds it to its rules on a Mac:
//
//  - **Two to four films** (`StockCompareList.most`, `.fewest`). A film is put in and taken out from its card in the
//    film strip (its ＋, its number, its right-click menu); a fifth is refused, never swapped for the first. The
//    candidates keep the order they were put in: their numbers on the cards are their numbers on the page, and
//    1–4 on the keyboard.
//  - **The compare is the frame's own film beside the others** (`open(on:)`): opened, the side-by-side shows the
//    candidates in their order; the split puts the frame's film on the left where it is a candidate, the next one on
//    the right; the single view shows the frame's film first. Each view keeps who it shows apart, and a film taken
//    out is replaced in place (`settle`), so the two sides of the split are never one film.
//  - **The side-by-side lays its tiles in the grid that shows each picture largest** (`StockCompareGrid`): an upright
//    picture side by side in one row, a wide one two by two — by the room and the picture's shape, never by a rule
//    of thumb that a strange crop (a panorama, a square) would break.
//  - What a candidate is rendered with — the frame's settings with the film loaded as a tap on its card loads it
//    (`FilmParams.load(film:)`), the frame's own film as the frame stands — is `StockPreviewRules.edit`'s, for the
//    strip's `.compare` cards (`StockPreviews`). Keeping one is that same load: what is shown is what is chosen.
//
//  - **The films are a photograph's** (`StockCompareChoice`; the owner, 2026-12-26: "每次新照片应该默认重新选择胶片款式进行
//    对比，也可以让用户保存对比预设"): another photograph starts with none chosen. What the photograph before had in
//    is kept beside it, to be had again in one click, and the films can be saved under a name (`StockCompareSets`):
//    applied in one click, renamed, deleted, kept across launches. A saved film the catalogue no longer has is said
//    by its name (`Applied.missing`), never dropped without a word.
//
//  Foundation only.

import Foundation

/// The three ways the page shows the candidates (the owner, 2026-12-21: all three, to switch between).
enum StockCompareView: String, CaseIterable, Sendable {
    /// Every candidate at once, each in its tile (`StockCompareGrid`).
    case sideBySide
    /// Two candidates on one picture, a line between them that the pointer drags.
    case split
    /// One candidate at a time, large, the others in a strip under it: 1–4 or ← → switch in place.
    case single
}

enum StockCompareSide: Sendable { case left, right }

/// The films being compared, and who each view shows.
struct StockCompareList: Equatable, Sendable {
    /// Four tiles side by side is the most a 14-inch window shows large enough to judge a film by; and the keys 1–4.
    static let most = 4
    /// A compare of one film is no compare: the page opens from two.
    static let fewest = 2

    /// The candidates, in the order they were put in.
    private(set) var films: [String] = []
    /// The split's two sides; distinct films while there are two.
    private(set) var left: String?
    private(set) var right: String?
    /// The single view's film.
    private(set) var showing: String?

    var count: Int { films.count }
    var isFull: Bool { films.count >= Self.most }
    var canOpen: Bool { films.count >= Self.fewest }
    func contains(_ film: String) -> Bool { films.contains(film) }
    /// The candidate's number on its card and its key, 1…4; nil when it is none.
    func number(of film: String) -> Int? { films.firstIndex(of: film).map { $0 + 1 } }

    enum Toggled: Equatable, Sendable {
        case added(Int)
        case removed
        /// Four are in already: nothing changed.
        case full
    }

    /// A card's ＋ or its number: in when it is out, out when it is in.
    @discardableResult
    mutating func toggle(_ film: String) -> Toggled {
        if contains(film) { remove(film); return .removed }
        return add(film) ? .added(films.count) : .full
    }

    /// False, and nothing changed, when it is in already or four are.
    @discardableResult
    mutating func add(_ film: String) -> Bool {
        guard !film.isEmpty, !contains(film), !isFull else { return false }
        films.append(film)
        settle()
        return true
    }

    mutating func remove(_ film: String) {
        guard let at = films.firstIndex(of: film) else { return }
        // Who stood in its place in a view stands there still: its neighbour, never the list's first.
        let next = films.count > 1 ? films[at + 1 < films.count ? at + 1 : at - 1] : nil
        films.remove(at: at)
        if left == film { left = next == right ? nil : next }
        if right == film { right = next == left ? nil : next }
        if showing == film { showing = next }
        settle()
    }

    mutating func removeAll() {
        films = []
        settle()
    }

    /// These films instead of the ones in, in their order (a saved set applied): the first four, none twice.
    mutating func replace(with next: [String]) {
        films = []
        left = nil; right = nil; showing = nil
        for film in next { add(film) }
        settle()
    }

    /// The page opening on a frame whose film is `current`: the split's left and the single view on it where it is a
    /// candidate, the split's right on the next candidate.
    mutating func open(on current: String) {
        if contains(current) {
            left = current
            right = films.first { $0 != current }
            showing = current
        } else {
            left = films.first
            right = films.dropFirst().first
            showing = films.first
        }
        settle()
    }

    /// A candidate put on a side of the split; the film that was there goes to the other side where it held this one.
    mutating func put(_ film: String, on side: StockCompareSide) {
        guard contains(film) else { return }
        switch side {
        case .left:
            if right == film { right = left }
            left = film
        case .right:
            if left == film { left = right }
            right = film
        }
        settle()
    }

    /// The single view on a candidate.
    mutating func show(_ film: String) {
        guard contains(film) else { return }
        showing = film
    }

    /// The single view on the candidate numbered `number` (1…); false where there is none.
    @discardableResult
    mutating func show(number: Int) -> Bool {
        guard number >= 1, number <= films.count else { return false }
        showing = films[number - 1]
        return true
    }

    /// The single view one candidate on (← →), round from the last to the first.
    mutating func step(_ by: Int) {
        guard !films.isEmpty else { return }
        let at = showing.flatMap { films.firstIndex(of: $0) } ?? 0
        let n = films.count
        showing = films[((at + by) % n + n) % n]
    }

    /// Every view on a candidate, the split's two sides apart.
    private mutating func settle() {
        if let l = left, !contains(l) { left = nil }
        if let r = right, !contains(r) { right = nil }
        if left != nil, left == right { right = nil }
        if left == nil { left = films.first { $0 != right } }
        if right == nil { right = films.first { $0 != left } }
        if let s = showing, !contains(s) { showing = nil }
        if showing == nil { showing = films.first }
    }
}

/// Whose films the comparison holds: one photograph's. Another photograph starts with none (the owner, 2026-12-26);
/// the films the one before had in are kept, for one click to have them again.
struct StockCompareChoice: Equatable, Sendable {
    /// The photograph the films are of; nil: none is open.
    private(set) var photo: String?
    var list = StockCompareList()
    /// What the photograph before had in, where that was enough to compare.
    private(set) var before: [String] = []

    /// The photograph on the develop page is `next`: true where it is another one, and its films are none.
    /// No photograph (the page gone) keeps the films for the one that comes back; the same one changes nothing.
    @discardableResult
    mutating func belongs(to next: String?) -> Bool {
        guard let next, next != photo else { return false }
        let had = photo != nil
        photo = next
        guard had else { return false }
        if list.canOpen { before = list.films }
        list.removeAll()
        return true
    }

    /// The films of the photograph before, on this one.
    mutating func takeBefore() {
        guard !before.isEmpty else { return }
        list.replace(with: before)
    }
}

/// A few films saved under a name, to compare again on another photograph.
struct StockCompareSet: Codable, Equatable, Identifiable, Sendable {
    /// A film as it was saved: its id, and the name it had, to say it by when the catalogue no longer has it.
    struct Film: Codable, Equatable, Sendable {
        var id: String
        var name: String
    }
    var id: String
    var name: String
    var films: [Film]
}

/// The saved sets, in the order they were saved.
struct StockCompareSets: Equatable, Sendable {
    /// A menu of more is no longer one click.
    static let most = 24
    static let nameLength = 40

    private(set) var sets: [StockCompareSet] = []

    init() {}

    /// What was kept (`data`); what cannot be read is no sets, never a crash.
    init(data: Data?) {
        guard let data, let kept = try? JSONDecoder().decode([StockCompareSet].self, from: data) else { return }
        sets = kept.filter { Self.clean($0.name) != nil && !$0.films.isEmpty }
    }

    var data: Data { (try? JSONEncoder().encode(sets)) ?? Data() }

    /// A name as it is kept: no space round it, one line, 40 characters at the most; nil where nothing is left.
    static func clean(_ name: String) -> String? {
        let line = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(nameLength))
    }

    private func index(named name: String) -> Int? {
        sets.firstIndex { $0.name.compare(name, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
    }

    /// The first of "`base` 1", "`base` 2"… that no set has: what the save's field starts with.
    func freeName(_ base: String) -> String {
        var n = 1
        while index(named: "\(base) \(n)") != nil { n += 1 }
        return "\(base) \(n)"
    }

    enum Saved: Equatable, Sendable {
        case added(String)
        /// A set had the name: it now holds these films.
        case replaced(String)
        /// Nothing kept: no name, fewer than two films, or the most sets there can be.
        case refused
    }

    /// The films kept under `name`; a set that has the name already (whatever its capitals) holds them from now.
    @discardableResult
    mutating func save(name: String, films: [StockCompareSet.Film], id: String = UUID().uuidString) -> Saved {
        var seen: Set<String> = []
        let films = Array(films.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }.prefix(StockCompareList.most))
        guard let name = Self.clean(name), films.count >= StockCompareList.fewest else { return .refused }
        if let at = index(named: name) {
            sets[at].films = films
            sets[at].name = name
            return .replaced(sets[at].id)
        }
        guard sets.count < Self.most else { return .refused }
        sets.append(StockCompareSet(id: id, name: name, films: films))
        return .added(id)
    }

    /// False, and nothing changed, where the name is empty or another set's.
    @discardableResult
    mutating func rename(_ id: String, to name: String) -> Bool {
        guard let at = sets.firstIndex(where: { $0.id == id }), let name = Self.clean(name) else { return false }
        if let other = index(named: name), other != at { return false }
        sets[at].name = name
        return true
    }

    mutating func delete(_ id: String) { sets.removeAll { $0.id == id } }

    func set(_ id: String) -> StockCompareSet? { sets.first { $0.id == id } }

    /// A set as it can be applied now.
    struct Applied: Equatable, Sendable {
        /// The films the catalogue has, in the set's order.
        var films: [String]
        /// The names of the ones it no longer has.
        var missing: [String]
    }

    func applied(_ id: String, has: (String) -> Bool) -> Applied? {
        guard let set = set(id) else { return nil }
        return Applied(films: set.films.filter { has($0.id) }.map(\.id), missing: set.films.filter { !has($0.id) }.map(\.name))
    }
}

/// How the side-by-side lays its tiles: columns and rows, and each picture's size in them.
enum StockCompareGrid {
    struct Plan: Equatable, Sendable {
        let columns: Int
        let rows: Int
        /// The picture in each tile, its own shape, in points.
        let width: Double
        let height: Double
    }

    /// The grid of `count` tiles in `width` × `height` that shows each picture largest: tiles `gap` apart, each with
    /// `label` points under its picture for the film's name. Of two grids that show it as large, the one with fewer
    /// rows (the pictures side by side, as the eye compares).
    static func plan(count: Int, aspect: Double, width: Double, height: Double, gap: Double, label: Double) -> Plan {
        let n = max(count, 1)
        let a = aspect.isFinite && aspect > 0 ? aspect : 1.5
        var best = Plan(columns: n, rows: 1, width: 0, height: 0)
        for columns in stride(from: n, through: 1, by: -1) {
            let rows = (n + columns - 1) / columns
            // A grid with an empty row is never the largest's equal: it is the same grid with less room.
            if (rows - 1) * columns >= n { continue }
            let cellW = (width - gap * Double(columns - 1)) / Double(columns)
            let cellH = (height - gap * Double(rows - 1)) / Double(rows) - label
            guard cellW > 0, cellH > 0 else { continue }
            let w = min(cellW, cellH * a), h = w / a
            // Half a point is no difference: the fewer rows keep it.
            if w * h > best.width * best.height + 0.5 { best = Plan(columns: columns, rows: rows, width: w, height: h) }
        }
        return best
    }
}

/// Where a compare picture is zoomed to: its scale over the fit, and the point of the picture (0…1 each way) at the
/// middle of its frame. **Linked** (the page's default), one viewport is every picture's, so a wheel turned over any
/// tile zooms them all to the same place of the photograph; a picture never leaves its frame (`clamped`).
struct StockCompareViewport: Equatable, Sendable {
    var scale = 1.0
    var x = 0.5
    var y = 0.5

    static let fit = StockCompareViewport()
    /// 8× the fit: a 45 MP photograph in a tile 500 pt wide is about one of its pixels to one of a Retina screen's
    /// there. Past the 1,600 px picture's own pixels the tile shows the film's render at full size (`needsFull`), as
    /// the page's canvas does past its preview (the owner, 2026-12-21: "要，改清晰" — the zoom was soft at 2.5×).
    static let most = 8.0

    /// The scale held to 1…`most`, and the middle where the picture covers its frame.
    func clamped() -> StockCompareViewport {
        let s = min(max(scale.isFinite ? scale : 1, 1), Self.most)
        let half = 0.5 / s
        return StockCompareViewport(scale: s, x: min(max(x, half), 1 - half), y: min(max(y, half), 1 - half))
    }

    /// Zoomed to `scale` keeping the point of the picture under (`px`, `py`) — in the frame's points, the frame
    /// `width` × `height` — where it is.
    func zoomed(to scale: Double, aboutX px: Double, y py: Double, width: Double, height: Double) -> StockCompareViewport {
        guard width > 0, height > 0 else { return self }
        let next = min(max(scale, 1), Self.most)
        let ux = x + (px - width / 2) / (width * self.scale), uy = y + (py - height / 2) / (height * self.scale)
        return StockCompareViewport(scale: next, x: ux - (px - width / 2) / (width * next),
                                    y: uy - (py - height / 2) / (height * next)).clamped()
    }

    /// `base` moved by a drag of (`dx`, `dy`) points: the picture follows the pointer.
    static func panned(_ base: StockCompareViewport, dx: Double, dy: Double, width: Double, height: Double) -> StockCompareViewport {
        guard width > 0, height > 0 else { return base }
        return StockCompareViewport(scale: base.scale, x: base.x - dx / (width * base.scale),
                                    y: base.y - dy / (height * base.scale)).clamped()
    }

    /// Where the zoomed picture's middle lies from its frame's middle, in points: (0.5 − x) of the zoomed width.
    func offset(width: Double, height: Double) -> (x: Double, y: Double) {
        ((0.5 - x) * width * scale, (0.5 - y) * height * scale)
    }

    /// The part of the picture its frame shows: normalised, top-left origin.
    var visible: (x: Double, y: Double, width: Double, height: Double) {
        let v = clamped(), w = 1 / v.scale
        return (v.x - w / 2, v.y - w / 2, w, w)
    }

    /// Whether the frame, `width` points wide on a screen of `screenScale` pixels a point, shows the picture larger
    /// than the `pixels` wide it was made: then its render at full size has more to show. A tenth over, so the fit
    /// of a picture made just a little small asks for nothing.
    func needsFull(width: Double, screenScale: Double, pixels: Double) -> Bool {
        pixels > 0 && width * screenScale * clamped().scale > pixels * 1.1
    }

    /// Where `rect` of the picture (normalised, top-left origin: a detail made for an earlier viewport) lies in the
    /// frame, `width` × `height` points, at this viewport: so a detail stays on its place while the picture moves on.
    func placed(_ rect: (x: Double, y: Double, width: Double, height: Double), width: Double, height: Double)
        -> (x: Double, y: Double, width: Double, height: Double) {
        let v = visible, k = clamped().scale
        return ((rect.x - v.x) * width * k, (rect.y - v.y) * height * k, rect.width * width * k, rect.height * height * k)
    }
}
