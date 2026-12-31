//  LayerPage.swift — a pair's frame's or a double's exposure's own controls, under the pictures' rows on their page
//  (design/layers/LAYERS-SPEC.md §5, PRD-D §3.6, §3.7; 方案 A, 2026-12-26, drawing A-2's 8).
//
//  Only what is that picture's own: where it lies (摆放), its stops and its meter, its white balance (written to its
//  photograph, R3), a pair's frame's print and date, and the photograph itself (replace, remove). An empty layer shows
//  the way a photograph gets in. In 二级调色 a picture has nothing of its own, and one line says so. Which sections, in
//  which order, is `LayerRules.page`; this file draws them, in one run: they were six folding sections in six cards.

import SwiftUI

/// The picked picture's controls in 冲洗.
struct LayerPictureColumn: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let pick: LayerPick
    @Environment(AppServices.self) private var model
    @Environment(FrameCatalog.self) private var library

    private var stage: LayersStage { .shared }
    private var has: (UUID) -> Bool { { library.frame($0) != nil } }

    private var piece: LayerPiece { session.layerPiece }
    /// The photograph in the picked row, from the library; nil for an empty row and one that has left it.
    private var photograph: LibraryFrame? {
        switch (piece, pick) {
        case (.pair(let pair), .frame(let side)): pair[side].flatMap { $0.frame }.flatMap { library.frame($0) }
        case (.double(let double), .exposure(let position)): double[position].flatMap { library.frame($0.frame) }
        default: nil
        }
    }
    private var name: String { LayerRules.rows(piece, has: has).first { $0.pick == pick }?.name ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            Text(name).font(Theme.Font.ui(15, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
            switch LayerRules.page(pick, piece: piece, mode: .develop, has: has) {
            case .film, .standsDown, .mask, .watermark: EmptyView()
            case .empty: empty
            case .picture(let sections): ForEach(sections, id: \.self) { section($0) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.page." + pick.key)
    }

    // MARK: an empty layer

    private var empty: some View {
        let double = { if case .double = piece { true } else { false } }()
        return VStack(alignment: .leading, spacing: 12) {
            Note(double ? L("An empty layer is unexposed film: the frame develops with the other exposure’s light alone.")
                 : L("An empty hole is unexposed film."))
            Note(double ? L("Fill both exposures to export the double exposure.") : L("Fill both frames to export the pair."))
            CapsuleButton(title: double ? L("Add Exposure") + "…" : L("Add Frame") + "…", height: 32) {
                stage.asking = .init(frame: frame.id, pick: pick)
            }
            .accessibilityIdentifier("layers.add." + pick.key)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.top, 4)
    }

    // MARK: the sections

    @ViewBuilder private func section(_ section: LayerSection) -> some View {
        switch section {
        case .arrange: arrange
        case .exposure: pairExposure
        case .advanced: doubleExposure
        case .whiteBalance: whiteBalance
        // Its own card is the group's (`EnlargerGroup`): none round it.
        case .enlarger: EnlargerGroup(session: session).padding(.top, 6)
        case .dateBack: dateBack
        case .photograph: photographSection
        }
    }

    /// 摆放: the way in, and a double's flip.
    private var arrange: some View {
        LayerLine(L("Arrange")) {
            if case .double(let double) = piece, case .exposure(let position) = pick {
                Chip(title: L("Flip Horizontally"), on: double[position]?.placement.flipped ?? false,
                     height: 26, size: 12.5, padding: 12) { model.flipDouble(frame.id, position) }
                    .accessibilityIdentifier("layers.page.flip")
            }
            Chip(title: L("Arrange") + "…", height: 26, size: 12.5, padding: 12) {
                stage.arranging = .init(frame: frame.id, pick: pick)
            }
            .accessibilityIdentifier("layers.page.arrange")
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(placedText)
    }

    private var placedText: String {
        switch (piece, pick) {
        case (.pair(let pair), .frame(let side)): pair[side].map { PairWords.placed($0.placement) } ?? ""
        case (.double(let double), .exposure(let position)): double[position].map { DoubleExposure.placedText($0.placement) } ?? ""
        default: ""
        }
    }

    /// A pair's frame's own stops, where they land, and its meter (G5: the wide column had the whole's alone).
    @ViewBuilder private var pairExposure: some View {
        if case .pair(let pair) = piece, case .frame(let side) = pick, let hole = pair[side] {
            LayerLine(L("Meter")) {
                PairScopePill(scope: hole.exposureScope, of: L("exposure")) { scope in
                    model.changePair(frame.id) { piece, _ in piece[side]?.exposureScope = scope }
                }
                meter(hole.meter(film: session.edit.params)) { method in
                    model.changePair(frame.id) { piece, look in piece.take(meter: method, on: side, look: &look.params) }
                }
            }
            ValueSlider(title: L("Exposure"),
                        value: Binding(get: { hole.exposureEV },
                                       set: { ev in model.changePair(frame.id) { piece, look in piece.exposure(ev, of: side, look: &look.params) } }),
                        range: HalfFramePair.exposureRange, step: 0.05, text: { Fmt.signed($0, decimals: 2) + " EV" },
                        detentAtRest: true, onEditingChanged: session.editing(.shoot))
                .padding(.horizontal, 16).frame(height: 40)
        }
    }

    /// A double's exposure's own stops and meter. Balance, over it, is the control; these are the numbers under it (R4),
    /// and moving one moves Balance, in sight.
    @ViewBuilder private var doubleExposure: some View {
        if case .double(let double) = piece, case .exposure(let position) = pick, let exposure = double[position] {
            LayerLine(L("Meter")) {
                meter(exposure.meter(film: session.edit.params)) { model.setDoubleMeter(frame.id, position, $0) }
            }
            ValueSlider(title: L("Exposure"),
                        value: Binding(get: { exposure.exposureEV }, set: { model.setDoubleExposure(frame.id, position, ev: $0) }),
                        range: DoubleExposure.exposureRange, rest: DoubleExposure.madeEV, step: 0.05,
                        text: { Fmt.signed($0, decimals: 2) + " EV" }, detentAtRest: true,
                        onEditingChanged: session.editing(.shoot))
                .padding(.horizontal, 16).frame(height: 40)
        }
    }

    private func meter(_ now: AEMethod, take: @escaping (AEMethod) -> Void) -> some View {
        PillMenu(label: now == .custom ? L("Source") : now.title,
                 rows: AEMethod.offered.map { PillMenu<AEMethod>.Row(option: $0, title: $0.title) },
                 selected: now, accessibilityName: L("Meter"), pick: take)
    }

    /// The picture's white balance: its photograph's own decode, written there (R3).
    @ViewBuilder private var whiteBalance: some View {
        switch (piece, pick) {
        case (.pair, .frame(let side)):
            LayerWhiteBalance(session: session, subject: photograph, inPair: true,
                              change: { model.changeDecode(of: side, in: frame.id, $0) },
                              lifted: { model.keepDecode(of: side, in: frame.id) })
        case (.double, .exposure(let position)):
            LayerWhiteBalance(session: session, subject: photograph, inPair: false,
                              change: { model.changeDecode(on: DoubleExposure.Layer(position), inDouble: frame.id, $0) },
                              lifted: { model.keepDecode(of: position, inDouble: frame.id) })
        default: EmptyView()
        }
    }

    /// A pair's frame's own date.
    @ViewBuilder private var dateBack: some View {
        if case .pair(let pair) = piece, case .frame(let side) = pick {
            let back = session.edit.dateBack
            let dated = Binding(get: { pair.prints(side, back: back) }, set: { on in
                model.changePair(frame.id) { piece, look in piece.setDated(on, side, back: &look.dateBack) }
            })
            LayerLine(L("Date Back")) {
                SpkToggle(isOn: dated, size: .compact)
                    .accessibilityLabel(L("Date Back on this frame"))
                    .accessibilityIdentifier("layers.page.date")
            }
            .switchRow(dated)
            .help(PairWords.dateNote(back, strip: pair.wearsFilmEdge))
            if dated.wrappedValue && back.style == .data && !pair.wearsFilmEdge {
                Note(L("Data needs Film Edge")).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 8)
            }
        }
    }

    /// The photograph itself: which it is, and replacing or removing it. Where one of the two cannot be done, why.
    @ViewBuilder private var photographSection: some View {
        let free = mayChange || photograph == nil
        let removable = free && otherHeld
        FoldRule().padding(.horizontal, 14).padding(.vertical, 8)
        LayerLine(L("Photograph")) {
            Text(photograph?.fileName ?? L("Not in the library"))
                .font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.dim)
                .lineLimit(1).truncationMode(.middle)
            Chip(title: L("Replace") + "…", height: 26, size: 12.5, padding: 12, dim: !free) {
                if free { stage.asking = .init(frame: frame.id, pick: pick) }
            }
            .accessibilityIdentifier("layers.page.replace")
            Chip(title: L("Remove"), height: 26, size: 12.5, padding: 12, dim: !removable) {
                if removable { remove() }
            }
            .accessibilityIdentifier("layers.page.remove")
        }
        if let why = photographNote(free: free) {
            Note(why).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 8)
                .accessibilityIdentifier("layers.page.photo")
        }
    }

    private var mayChange: Bool {
        switch (piece, pick) {
        case (.pair(let pair), .frame(let side)): pair.mayChange(side)
        case (.double(let double), .exposure(let position)): double.mayChange(position)
        default: false
        }
    }

    private var otherHeld: Bool {
        switch (piece, pick) {
        case (.pair(let pair), .frame(let side)): pair[side.other] != nil
        case (.double(let double), .exposure(let position)): double[position.other] != nil
        default: false
        }
    }

    private func photographNote(free: Bool) -> String? {
        let double = { if case .double = piece { true } else { false } }()
        if photograph == nil {
            return double ? L("This photograph is no longer in the library. Replace or remove it.")
                : L("This frame is no longer in the library. Replace or remove it.")
        }
        if !free {
            return double ? L("The double exposure began with this photograph: it stays. Swap Top and Bottom moves it.") : PairWords.begunWith
        }
        return nil
    }

    private func remove() {
        withAnimation(.easeOut(duration: 0.18)) {
            switch (piece, pick) {
            case (.pair, .frame(let side)):
                model.changePair(frame.id) { piece, look in piece.fill(side, with: nil, look: &look.params) }
            case (.double, .exposure(let position)):
                model.removeDouble(frame.id, position)
            default: break
            }
        }
    }
}

/// A section's name on a picture's page: the column's hairline and a 32-unit line, with what trails it.
struct LayerSectionTitle<Accessory: View>: View {
    let title: String
    var rule = true
    @ViewBuilder var accessory: () -> Accessory

    init(_ title: String, rule: Bool = true, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title; self.rule = rule; self.accessory = accessory
    }

    var body: some View {
        VStack(spacing: 0) {
            if rule { FoldRule() }
            HStack(spacing: 8) {
                Text(title).font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                accessory()
            }
            .padding(.horizontal, 16)
            .frame(height: FoldHeader<EmptyView, EmptyView>.height)
        }
    }
}

extension LayerSectionTitle where Accessory == EmptyView {
    init(_ title: String, rule: Bool = true) { self.init(title, rule: rule) { EmptyView() } }
}

/// One line of a picture's controls: its name, and at the end what sets it.
struct LayerLine<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing) { self.title = title; self.trailing = trailing }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.Font.ui(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 38)
    }
}

