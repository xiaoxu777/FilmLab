//  FilmLabGradeTabs.swift — 二级调色's chip tabs (FilmLab 暗房, design A; the owner chose it 2026-11-23):
//  调整 · 曲线 · 颗粒·光晕 · 局部, a row of chips at the top of the grading column, each showing its part of the column.
//
//  调整 is Adjust's tools without the curve; 曲线 the curve alone, open; 颗粒·光晕 the film's effects (they moved here from
//  导出 › 格式, `DevelopWorkspace.gradingHasEffects`), with 底片画幅 above the sliders; 局部 opens the 蒙版 page
//  (`LayersStage.enter`), the same one as the 蒙版 row over the chips, whose 返回 leads back to the chip that was lit. It was
//  a paragraph telling where to find the masks. A pair and a double take none, and it says so.
//  The tab is kept while 二级调色 is on screen and from photograph to photograph; going into 二级调色 from another mode
//  opens 调整 on the whole picture (`FilmLabGradeState.enter`; the owner, 2026-12-26).

import SwiftUI

enum FilmLabGradeTab: String, CaseIterable, Identifiable {
    case adjust, curve, effects, local
    var id: String { rawValue }

    var title: String {
        switch self {
        case .adjust: L("Adjust")
        case .curve: L("Curve")
        case .effects: L("Grain · Halation")
        case .local: L("Local")
        }
    }

    /// The tabs this build shows: the effects only where the grading column carries them.
    static var shown: [FilmLabGradeTab] {
        DevelopWorkspace.gradingHasEffects ? allCases : allCases.filter { $0 != .effects }
    }

    /// The tabs a photograph has: a JPEG has no film, so none of its grain and halation.
    static func shown(on edit: FrameEdit) -> [FilmLabGradeTab] {
        edit.filmLocked ? shown.filter { $0 != .effects } : shown
    }

    /// Which of Adjust's tools the tab shows.
    func shows(_ tool: AdjustTool) -> Bool {
        switch self {
        case .adjust: tool != .curve
        case .curve: tool == .curve
        case .effects, .local: false
        }
    }
}

@MainActor
@Observable
final class FilmLabGradeState {
    static let shared = FilmLabGradeState()
    private static let key = "filmlab.grade.tab"

    var tab: FilmLabGradeTab {
        didSet {
            UserDefaults.standard.set(tab.rawValue, forKey: Self.key)
            if tab == .curve { AdjustLayout.shared.show(.curve) }
        }
    }

    private init() {
        tab = FilmLabSectionChecks.gradeTab
            ?? FilmLabPersonalizeCheck.gradeTab
            ?? UserDefaults.standard.string(forKey: Self.key).flatMap(FilmLabGradeTab.init(rawValue:)) ?? .adjust
    }

    /// The tab the column shows: 局部 is a way to the 蒙版 page and no column of its own, except where there are no masks to
    /// go to and it says why.
    func shown(on session: OpenFrameSession) -> FilmLabGradeTab {
        if tab == .effects, session.edit.filmLocked { return .adjust }
        return tab == .local && LayerRules.takesMasks(session.layerPiece) ? .adjust : tab
    }

    /// The row the photograph in 二级调色 was on in the mode it came from, for that mode to get back (`leave`).
    @ObservationIgnored private weak var leftSession: OpenFrameSession?
    @ObservationIgnored private var leftPick: LayerPick?

    /// **二级调色 entered from another mode** (the mode row, ⌘3, the library's 二级调色; the owner, 2026-12-26: "进入二级调色
    /// 时应当默认先在总的调整界面"): the 调整 tab, and 胶片 picked, so the column is the whole picture's adjustments. Until
    /// then it opened wherever it was left: the tab kept across launches (局部's hint, 曲线, 颗粒·光晕) and the row picked
    /// last (a mask layer's own page, or a pair's frame with the tools standing down). Nothing is removed or changed
    /// in the edit: a pick is page state. A check's launch that names a tab (`--filmlab-grade-tab`) keeps it.
    /// Not called for a tab pressed inside 二级调色, nor for the next photograph opened while grading.
    func enter(_ session: OpenFrameSession?) {
        let first = FilmLabSectionChecks.gradeTab ?? FilmLabPersonalizeCheck.gradeTab ?? .adjust
        if tab != first { tab = first }
        guard let session else { return }
        let pick = session.layerPick, whole = LayerRules.gradingEntry(pick)
        // The 蒙版 page is left as 返回 leaves it (the tool put down with it), but moves with the mode and not by itself.
        LayersStage.shared.close(session)
        if whole != pick {
            leftSession = session; leftPick = pick
            LayersStage.shared.quietly { session.pick(row: whole) }
        } else if leftSession !== session {
            leftSession = nil; leftPick = nil
        }
    }

