//  LayerRules.swift — the 蒙版 page and a composite's pictures as rules, with no view in them
//  (design/layers/LAYERS-SPEC.md §3, §4, §5).
//
//  A photograph, a pair and a double exposure have rows: 胶片 (the whole) always first, the pictures under it — a
//  pair's 左格 · 右格 (上格 · 下格 turned), a double exposure's 上层 · 下层 — or a photograph's masks, newest first; the
//  picked row scopes the column (PRD-D §3.7). Since 方案 A (the owner, 2026-12-26) 胶片 is not drawn as a row: it is the
//  mode's own column, which the page was entered from and 返回 leads back to (`showsPage`, `listed`). What this file
//  holds is everything of that which is not a drawing: which rows a piece has and in which order, what each is called,
//  when the column is the page and which row it opens on, what a picked row's page holds in each mode, the eye's three
//  states, where ↑ and ↓ land, and why a piece will not export. Foundation only, so `tools/layers_selftest.swift`
//  compiles it on a Mac with the model and holds it, and the page and the live check read the same rule.
//
//  **A single photograph's masks** (MASKS-SPEC §3, §4, §11; PRD-E) each say their stage, their opacity when not 100
//  and have an eye that is a real switch. M1 has them on a single photograph only (`takesMasks`; `maskRefusal` says why
//  where one is asked for). What a new one is called, how many a stage holds and what each stage's page has are
//  `MaskRules.swift`'s.
//
//  **A single photograph's watermarks are rows too** (PRD-8 on the Mac; the owner, 2026-11-15: "it is treated as a
//  layer"), for the canvas and the history: directly under 胶片, the topmost mark first (the model keeps them bottom
//  first). Their page is 个性化's (`WatermarkPage`), so the 蒙版 page lists none. Single photographs only
//  (`WatermarkRules`, W5).
//
//  **A double's sections are derived, not written twice.** `DoublePanelKind.of` (`DoubleRules.swift`) is the
//  rule for five tabs; a picture's page on the Mac is one scroll, so `sections` asks that rule
//  tab by tab and keeps what is the exposure's own. The self-test holds the two against each other.

import CoreGraphics
import Foundation

/// What the open page is of.
enum LayerPiece: Equatable, Sendable {
    case single
    case pair(HalfFramePair)
    case double(DoubleExposure)

    var isSingle: Bool { self == .single }
}

/// One row: the film (the whole), or one of its pictures.
enum LayerPick: Hashable, Sendable {
    case film
    /// A half-frame pair's frame.
    case frame(HalfFramePair.Side)
    /// A double exposure's exposure.
    case exposure(DoubleExposure.Position)
    /// A single photograph's mask layer, by its id (`LocalLayer.id`; MASKS-SPEC §11).
    case mask(UUID)
    /// A single photograph's watermark, by its placement's id (`WatermarkPlacement.id`; PRD-8).
    case watermark(UUID)

    /// A pair's frame or a double's exposure: a picture with a page of its own. A mask layer is not one.
    var isPicture: Bool {
        switch self {
        case .frame, .exposure: true
        case .film, .mask, .watermark: false
        }
    }

    /// The mask layer it is, where it is one.
    var maskID: UUID? { if case .mask(let id) = self { id } else { nil } }
    /// The watermark it is, where it is one.
    var watermarkID: UUID? { if case .watermark(let id) = self { id } else { nil } }

    /// The pair's own word for it (`OpenFrameSession.pick`).
    var pairLayer: HalfFramePair.Layer? {
        switch self {
        case .film: .film
        case .frame(let side): HalfFramePair.Layer(side)
        case .exposure, .mask, .watermark: nil
        }
    }

    /// The double's own word for it (`OpenFrameSession.pickLayer`).
    var doubleLayer: DoubleExposure.Layer? {
        switch self {
        case .film: .film
        case .exposure(let position): DoubleExposure.Layer(position)
        case .frame, .mask, .watermark: nil
        }
    }

    init(_ layer: HalfFramePair.Layer) { self = layer.side.map(LayerPick.frame) ?? .film }
    init(_ layer: DoubleExposure.Layer) { self = layer.position.map(LayerPick.exposure) ?? .film }