/// A picture's white balance: its photograph's Temperature and Tint, and back to the camera's own.
struct LayerWhiteBalance: View {
    let session: OpenFrameSession
    /// The photograph whose decode this is; nil when it has left the library.
    let subject: LibraryFrame?
    let inPair: Bool
    let change: ((inout DecodeSettings) -> Void) -> Void
    let lifted: () -> Void
    /// The camera's own numbers, kept from when the page first showed the photograph under As Shot.
    @State private var camera: [LibraryFrame.ID: (temperature: Double, tint: Double)] = [:]

    private var decode: DecodeSettings { subject?.edit.decode ?? DecodeSettings() }
    private var reach: PanelNotes.SceneReach {
        guard let subject else { return .gone }
        if subject.isDemo || subject.developsFromRAW { return inPair ? .rawInPair : .raw }
        return subject.isRAW ? .previewCopy : .notRAW
    }

    var body: some View {
        let d = decode
        let reaches = reach.reaches
        VStack(spacing: 0) {
            LayerLine(L("White Balance")) {
                Chip(title: L("As Shot"), on: d.isAsShot, height: 26, size: 12.5, padding: 12, dim: !reaches) {
                    guard reaches, !d.isAsShot else { return }
                    change { d in d.setAsShot(camera: subject.flatMap { camera[$0.id] }) }
                    lifted()
                }
                .accessibilityIdentifier("layers.page.wb.as-shot")
            }
            Group {
                // The scales' tints are Decode's own (`ScenePanel`): where each slider takes the picture.
                ValueSlider(title: L("Temperature"), value: binding(\.temperature), range: 2000...10000, rest: 5500, step: 50,
                            text: { "\(Int($0.rounded())) K" }, sub: d.temperatureAsShot && !d.isAsShot ? L("As Shot") : nil,
                            tint: { Color.lerp(0x5F86C9, 0xE0B25E, $0) }, showsRest: false, onEditingChanged: editing)
                    .frame(height: 40)
                ValueSlider(title: L("Tint"), value: binding(\.tint), range: -150...150, step: 1,
                            text: { Fmt.signed($0, decimals: 0) }, sub: d.tintAsShot && !d.isAsShot ? L("As Shot") : nil,
                            tint: { Color.lerp(0x6FBF73, 0xB77BD0, $0) },
                            onEditingChanged: editing)
                    .frame(height: 40)
            }
            .padding(.horizontal, 16)
            .rowEnabled(reaches)
            // It is the photograph's own, wherever else it is used.
            .help(reaches ? L("White balance is written to this photograph in the library.") : "")
            if !reaches {
                Note(PanelNotes.whiteBalance(reach).first ?? "").frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 8)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.page.wb")
        .task(id: subject?.id) {
            guard let subject, subject.edit.decode.isAsShot, camera[subject.id] == nil else { return }
            camera[subject.id] = (subject.edit.decode.temperature, subject.edit.decode.tint)
        }
    }

    private var editing: (Bool) -> Void {
        let page = session.editing(.shoot)
        return { down in
            page(down)
            if !down { lifted() }
        }
    }

    private func binding(_ path: WritableKeyPath<DecodeSettings, Double>) -> Binding<Double> {
        Binding(get: { decode[keyPath: path] },
                set: { v in change { d in if path == \DecodeSettings.tint { d.setTint(v) } else { d.setTemperature(v) } } })
    }
}

/// 二级调色 with a picture picked: it works on the finished picture, so a picture has nothing there, and this line says so.
/// 返回, over it, leads to the tools.
struct LayerStandsDown: View {
    let name: String