    /// **二级调色 left for another mode of the same photograph**: the row it was on before comes back, unless another
    /// was picked while grading (`LayerRules.gradingExit`), so 冲洗 → 二级调色 → 冲洗 keeps the pick as it always has.
    func leave(_ session: OpenFrameSession?) {
        defer { leftSession = nil; leftPick = nil }
        guard let session, leftSession === session else { return }
        let pick = session.layerPick, back = LayerRules.gradingExit(pick, left: leftPick)
        if back != pick { LayersStage.shared.quietly { session.pick(row: back) } }
    }
}

/// The chips, in a row under the 蒙版 row, a hairline under them.
struct FilmLabGradeTabs: View {
    let session: OpenFrameSession
    static let height: CGFloat = 44

    var body: some View {
        let state = FilmLabGradeState.shared
        let shown = state.shown(on: session)
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach(FilmLabGradeTab.shown(on: session.edit)) { t in
                    let on = shown == t
                    Button {
                        if t == .local, LayerRules.takesMasks(session.layerPiece) { LayersStage.shared.enter(session) } else { state.tab = t }
                    } label: {
                        Text(t.title).font(Theme.Font.ui(12, on ? .semibold : .medium)).lineLimit(1)
                            .foregroundStyle(on ? Theme.onSelection : Theme.secondaryText)
                            .padding(.horizontal, 11).frame(height: 24)
                            .background(on ? Theme.selection : Theme.card, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("filmlab.grade.tab.\(t.rawValue)")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.height - 0.5)
            Rectangle().fill(Theme.rule).frame(height: 0.5)
        }
    }
}

/// The film's physical format belongs with its grain and halation, not the decorations in 个性化.
/// The edge's camera owns the scale while on; keep that a reading, with no disabled cards to tap.
struct FilmLabFilmFormatSection: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    @Environment(AppSettings.self) private var settings
    @KeptSetting("filmlab.grade.filmFormat.collapsed") private var folded = true

    private var isFolded: Bool { folded && !FilmLabPersonalizeCheck.gradeFormat }

    var body: some View {
        if !FeatureFlags.simpleWindow, frame.pair == nil, session.pair == nil {
            VStack(spacing: 0) {
                if session.edit.filmEdge.effective {
                    Text(L("Follows the film edge: \(session.edit.filmEdge.format.everydayName)"))
                        .font(Theme.Font.ui(12.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        FilmLabSectionHeader(title: L("Film format"), folded: isFolded, id: "film-format",
                                            value: Self.cardName(FilmFrame.named(session.edit.params.filmFrame)),
                                            toggleFold: { folded.toggle() })
                        FilmLabFold(open: !isFolded) {
                            Text(L("Smaller film, coarser grain and wider halation."))
                                .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16).padding(.bottom, 8)
                            FilmSizeSection(session: session, frame: frame, controlsOnly: true, cardName: Self.cardName)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .filmLabFoldAnimation(value: isFolded)
            .animation(.easeOut(duration: 0.18), value: session.edit.filmEdge.effective)
            .transaction { $0.disablesAnimations = false }
            .filmLabAdjustmentCard()
            .accessibilityIdentifier("filmlab.grade.film-format")
            .task(id: frame.id) { await FilmLabPersonalizeCheck.applyEdge(session, frame: frame, body: settings.bodySeed) }
        }
    }

    private static func cardName(_ frame: FilmFrame) -> String {
        switch frame.id {
        case "8mm": L("8mm movie")
        case "110": L("110 pocket film")
        case "135": L("35mm full frame")
        case "120": L("120 medium format")
        case "4x5": L("4×5 large format")
        default: frame.title
        }
    }
}

/// 局部: where local adjustments are made — the 蒙版 page.
struct FilmLabLocalHint: View {
    let piece: LayerPiece
    var body: some View {
        Note(LayerRules.maskRefusal(piece) ?? "")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .accessibilityIdentifier("filmlab.grade.local.none")
    }
}
