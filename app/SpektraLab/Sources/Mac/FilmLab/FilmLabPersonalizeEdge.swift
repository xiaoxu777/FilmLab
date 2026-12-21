//  FilmLabPersonalizeEdge.swift — 个性化's 片边: the switch, and the film formats as pictures of this photo.
//
//  The choice is seen, not read: each card is this picture laid in that format's film (`FilmCanvasView`, as the Film
//  Edge flow's cards draw it, larger), three across, named as a person who never shot film would name it ("6×6 方画幅",
//  "正方形": `FilmEdgeFormat.everydayName` / `everydayShape`). Both versions offer every format behind the filter;
//  专业版 adds 更多细节 (the five edge tools, `EdgeStepPanel(flat:)`). Both offer 方向 and 调整画面位置. The film's own 尺寸
//  (`FilmSizeSection`: the size the film is developed as while no edge is on) follows the section in the column.
//
//  **换一台相机** (the owner, 2026-11-25: "片边的换一台相机的功能怎么没了，记得加上去，同时写的通俗易懂一点"): the camera
//  body's seed (`filmEdge.cameraSeed`, the Body tool's 换一台) — the same kind of camera, another one of them, whose
//  frame corners, margins and holes fall a little differently. It was in the column flat before 个性化 folded the tools
//  away; it is a row of its own now, in both versions, under the cards.
//
//  The acts are `FilmEdgeColumn`'s, through the session: the switch (the first time on, the film lies the way the
//  picture does, shot through this Mac's body), and a format's card (the gate lies the way the picture does, the cut
//  starts again, a date face the format cannot print gives way to one it can).

import SwiftUI