    /// The tail of its accessibility identifier (`layers.row.<key>`), and its name in the log. A mask row's own is
    /// numbered by its place (`LayerRow.key`: `mask.<n>`); the pick alone says `mask`.
    var key: String {
        switch self {
        case .film: "film"
        case .frame(let side): side.key
        case .exposure(let position): position == .top ? "top" : "bottom"
        case .mask: "mask"
        case .watermark: "watermark"
        }
    }
}

/// A row as the page draws it.
struct LayerRow: Equatable, Identifiable, Sendable {
    /// What the row holds.
    enum Content: Equatable, Sendable {
        /// 胶片: the whole.
        case film
        /// A photograph of the library.
        case photograph(UUID)
        /// A photograph that has left the library: its row says so, and can only be replaced or removed.
        case missing(UUID)
        /// A hole or a layer with nothing in it: unexposed film.
        case empty
        /// A mask layer, and the stage it works on (its row's trailing word).
        case mask(stage: LayerStage)
        /// A watermark: its stage (the row's trailing word), and whether the library still has its mark.
        case watermark(stage: WatermarkStage, missing: Bool)
    }

    /// The eye of a double exposure's row (LAYERS-SPEC §6.5): there is no state with nothing shown.
    enum Eye: Equatable, Sendable {
        /// No eye: 胶片, a pair's frame, a double with a layer empty.
        case none
        /// Both exposures are in the picture.
        case shown
        /// This exposure is shown alone.
        case alone
        /// The other exposure is shown alone.
        case out
        /// A mask layer in the picture (MASKS-SPEC §4.2: a real switch, written with the edit).
        case on
        /// A mask layer switched off: its thumbnail and name at 0.38.
        case off
    }

    var pick: LayerPick
    var name: String
    var content: Content
    /// A double exposure's exposure: its share of the frame's light, 0…1; nil unless both layers are filled.
    var share: Double? = nil
    var eye = Eye.none
    /// A mask layer's 不透明度, 0…1, where it is not 1 (the row says "60 %" before its stage); nil otherwise.
    var opacity: Double? = nil
    /// A mask layer whose photograph's geometry changed after its mask was made (MASKS-SPEC §6.5, the accent mark).
    var marked = false
    /// A mask row's place among the mask rows, 1 at the top: its identifier's `mask.<n>`.
    var maskNumber: Int? = nil
    /// A watermark row's place among the watermark rows, 1 at the top: its identifier's `watermark.<n>`.
    var watermarkNumber: Int? = nil

    var id: LayerPick { pick }
    /// The tail of its accessibility identifier: `layers.row.<key>`.
    var key: String { maskNumber.map { "mask.\($0)" } ?? watermarkNumber.map { "watermark.\($0)" } ?? pick.key }
    /// "60 %": a mask row's opacity as it says it, only when not 100.
    var opacityText: String? { opacity.flatMap(MaskRules.opacityText) }
    /// A mask row's stage.
    var stage: LayerStage? { if case .mask(let s) = content { s } else { nil } }
    var isEmpty: Bool { content == .empty }
    /// The library photograph in it, when it is there.
    var photograph: UUID? { if case .photograph(let id) = content { id } else { nil } }
    /// "60 %": the row's trailing value.
    /// "60 %". A bottom's is what the top's leaves of 100, so the two rows never read 63 % and 38 %.
    var shareText: String? {
        share.map { s in
            let percent = pick == .exposure(.bottom) ? 100 - Int(((1 - s) * 100).rounded()) : Int((s * 100).rounded())
            return "\(percent) %"
        }
    }
}

/// The mode the column is in.
enum LayerMode: Sendable { case develop, edit }

/// A section of a picture's own page, in the page's order.
enum LayerSection: String, CaseIterable, Sendable {
    /// 摆放: where the picture lies under its hole or on the frame; a double's flip.
    case arrange
    /// A pair's frame: its own stops, where they land, its meter.
    case exposure
    /// A double's exposure: its own stops and meter, folded by default (the review's R4).
    case advanced
    /// The picture's photograph's white balance.
    case whiteBalance
    /// A pair's frame: its own print.
    case enlarger
    /// A pair's frame: whether the back printed on this exposure.
    case dateBack
    /// The photograph itself: its name, Replace, Remove.
    case photograph
}