    var body: some View {
        Note(L("\(name) has no edits of its own. Edit works on the whole film."))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("layers.page.stands-down")
    }
}

/// Decode's White Balance with 胶片 picked on a pair or a double (R3): it is each picture's, so the whole has
/// none — one line, and one way into each picture's own.
struct LayerWhiteBalanceLinks: View {
    let session: OpenFrameSession
    @Environment(FrameCatalog.self) private var library

    var body: some View {
        let piece = session.layerPiece
        let rows = LayerRules.whiteBalanceRows(LayerRules.rows(piece, has: { library.frame($0) != nil }))
        let double = { if case .double = piece { true } else { false } }()
        VStack(alignment: .leading, spacing: 6) {
            Note(double ? L("White balance belongs to each exposure.") : L("White balance belongs to each frame."))
            HStack(spacing: 8) {
                ForEach(rows) { row in
                    Chip(title: row.name, height: 26, size: 12.5, padding: 12) { session.pick(row: row.pick) }
                        .accessibilityIdentifier("layers.wb." + row.pick.key)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, FoldHeader<EmptyView, EmptyView>.titleInset).padding(.trailing, 16).padding(.bottom, 10)
    }
}

/// 格式's 多重曝光 section with 胶片 picked: whose the frame is, and the swap.
struct DoublePieceSection: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let double: DoubleExposure
    @Environment(AppServices.self) private var model
    @Environment(FrameCatalog.self) private var library
    private var stage: LayersStage { .shared }

    var body: some View {
        let has: (UUID) -> Bool = { library.frame($0) != nil }
        let target = LayerRules.arranges(.film, piece: .double(double), last: stage.lastExposure[frame.id], has: has)
        VStack(spacing: 0) {
            LayerSectionTitle(L("Double Exposure"), rule: false)
            Note(DoubleWords.frameIsBottoms)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 6)
            HStack(spacing: 8) {
                Chip(title: L("Swap Top and Bottom"), height: 26, size: 12.5, padding: 12, dim: !double.isFilled) {
                    if double.isFilled { model.swapDouble(frame.id) }
                }
                .accessibilityIdentifier("layers.double.swap")
                Chip(title: L("Arrange") + "…", height: 26, size: 12.5, padding: 12, dim: target == nil) {
                    guard let target else { return }
                    session.pick(row: target)
                    stage.arranging = .init(frame: frame.id, pick: target)
                }
                .accessibilityIdentifier("layers.double.arrange")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).frame(height: 34)
            Note(L("The bottom sets the frame and the date"))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 10)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.double.section")
    }
}