struct FilmLabEdgeSection: View, Equatable {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let width: CGFloat
    /// Captured by the column: drawing never observes the session's monolithic edit.
    let edit: FrameEdit

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.session === b.session && a.frame == b.frame && a.width == b.width
            && FilmLabPersonalizeFilmInputs(a.edit) == FilmLabPersonalizeFilmInputs(b.edit)
    }

    @Environment(AppServices.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.filmLabColumnFrozen) private var frozen
    @AppStorage("filmlab.personalize.edge.more") private var moreShown = false

    private var edge: FilmEdgeSettings { edit.filmEdge }
    private var controlEdit: FrameEdit { frozen ? edit : session.edit }
    private var appliesFilm: Bool { edit.appliesFilm }
    private var canPlace: Bool { appliesFilm || (frame.usesEdgeOnly(edit) && edge.edgeOnlyFit == .fill) }
    private var pro: Bool { !FeatureFlags.simpleWindow }

    @State private var diceTurns = 0.0

    private var filter: FilmEdgeFormat.Filter {
        let kept = DevelopPanelPrefs.shared.filmEdgeFilter
        return FilmEdgeFormat.Filter.offered().contains(kept) ? kept : .all
    }

    private var cards: [FilmEdgeFormat] {
        filter.formats()
    }

    private var pictureAspect: Double {
        let a = frame.originalSize.aspect
        return edit.geometry.quarterTurns % 2 == 0 ? a : 1 / max(a, 0.0001)
    }

    var body: some View {
        FilmLabPersonalizeSection(title: L("Film Edge"), symbol: "film",
                                  value: appliesFilm ? edge.format.everydayName + Fmt.dot + edge.view.everydayLabel : L("Original · edge only"),
                                  offValue: frame.rawEdgeSource && !appliesFilm ? L("Turn on film for RAW edges.") : nil,
                                  isOn: Binding(get: { controlEdit.filmEdge.active && (controlEdit.appliesFilm || frame.allowsEdgeOnly) }, set: { setFilmEdge($0) }),
                                  enabled: appliesFilm || frame.allowsEdgeOnly, id: "film-edge") {
            VStack(alignment: .leading, spacing: 12) {
                FilmLabPersonalizeLabel(L("Camera"))
                Group {
                    SegmentedSwitch(options: FilmEdgeFormat.Filter.offered(),
                                    selection: Binding(get: { filter }, set: { f in
                                        DevelopPanelPrefs.shared.filmEdgeFilter = f
                                    }),
                                    title: { $0.everydayLabel }, track: Theme.card, size: 12, personalizeWalk: "filter")
                        .accessibilityLabel(L("Film Format Filter"))
                        .accessibilityIdentifier("filmlab.personalize.edge.filter")
                        .id("filmlab.personalize.walk.filter")
                    if !cards.contains(edge.format) {
                        Text(L("Chosen: \(edge.format.everydayName)")).font(Theme.Font.ui(11.5, .medium)).foregroundStyle(Theme.dim)
                    }
                }
                styleGrid
                if frame.usesEdgeOnly(edit) { fitChoice }
                direction
                anotherCamera
                // 普通版's hole colour and edge number (round 9); 专业版 has them in 更多细节.
                if !pro { FilmLabEdgeRollCard(session: session, edit: controlEdit) }
                HStack(spacing: 10) {
                    FilmLabPersonalizeLabel(L("Show"))
                    // Greyed where the format draws one view whatever is kept (135 Full Width: Strip).
                    let open = FilmEdgeOptions.view(edge)
                    SegmentedSwitch(options: FilmEdgeView.allCases,
                                    selection: Binding(get: { controlEdit.filmEdge.view },
                                                       set: { v in
                                                           let live = session.edit.filmEdge
                                                           if FilmEdgeOptions.view(live), v != live.view { session.change { $0.filmEdge.mode = v } }
                                                       }),
                                    title: { $0.everydayLabel }, segmentWidth: 96, track: Theme.card, personalizeWalk: "view")
                        .rowEnabled(open)
                        .accessibilityIdentifier("filmlab.personalize.edge.view")
                        .id("filmlab.personalize.walk.view")
                }
                HStack(spacing: 10) {
                    FilmLabPersonalizeLabel(L("Scan look"))
                    SegmentedSwitch(options: FilmEdgeScan.allCases,
                                    selection: Binding(get: { controlEdit.filmEdge.scanLook }, set: { choice in
                                        session.change { $0.filmEdge.chooseScan(choice) }
                                    }),
                                    title: { $0.title }, segmentWidth: 72, height: 34, track: Theme.card, size: 13, personalizeWalk: "scan")
                        .accessibilityIdentifier("filmlab.personalize.edge.scan")
                        .id("filmlab.personalize.walk.scan")
                }
                if pro || canPlace { more }
            }
            .padding(.horizontal, 16)
        }
        .task(id: frame.id) {
            if FilmLabCheckCopy.isOne { await FilmLabPersonalizeCheck.applyEdge(session, frame: frame, body: settings.bodySeed) }
        }
    }

    private var fitChoice: some View {
        HStack(spacing: 4) {
            ForEach(EdgeOnlyFit.allCases, id: \.self) { fit in
                let selected = controlEdit.filmEdge.edgeOnlyFit == fit
                Button { session.change { $0.filmEdge.edgeOnlyFit = fit } } label: {
                    Text(fit == .fill ? L("Fill") : L("Whole"))
                        .font(Theme.Font.ui(14, .semibold))
                        .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("filmlab.personalize.edge.fit." + fit.rawValue)
            }
        }
        .padding(3)
        .background(Theme.card.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }

    // MARK: 换一台相机

    /// The same kind of camera, another one of them: a new body seed (the Body tool's 换一台), so the frame's corners,
    /// margins and holes fall a little differently. The dice turns once a tap, so the tap is seen to have done something
    /// even where the change on the edge is a hair's.
    private var anotherCamera: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("Another camera")).font(Theme.Font.ui(13, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                Text(L("Same kind, another one: its border is a little different."))
                    .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            // Keep both pills at their natural width; a narrow column puts the new numbers below the camera.
            ChipFlow(spacing: 8, lineSpacing: 8) {
                anotherCameraButton
                Button(action: rollNumbers) {
                    Text(L("New numbers"))
                        .font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Theme.card, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .help(L("New numbers"))
                .accessibilityLabel(L("New numbers"))
                .accessibilityIdentifier("filmlab.personalize.edge.numbers")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Theme.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var anotherCameraButton: some View {
        Button(action: rollBody) {
            HStack(spacing: 6) {
                EdgeToolGlyph(tool: .body, color: Theme.text).frame(width: 16, height: 16)
                    .rotationEffect(.degrees(diceTurns))
                Text(L("Camera No. \(max(edge.cameraSeed, 1))"))
                    .font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(Theme.card, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .help(L("Another camera"))
        .accessibilityLabel(L("Another camera"))
        .accessibilityValue(L("Camera No. \(max(edge.cameraSeed, 1))"))
        .accessibilityIdentifier("filmlab.personalize.edge.another")
    }

    private func rollBody() {
        withAnimation(.easeOut(duration: 0.35)) { diceTurns += 180 }
        withAnimation(.easeOut(duration: 0.18)) { session.change { Self.rollBody(in: &$0) } }
    }

    static func rollBody(in edit: inout FrameEdit) {
        let before = edit.filmEdge.cameraSeed
        repeat { edit.filmEdge.cameraSeed = Int.random(in: FilmEdgeSettings.bodyRange) } while edit.filmEdge.cameraSeed == before
    }

    /// The upstream advance's draw: keep the camera and any manually chosen frame number.
    private func rollNumbers() {
        withAnimation(.easeOut(duration: 0.18)) { session.change { Self.rollNumbers(in: &$0) } }
    }

    static func rollNumbers(in edit: inout FrameEdit) {
        let before = edit.frameSeed
        repeat { edit.frameSeed = Int.random(in: 1...Int(Int32.max)) } while edit.frameSeed == before
    }

    // MARK: the formats

    private var styleGrid: some View {
        let gap: CGFloat = 8
        let side = floor((width - 32 - gap * 2) / 3)
        let formats = cards
        return VStack(alignment: .leading, spacing: gap) {
            ForEach(0..<((formats.count + 2) / 3), id: \.self) { row in
                let group = formats[(row * 3)..<min(row * 3 + 3, formats.count)]
                FilmLabStagedRow(order: group.contains(edge.format) ? 0 : row, height: 118) {
                    HStack(spacing: gap) {
                        ForEach(group) { format in card(format, width: side) }
                    }
                }
            }
        }
        .frame(width: side * 3 + gap * 2, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.personalize.edge.styles")
    }

    /// Each format follows the explicit strip direction, or the picture's shape until a direction is chosen.
    private func variant(_ format: FilmEdgeFormat) -> FrameEdit {
        var e = edit
        if format != e.filmEdge.format {
            e.filmEdge.take(format: format, stockID: e.params.filmStock)
            e.filmEdge.turn = Self.turn(for: e.filmEdge, pictureAspect: pictureAspect)
            e.filmEdge.framing = nil
        }
        e.dateBack.active = false
        return e
    }

    /// Format previews and applied choices keep the same half turn, including with automatic direction.
    private static func turn(for edge: FilmEdgeSettings, pictureAspect: Double) -> Int {
        edge.orientation?.turn(keeping: edge.turn)
            ?? (edge.format.defaultTurn(pictureAspect: pictureAspect) + (edge.turn >= 2 ? 2 : 0))
    }

    private func card(_ format: FilmEdgeFormat, width side: CGFloat) -> some View {
        let on = format == edge.format
        let stock = StockCatalog.shared.stock(edit.params.filmStock)
        let made = stock?.isMade(in: format) ?? true
        let previewEdit = variant(format)
        let box = CGSize(width: side - 12, height: 66)
        return Button { pick(format) } label: {
            FilmLabEdgeCardFace(preview: preview(previewEdit, in: box, selected: on), width: side, selected: on,
                                title: format.everydayName, detail: format.everydayShape)
                .equatable()
        }
        .buttonStyle(PressStyle())
        // A format this stock was never made in is shown, and cannot be chosen.
        .rowEnabled(made)
        .help(made ? format.everydayName : format.everydayName + L(", not made in this film"))
        .accessibilityLabel(format.everydayName + ", " + format.everydayShape + (made ? "" : L(", not made in this film")))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("filmlab.personalize.edge.style." + format.rawValue)
    }

    /// The same photograph and framing for format cards and direction choices; fit the canvas after its host turn.
    private func preview(_ edit: FrameEdit, in box: CGSize, selected: Bool) -> FilmLabEdgeCardPreview {
        FilmLabEdgeCardPreview(input: .init(frame: frame, edit: edit, bodySeed: settings.bodySeed, film: true),
                               box: box, selected: selected)
    }

    // MARK: 方向

    private var direction: some View {
        let side = floor((width - 32 - 8) / 2)
        return VStack(alignment: .leading, spacing: 8) {
            FilmLabPersonalizeLabel(L("Direction"))
            if edge.format.isCine, edge.format.acrossMM > edge.format.alongMM {
                Text(L("Movie film runs top to bottom."))
                    .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FilmLabStagedRow(order: FilmLabColumnMount.formatRows, height: 98) {
                HStack(spacing: 8) {
                    ForEach(FilmEdgeOrientation.allCases, id: \.self) { orientation in
                        directionCard(orientation, width: side)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.personalize.edge.direction")
    }

    private func directionCard(_ orientation: FilmEdgeOrientation, width side: CGFloat) -> some View {
        let on = edge.turn % 2 == (orientation == .across ? 0 : 1)
        let title = orientation == .across ? L("Across") : L("Upright")
        let edit = Self.oriented(variant(edge.format), to: orientation,
                                 source: CGSize(width: frame.originalSize.width, height: frame.originalSize.height))
        return Button {
            guard edge.orientation != orientation || edge.turn != edit.filmEdge.turn else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                session.change { $0.filmEdge = edit.filmEdge }
            }
        } label: {
            FilmLabEdgeCardFace(preview: preview(edit, in: CGSize(width: side - 12, height: 60), selected: on),
                                width: side, selected: on, title: title, detail: nil)
                .equatable()
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("filmlab.personalize.edge.direction." + orientation.rawValue)
    }

    /// The preview and the tap use the same cut: retain a placement only while it fits the turned gate.
    static func oriented(_ edit: FrameEdit, to orientation: FilmEdgeOrientation?, source: CGSize) -> FrameEdit {
        var e = edit
        e.filmEdge.orientation = orientation
        let aspect = Double(source.width / max(source.height, 1))
        let shownAspect = e.geometry.quarterTurns % 2 == 0 ? aspect : 1 / max(aspect, 0.0001)
        e.filmEdge.turn = Self.turn(for: e.filmEdge, pictureAspect: shownAspect)
        if let kept = e.filmEdge.framing,
           !FilmFraming.fits(kept, format: e.filmEdge.format, turn: e.filmEdge.turn, source: source) {
            e.filmEdge.framing = nil
        }
        return e
    }

    // MARK: framing in both modes, the tools in 专业版

    private var detailsShown: Bool { moreShown || FilmLabPersonalizeCheck.open == .edgeDetail }

    private var more: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                if pro {
                    Button { withAnimation(FilmLabSectionMotion.animation(reduce)) { moreShown.toggle() } } label: {
                        HStack(spacing: 5) {
                            FilmLabFoldChevron(open: detailsShown).font(Theme.Font.ui(9.5, .bold))
                            Text(L("More details")).font(Theme.Font.ui(12.5, .medium))
                        }
                        .foregroundStyle(Theme.secondaryText)
                        .frame(height: 26)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("filmlab.personalize.edge.more")
                }
                if canPlace {
                    Spacer(minLength: 0)
                    Button { router.show(appliesFilm ? .crop(frame.id) : .filmEdge(frame.id, .frame)) } label: {
                        Label(L("Move the picture"), systemImage: "crop").font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 10).frame(height: 26)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("filmlab.personalize.edge.framing")
                }
            }
            FilmLabFoldBody(open: pro && detailsShown) {
                FilmLabStagedRow(order: FilmLabColumnMount.formatRows + 5,
                                 height: CGFloat(EdgeTool.allCases.count) * (132 + Theme.Metric.rule)) {
                    EdgeStepPanel(film: model.filmEdge(for: frame, edit: edit, forcing: true),
                                  draft: frozen ? .constant(edit) : FilmLabEdgeDraft.binding(session), tool: .constant(.gate), width: width,
                                  editing: { down in if down { session.began(.shoot) } else { session.ended() } },
                                  changed: {}, flat: true)
                }
                // The panels are drawn to the column's width, their own margins inside it.
                .padding(.horizontal, -16)
                .padding(.top, 6)
            }
        }
        .filmLabFoldAnimation(value: pro && detailsShown)
    }

    // MARK: acts

    private func setFilmEdge(_ on: Bool) {
        guard on != session.edit.filmEdge.active else { return }
        let a = frame.originalSize.aspect
        let aspect = session.edit.geometry.quarterTurns % 2 == 0 ? a : 1 / max(a, 0.0001)
        let body = settings.bodySeed
        withAnimation(.easeOut(duration: 0.18)) {
            session.change { Self.setFilmEdge(on, in: &$0, pictureAspect: aspect, body: body) }
        }
    }

    static func setFilmEdge(_ on: Bool, in e: inout FrameEdit, pictureAspect: Double, body: Int) {
        guard on != e.filmEdge.active else { return }
        if on, e.filmEdge.cameraSeed == 0 {
            e.filmEdge.turn = Self.turn(for: e.filmEdge, pictureAspect: pictureAspect)
            e.filmEdge.cameraSeed = body
            if e.filmEdge.format.is120 { e.filmEdge.perforation = FilmEdgePerforation.starting(stockID: e.params.filmStock) }
        }
        e.setFilmEdgeActive(on)
    }

    private func pick(_ format: FilmEdgeFormat) {
        let a = frame.originalSize.aspect
        let aspect = session.edit.geometry.quarterTurns % 2 == 0 ? a : 1 / max(a, 0.0001)
        Self.pick(format, session: session, pictureAspect: aspect)
    }

    /// A format card's click (and `FilmLabLeakCheck`'s, the same act): the format through the session, and the
    /// reminder if it moved the frame's light leak. The owner (2026-12-20): 「因为更换大画幅而改变光晕，我希望有个小弹窗
    /// 提醒下」. Said here, at the click alone: a paste, an undo or a batch that changes the format says nothing.
    static func pick(_ format: FilmEdgeFormat, session: OpenFrameSession, pictureAspect aspect: Double) {
        guard format != session.edit.filmEdge.format else { return }
        let before = session.edit
        withAnimation(.easeOut(duration: 0.18)) {
            session.change { Self.pick(format, in: &$0, pictureAspect: aspect) }
        }
        if let said = leakReminder(after: session.edit, before: before) { MacLibraryActions.shared.remind(said) }
    }

    /// The reminder a pick says, if its new camera moves the frame's light leak (`FrameEdit.leakMoves`): where it
    /// lies and how big, or that the kind is not made on the new camera (an older engine's spot off 120).
    static func leakReminder(after new: FrameEdit, before old: FrameEdit) -> String? {
        guard new.leakMoves(from: old) else { return nil }
        if old.leakKindIsDrawn, !new.leakKindIsDrawn, let why = new.leak.kind.reason(on: new.leakCamera) { return why }
        return L("New format: the light leak moves and changes size")
    }

    static func pick(_ format: FilmEdgeFormat, in e: inout FrameEdit, pictureAspect: Double) {
        guard format != e.filmEdge.format else { return }
        e.filmEdge.take(format: format, stockID: e.params.filmStock)
        e.filmEdge.turn = Self.turn(for: e.filmEdge, pictureAspect: pictureAspect)
        e.filmEdge.framing = nil
        if !format.draws(e.dateBack.style), let face = DateBackFace.offered.first(where: format.draws) {
            e.dateBack.style = face
        }
    }
}

// MARK: - in everyday words

/// 个性化's names for the formats, the filter and the view: what a person who never shot film would call them. The
/// model's own labels (`label`, `cardTitle`) stay the film edge flow's and the clipboard's.
extension FilmEdgeFormat {
    var everydayName: String {
        switch self {
        case .f135: L("35mm full frame")
        case .half: L("Half frame")
        case .f645: L("645 medium format")
        case .f6x6: L("6×6 square")
        case .f6x7: L("6×7 medium format")
        case .f6x8: L("6×8 medium format")
        case .f6x9: L("6×9 medium format")
        case .xpan: L("XPan wide")
        case .sprocket135: L("35mm full width")
        case .f6x12: L("6×12 wide")
        case .f6x17: L("6×17 wide")
        case .super8: L("Super 8 movie")
        case .cine16: L("16mm movie")
        case .cine35: L("35mm movie")
        case .cine65: L("70mm movie")
        case .cine65x15: L("70mm giant screen")
        }
    }

    /// What the frame looks like.
    var everydayShape: String {
        switch self {
        case .f135, .f6x9: L("The usual 3:2")
        case .half: L("Tall, 3:4")
        case .f645, .f6x8: L("Close to 4:3")
        case .f6x6: L("Square shape")
        case .f6x7: L("Close to 5:4")
        case .xpan: L("Long, 2.7:1")
        case .sprocket135: L("Picture over the holes")
        case .f6x12: L("Long, 2:1")
        case .f6x17: L("Very long, 3:1")
        case .super8: L("Home movies")
        case .cine16: L("Small movie film")
        case .cine35: L("Cinema film")
        case .cine65: L("Big screen")
        case .cine65x15: L("Film runs sideways")
        }
    }
}

extension FilmEdgeFormat.Filter {
    var everydayLabel: String {
        switch self {
        case .all: L("All", as: "formats")
        case .film135: L("135 film")
        case .film120: L("120 film")
        case .panoramic: L("Wide", as: "formats")
        case .cine: L("Cine")
        }
    }
}

extension FilmEdgeView {
    /// 整条胶片: the whole width with its holes and print; 只留细边: a thin dark border round the picture.
    var everydayLabel: String { self == .strip ? L("Whole film") : L("Thin border") }
}

private struct FilmLabEdgeCardPreview: View, Equatable {
    let input: FilmLabMiniatureInput
    let box: CGSize
    let selected: Bool

    var body: some View {
        FilmLabMiniature(input: input, box: box, selected: selected) { plate, _ in
            if let plate {
                Image(decorative: plate.image, scale: 1).resizable()
                    .aspectRatio(plate.aspect, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            } else { RoundedRectangle(cornerRadius: 2).fill(Theme.rebate.opacity(0.18)) }
        }
        .frame(width: box.width, height: box.height)
    }
}

private struct FilmLabEdgeCardFace: View, Equatable {
    let preview: FilmLabEdgeCardPreview
    let width: CGFloat
    let selected: Bool
    let title: String
    let detail: String?

    var body: some View {
        VStack(spacing: 6) {
            preview.equatable()
            VStack(spacing: detail == nil ? 0 : 1) {
                Text(title).font(Theme.Font.ui(detail == nil ? 13 : 12.5, .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).minimumScaleFactor(detail == nil ? 1 : 0.8)
                if let detail {
                    Text(detail).font(Theme.Font.ui(10.5)).foregroundStyle(Theme.dim)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
            }
        }
        .padding(.top, 8).padding(.bottom, 7)
        .frame(width: width)
        .background(selected ? Theme.card : Theme.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.selectionFrame, lineWidth: 2) }
        }
        .contentShape(Rectangle())
    }
}