/// What the column shows for the picked row.
enum LayerPage: Equatable, Sendable {
    /// 胶片: the column as it is for a photograph, with the piece's own section in 格式.
    case film
    /// A picture: only what is that picture's own.
    case picture([LayerSection])
    /// An empty hole or layer: the way a photograph gets in.
    case empty
    /// Edit with a picture picked: Layer 2 is the piece's, so a picture has none of its own.
    case standsDown
    /// A mask layer: its own page, the same in 冲洗 and 编辑 (MASKS-SPEC §5): the switch, 蒙版, 调整 for its stage.
    case mask(LayerStage)
    /// A watermark: its own page, the same in 冲洗 and 编辑 (PRD-8 §4.2 on the Mac): the library's marks, 不透明度, 叠加于,
    /// size and turn, 删除.
    case watermark
}

enum LayerRules {
    // MARK: the rows

    /// The rows, top to bottom: 胶片 first, always; a pair's frames in the picture's order, a double's
    /// top before its bottom (the words say so, though the model's list is bottom first); a single photograph's mask
    /// layers newest first (`maskRows`). `lensCorrection`: the edit's, for the geometry mark; nil marks nothing.
    /// `lensWord`: whose correction it is (`OpenFrameSession.lensWord`).
    static func rows(_ piece: LayerPiece, layers: LocalLayers? = nil, lensCorrection: Bool? = nil, lensWord: String = "",
                     alone: DoubleExposure.Position? = nil, marks: [WatermarkPlacement] = [], names: WatermarkNames = .unknown,
                     has: (UUID) -> Bool) -> [LayerRow] {
        var out = [LayerRow(pick: .film, name: L("Film"), content: .film)]
        switch piece {
        case .single:
            out += watermarkRows(marks, names: names)
            if takesMasks(piece) { out += maskRows(layers, lensCorrection: lensCorrection, lensWord: lensWord) }
        case .pair(let pair):
            for side in HalfFramePair.Side.allCases {
                out.append(LayerRow(pick: .frame(side), name: pair.title(HalfFramePair.Layer(side)),
                                    content: content(pair[side]?.frame, held: pair[side] != nil, has: has)))
            }
        case .double(let double):
            let shown = self.alone(alone, in: double, has: has)
            let balanced = double.isFilled
            for position in [DoubleExposure.Position.top, .bottom] {
                let c = content(double[position]?.frame, held: double[position] != nil, has: has)
                let share = double.balance.map { position == .top ? $0 : 1 - $0 }
                let eye: LayerRow.Eye = !eyes(double, has: has) ? .none : shown == nil ? .shown : shown == position ? .alone : .out
                out.append(LayerRow(pick: .exposure(position), name: DoubleExposure.Layer(position).title, content: c,
                                    share: balanced ? share : nil, eye: eye))
            }
        }
        return out
    }

    /// A photograph's mask layers as rows: **the newest directly under 胶片** (the model keeps them newest last), each
    /// with its stage, its eye, its opacity where it is not 100 and the geometry mark (MASKS-SPEC §4.1, §4.2).
    static func maskRows(_ layers: LocalLayers?, lensCorrection: Bool? = nil, lensWord: String = "") -> [LayerRow] {
        let items = (layers?.items ?? []).filter { $0.stage != .enlarger }
        return items.reversed().enumerated().map { i, l in
            LayerRow(pick: .mask(l.id), name: l.name, content: .mask(stage: l.stage), eye: l.on ? .on : .off,
                     opacity: MaskRules.opacityText(l.opacity) == nil ? nil : l.opacity,
                     marked: isMarked(l, lensCorrection: lensCorrection, lensWord: lensWord), maskNumber: i + 1)
        }
    }

    /// A photograph's watermarks as rows: **the topmost directly under 胶片** (the model keeps them bottom first), each
    /// with its library name (or that the mark is gone), its stage, its eye and its opacity where it is not 100.
    static func watermarkRows(_ marks: [WatermarkPlacement], names: WatermarkNames = .unknown) -> [LayerRow] {
        marks.reversed().enumerated().map { i, p in
            let missing = !names.exists(p.mark)
            let name = missing ? L("Watermark missing") : (names.name(p.mark).flatMap { $0.isEmpty ? nil : $0 } ?? L("Watermark"))
            return LayerRow(pick: .watermark(p.id), name: name, content: .watermark(stage: p.stage, missing: missing),
                            eye: p.on ? .on : .off, opacity: MaskRules.opacityText(p.opacity) == nil ? nil : p.opacity,
                            watermarkNumber: i + 1)
        }
    }

    /// The geometry mark: the photograph's lens correction is no longer what the mask was made on, and there is a mask
    /// to have moved (MASKS-SPEC §6.5). Drawn by the stage after this one; the row carries it already.
    /// `lensWord` is whose correction the photograph's is (`LensCorrection.word`): a Sony mask made with it on before
    /// the app corrected Sony's lenses was made on another picture.
    static func isMarked(_ layer: LocalLayer, lensCorrection: Bool?, lensWord: String = "") -> Bool {
        guard let lensCorrection, !layer.parts.isEmpty else { return false }
        return !layer.madeOn.matches(lensCorrection: lensCorrection, lensWord: lensWord)
    }

    private static func content(_ photograph: UUID?, held: Bool, has: (UUID) -> Bool) -> LayerRow.Content {
        guard held else { return .empty }
        // A pair's hole made before frames had ids names its file only: it is there.
        guard let photograph else { return .photograph(UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) }
        return has(photograph) ? .photograph(photograph) : .missing(photograph)
    }

    /// Whether a double's rows wear their eyes: both exposures there, each with its photograph in the library.
    static func eyes(_ double: DoubleExposure, has: (UUID) -> Bool) -> Bool {
        DoubleExposure.Position.allCases.allSatisfy { double[$0].map { has($0.frame) } ?? false }
    }

    // MARK: the pick

    /// The pick as the page holds it: a row the piece does not have is 胶片 (another frame opened on the page, a
    /// mask layer removed or undone away).
    static func held(_ pick: LayerPick, in piece: LayerPiece, layers: LocalLayers? = nil, marks: [WatermarkPlacement] = []) -> LayerPick {
        switch (pick, piece) {
        case (.frame, .pair), (.exposure, .double), (.film, _): pick
        case (.mask(let id), .single): layers?[id] != nil ? pick : .film
        case (.watermark(let id), .single): marks.contains { $0.id == id } ? pick : .film
        default: .film
        }
    }

    /// **The row 二级调色 opens on**, when the mode row (or ⌘3, or the library's 二级调色) goes there from another mode: 胶片,
    /// the whole picture, whatever row was picked (the owner, 2026-12-26: "进入二级调色时应当默认先在总的调整界面"). A mask
    /// layer's own page, a watermark's, a pair's frame or a double's exposure (whose page in 编辑 is the tools standing
    /// down) are a click away behind the 蒙版 row; nothing is removed. Once inside, a pick is the person's, as before.
    static func gradingEntry(_ pick: LayerPick) -> LayerPick { .film }

    /// **The row 冲洗 gets back** when 二级调色 is left: the one `left` there on the way in, unless another row was
    /// picked while grading. So 冲洗 → 二级调色 → 冲洗 still keeps the pick (LAYERS-SPEC §12, check 6).
    static func gradingExit(_ pick: LayerPick, left: LayerPick?) -> LayerPick { pick == .film ? left ?? .film : pick }

    /// ↑ (−1) and ↓ (+1): the row before or after, stopping at the ends. `among` narrows the rows that can be
    /// landed on (摆放: the two exposures only).
    static func step(_ pick: LayerPick, by delta: Int, in rows: [LayerRow], among allowed: (LayerRow) -> Bool = { _ in true }) -> LayerPick {
        let open = rows.filter(allowed).map(\.pick)
        guard let i = open.firstIndex(of: pick) else { return open.first ?? pick }
        return open[min(max(i + delta, 0), open.count - 1)]
    }

    // MARK: the page (方案 A, the owner's pick 2026-12-26: "图层的显示方式请参考 Lightroom")

    /// **Whether the column is the 蒙版 page** — a photograph's masks, or a pair's or a double's pictures — and not the
    /// mode's own column. A mask or a picture picked is on it whatever opened it; with 胶片 picked a photograph's page is
    /// open only where it was opened (`open`: nothing picked yet, a new mask being made) or while a mask tool is lit, so a
    /// tool in the hand always has its page, and its way back, on screen. A pair and a double have nothing to show with
    /// 胶片 picked.
    static func showsPage(_ piece: LayerPiece, pick: LayerPick, open: Bool, tool: Bool) -> Bool {
        switch pick {
        case .mask: takesMasks(piece)
        case .frame, .exposure: true
        case .watermark: false
        case .film: takesMasks(piece) && (open || tool)
        }
    }

    /// The rows the page lists: all but 胶片, which is the column the page was entered from (返回 leads back to it).
    static func listed(_ rows: [LayerRow]) -> [LayerRow] { rows.filter { $0.pick != .film && $0.pick.watermarkID == nil } }

    /// What the picked row is called; nothing where there is no such row.
    static func name(of pick: LayerPick, in rows: [LayerRow]) -> String { rows.first { $0.pick == pick }?.name ?? "" }

    /// **The row the page opens on**: the one it was last on while that is still there, else the first listed — a
    /// photograph's newest mask, a double's top, a pair's first frame. Nil: a photograph with no mask yet.
    static func entry(_ rows: [LayerRow], last: LayerPick?) -> LayerPick? {
        let open = listed(rows).map(\.pick)
        return last.flatMap { open.contains($0) ? $0 : nil } ?? open.first
    }

    /// Whether the page stays open from one photograph to the next (Lightroom's does): from a photograph's masks to
    /// another photograph's. Anything else opens the next picture's own column.
    static func follows(from: LayerPiece, to: LayerPiece, open: Bool) -> Bool { open && takesMasks(from) && takesMasks(to) }

    // MARK: the eye (LAYERS-SPEC §6.5)

    /// A click on `position`'s eye: that exposure alone; on the lit eye, both again; on the other's struck
    /// eye, straight to that one.
    static func eyeTapped(_ position: DoubleExposure.Position, alone: DoubleExposure.Position?) -> DoubleExposure.Position? {
        alone == position ? nil : position
    }

    /// The exposure shown alone as the piece can still show it: none once a layer is empty or its photograph
    /// has gone (there is nothing to set it against).
    static func alone(_ alone: DoubleExposure.Position?, in double: DoubleExposure, has: (UUID) -> Bool) -> DoubleExposure.Position? {
        eyes(double, has: has) ? alone : nil
    }

    // MARK: what the page holds

    /// Whether the piece takes mask layers: a single photograph, in M1 (PRD-E §3, MASKS-SPEC §4.4) — and only where the
    /// page shows them (`FeatureFlags.maskLayers`). A layer kept in an edit applies whatever this says.
    static func takesMasks(_ piece: LayerPiece) -> Bool { FeatureFlags.maskLayers && piece.isSingle }

    /// Why a pair or a double takes no mask, said where one is asked for (二级调色's 局部; MASKS-SPEC §4.4); nil for a photograph.
    static func maskRefusal(_ piece: LayerPiece) -> String? {
        takesMasks(piece) ? nil : L("Masks are for single photographs for now")
    }

    /// Balance is on the page exactly when there are two exposures to balance.
    static func showsBalance(_ piece: LayerPiece) -> Bool {
        if case .double(let double) = piece { double.balance != nil } else { false }
    }

    /// **Why the piece will not export**, said when it is asked (LAYERS-SPEC §6.8); nil
    /// when it will. The same sentences `ExportService` gives a refused item.
    static func refusal(_ piece: LayerPiece, has: (UUID) -> Bool) -> String? {
        switch piece {
        case .single: nil
        case .pair(let pair):
            if !pair.isFilled { L("Fill both frames to export the pair.") }
            else if HalfFramePair.Side.allCases.contains(where: { pair[$0]?.frame.map { !has($0) } ?? false }) {
                L("A frame of this pair is no longer in the library.")
            } else { nil }
        case .double(let double): DoubleWords.exportRefusal(double, has: has)
        }
    }

    // MARK: what a picked row scopes (LAYERS-SPEC §5)

    /// The column for `pick`. A mask layer's page is its own in both modes (MASKS-SPEC §5).
    static func page(_ pick: LayerPick, piece: LayerPiece, mode: LayerMode, has: (UUID) -> Bool,
                     layers: LocalLayers? = nil, marks: [WatermarkPlacement] = []) -> LayerPage {
        let pick = held(pick, in: piece, layers: layers, marks: marks)
        if let id = pick.maskID, let layer = layers?[id] { return .mask(layer.stage) }
        if pick.watermarkID != nil { return .watermark }
        guard pick.isPicture else { return .film }
        // Edit's tools are Layer 2, kept once for the piece: a picture has none of its own.
        if mode == .edit { return .standsDown }
        switch (pick, piece) {
        case (.frame(let side), .pair(let pair)):
            guard let hole = pair[side] else { return .empty }
            // A frame that has left the library is nobody's to place or expose: it is replaced or removed.
            if let id = hole.frame, !has(id) { return .picture([.photograph]) }
            var sections: [LayerSection] = [.arrange, .exposure, .whiteBalance, .enlarger]
            if FeatureFlags.dateBack { sections.append(.dateBack) }
            return .picture(sections + [.photograph])
        case (.exposure(let position), .double(let double)):
            return page(of: position, in: double, has: has)
        default:
            return .film
        }
    }

    /// A double's exposure, from the tab rule, tab by tab (`DoublePanelKind.of`): what is the exposure's
    /// own is a section; what is the whole's with a line saying so (Print, Effects) is not shown at all.
    private static func page(of position: DoubleExposure.Position, in double: DoubleExposure, has: (UUID) -> Bool) -> LayerPage {
        let layer = DoubleExposure.Layer(position)
        func kind(_ tab: DevelopTab) -> DoublePanelKind { DoublePanelKind.of(tab, layer, double, has: has) }
        if kind(.frame) == .empty {
            // An exposure whose photograph has gone still has a row to replace or remove it from.
            return double[position] == nil ? .empty : .picture([.photograph])
        }
        var sections: [LayerSection] = []
        if kind(.frame) == .picture { sections.append(.arrange) }
        if kind(.film) == .filmExposure { sections.append(.advanced) }
        if kind(.scene) == .sceneExposure { sections.append(.whiteBalance) }
        if kind(.frame) == .picture { sections.append(.photograph) }
        return .picture(sections)
    }

    /// The rows the white balance's line leads to with 胶片 picked (the review's R3): each picture that is there.
    static func whiteBalanceRows(_ rows: [LayerRow]) -> [LayerRow] {
        rows.filter { $0.photograph != nil }
    }

    /// **Which picture 冲洗's 裁剪 arranges** (LAYERS-SPEC §5.3), or nil where it is the photograph's own crop
    /// (a single frame) or stands down (a pair's whole, an empty row). On a double the way in never depends on
    /// the pick: with 胶片 picked it is the exposure picked last, the top at first.
    static func arranges(_ pick: LayerPick, piece: LayerPiece, last: DoubleExposure.Position?, has: (UUID) -> Bool) -> LayerPick? {
        switch (held(pick, in: piece), piece) {
        case (.frame(let side), .pair(let pair)):
            return pair[side] != nil ? .frame(side) : nil
        case (.exposure(let position), .double(let double)):
            return double[position].map { has($0.frame) } == true ? .exposure(position) : nil
        case (.film, .double(let double)):
            let order = [last ?? .top, (last ?? .top).other]
            return order.first { double[$0].map { has($0.frame) } == true }.map(LayerPick.exposure)
        default:
            return nil
        }
    }

    /// 摆放 lands on a picture's row only: 胶片 stands down while it is open.
    static func arrangeable(_ row: LayerRow) -> Bool { row.photograph != nil }
}

// MARK: - the order pictures were picked in (合成, the UX review's R6; gap G1)

/// **The order a selection was made in.** A set of chosen rows says which, never in which order, and 合成 lays
/// its two pictures by the order they were picked: the first is a double's bottom and a pair's left. Each
/// change of the selection is followed (`follow`): what left it is forgotten, what joined it joins the end —
/// and rows that join together (a ⇧ run, Select All) keep the grid's order among themselves, since no one of
/// them was picked before another.
struct PickOrder<ID: Hashable> {
    private var stamps: [ID: Int] = [:]
    private var next = 0

    init() {}

    mutating func follow(_ selection: Set<ID>) {
        stamps = stamps.filter { selection.contains($0.key) }
        let joined = selection.filter { stamps[$0] == nil }
        guard !joined.isEmpty else { return }
        for id in joined { stamps[id] = next }
        next += 1
    }

    /// The chosen of `rows`, in the order they were picked; `rows` is the grid's order.
    func ordered(_ rows: [ID]) -> [ID] {
        rows.enumerated().filter { stamps[$0.element] != nil }
            .sorted { (stamps[$0.element] ?? 0, $0.offset) < (stamps[$1.element] ?? 0, $1.offset) }
            .map(\.element)
    }
}
