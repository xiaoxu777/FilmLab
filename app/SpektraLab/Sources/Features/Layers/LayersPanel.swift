//  LayersPanel.swift — what the 蒙版 page keeps, and the rows of a pair's or a double's pictures
//  (design/layers/LAYERS-SPEC.md §2–§4, PRD-D §3.7).
//
//  **In and out** (方案 A, the owner's pick 2026-12-26: "图三，图层功能不明确，用户根本找不到怎么返回上级菜单。图层的显示方式
//  请参考 Lightroom"). Until then a 图层 card stood over every column: its rows were the pictures and the masks, and the
//  only ways back to the film's column were its 胶片 row and a line at the page's foot. Now the column holds one row
//  (`LayersEntryRow`), and a press on it opens a page of its own (`LayersPage`) under a bar that leads back
//  (`LayersBackBar`; Esc does the same). What is picked is still the session's (`OpenFrameSession.layerPick`): 胶片 is the
//  column, any other row is on the page, so nothing of what a pick means has moved. `LayersStage` holds the page's own
//  state and the ways in and out; which rows there are and when the page is shown is `LayerRules`.

import SwiftUI

/// What of the 蒙版 page is the window's and not the piece's: which picture it is open on, the picture being arranged,
/// the exposure a double was last about, the sheet that asks for a photograph. One for the window — there is one
/// develop page.
@MainActor @Observable final class LayersStage {
    static let shared = LayersStage()

    struct Arranging: Equatable {
        var frame: LibraryFrame.ID
        var pick: LayerPick
    }
    /// 摆放 is open on this picture (`ArrangeStage`).
    var arranging: Arranging?
    /// The exposure a double's page was last about: what 裁剪 arranges with 胶片 picked (`LayerRules.arranges`).
    var lastExposure: [LibraryFrame.ID: DoubleExposure.Position] = [:]

    struct Asking: Identifiable, Equatable {
        var frame: LibraryFrame.ID
        var pick: LayerPick
        var id: String { "\(frame)-\(pick.key)" }
    }
    /// A photograph is being asked for, for this row (`LayerPhotoPicker`).
    var asking: Asking?
    /// Export was refused, and why: the alert over the page (`LayerRules.refusal`).
    var refused: Asking?
    /// A mask asked to be renamed from its ⋯ (its row starts the field when it sees its id).
    var renaming: UUID?

    /// The picture the page is open on, whether or not a row is picked there (`LayerRules.showsPage`).
    private(set) var openOn: LibraryFrame.ID?
    /// The row each picture's page was last on: it opens there again.
    @ObservationIgnored private var last: [LibraryFrame.ID: LayerPick] = [:]
    /// A pick made for the page (a photograph handed over, a change of mode) moves nothing of its own.
    @ObservationIgnored private var quiet = false

    func arranging(_ frame: LibraryFrame.ID) -> LayerPick? { arranging?.frame == frame ? arranging?.pick : nil }

    // MARK: in and out

    /// The entry row pressed: the page, on the row it was last on, else the first (`LayerRules.entry`).
    func enter(_ session: OpenFrameSession) {
        guard !session.showsLayersPage else { return }
        if let row = entry(session) {
            session.pick(row: row)
        } else {
            openOn = session.frameID
            step(forward: true)
        }
    }

    /// A new mask with `tool`: the page with nothing picked and the tool lit, so its first stroke or drag makes the mask
    /// (`MaskTools.beginStroke`). Put down with nothing drawn, the page goes back to the mask it was on (`rest`).
    func begin(_ tool: MaskTool, on session: OpenFrameSession) {
        guard LayerRules.takesMasks(session.layerPiece) else { return }
        let was = session.showsLayersPage
        keepLast(session)
        session.maskPick = nil
        openOn = session.frameID
        MaskTools.shared.join = nil
        MaskTools.shared.light(tool)
        if !was { step(forward: true) }
    }

    /// 返回 and Esc: back to the mode's own column. What was only the page's goes with it: the tool in the hand, the mask
    /// or the exposure shown alone, the open list. The edit is not touched.
    func leave(_ session: OpenFrameSession) {
        guard session.showsLayersPage else { return }
        let tools = MaskTools.shared
        keepLast(session)
        openOn = session.frameID
        tools.putDown()
        tools.sources = nil
        tools.alone = false
        MaskFinding.shared.peopleOpen = false
        if session.alone != nil { session.alone = nil }
        session.maskNote = nil
        session.pick(row: .film)
    }

    /// A mask picked by an act on the edit (made, duplicated): the page is open on its picture.
    func holds(_ session: OpenFrameSession) {
        if openOn != session.frameID { openOn = session.frameID }
    }

    /// The tool put down with nothing drawn and nothing picked: the mask the page was on before.
    func rest(_ session: OpenFrameSession) {
        guard openOn == session.frameID, session.layerPick == .film, MaskTools.shared.lit == nil, let row = entry(session) else { return }
        session.pick(row: row)
    }

    /// Another photograph (`DevelopWorkspace.switchFrame`): the page stays open from a photograph's masks to another's,
    /// as Lightroom's does; anything else opens on its own column. 人's rows were this photograph's people.
    func follow(from session: OpenFrameSession, to next: LibraryFrame?) {
        MaskFinding.shared.peopleOpen = false
        keepLast(session)
        guard let next else { openOn = nil; return }
        let piece: LayerPiece = if let d = next.double { .double(d) } else if let p = next.pair { .pair(p) } else { .single }
        openOn = LayerRules.follows(from: session.layerPiece, to: piece, open: session.showsLayersPage) ? next.id : nil
    }

    /// The photograph is on the page: with the page open on it, its mask picked; with the page not open, a row still
    /// picked from an earlier visit is let go, so the page is never found open where nobody opened it.
    func arrived(_ session: OpenFrameSession) {
        quietly {
            if openOn == session.frameID { rest(session) }
            else if session.layerPick != .film, session.layerPick.watermarkID == nil { session.pick(row: .film) }
        }
    }

    /// Closed without a move of its own: 二级调色 entered from another mode, whose own move it is.
    func close(_ session: OpenFrameSession) {
        quietly { leave(session) }
    }

    func quietly(_ act: () -> Void) {
        let was = quiet
        quiet = true
        act()
        quiet = was
    }

    /// A row picked on `session`'s picture (`OpenFrameSession.pick(row:)`): a mask or a picture is on the page, 胶片 is the
    /// way out of it.
    fileprivate func picked(_ row: LayerPick, on session: OpenFrameSession, wasOpen: Bool) {
        if row.maskID != nil || row.isPicture {
            openOn = session.frameID
            last[session.frameID] = row
        } else if openOn == session.frameID {
            openOn = nil
        }
        let open = session.showsLayersPage
        if open != wasOpen { step(forward: open) }
    }

    private func entry(_ session: OpenFrameSession) -> LayerPick? {
        LayerRules.entry(LayerRules.rows(session.layerPiece, layers: session.maskLayers, has: { _ in true }), last: last[session.frameID])
    }

    private func keepLast(_ session: OpenFrameSession) {
        let row = session.layerPick
        if row.maskID != nil || row.isPicture { last[session.frameID] = row }
    }

    /// The column steps to the page or back as between two modes (`FilmLabModeMotion.step`).
    private func step(forward: Bool) {
        if !quiet { FilmLabModeMotion.step(forward: forward) }
    }
}

extension OpenFrameSession {
    /// What this page is of, as the 蒙版 page reads it.
    var layerPiece: LayerPiece {
        if let double { return .double(double) }
        if FeatureFlags.halfFramePair, let pair { return .pair(pair) }
        return .single
    }

    /// **The row picked**: the one pick the views read, whichever piece it is of (the pair's `layer`, the
    /// double's `doubleLayer`). 胶片 for a single frame.
    var layerPick: LayerPick {
        switch layerPiece {
        case .single:
            if let id = watermarkPick, LayerRules.held(.watermark(id), in: .single, marks: shownMarks) != .film { .watermark(id) }
            else { LayerRules.held(maskPick.map(LayerPick.mask) ?? .film, in: .single, layers: edit.layers) }
        case .pair: LayerPick(layer)
        case .double: LayerPick(doubleLayer)
        }
    }

    /// Whether the column is the 蒙版 page (`LayerRules.showsPage`).
    var showsLayersPage: Bool {
        LayerRules.showsPage(layerPiece, pick: layerPick, open: LayersStage.shared.openOn == frameID, tool: MaskTools.shared.lit != nil)
    }

    /// Pick a row. Nothing is developed for it: a pick changes what the controls are about.
    func pick(row: LayerPick) {
        let wasOpen = showsLayersPage
        stageNotice = nil
        switch layerPiece {
        case .single:
            maskPick = row.maskID
            watermarkPick = row.watermarkID
        case .pair: if let l = row.pairLayer { pick(l) }
        case .double:
            if let l = row.doubleLayer { pickLayer(l) }
            if case .exposure(let p) = row { LayersStage.shared.lastExposure[frameID] = p }
        }
        LayersStage.shared.picked(row, on: self, wasOpen: wasOpen)
    }
}

/// The rows of a pair's frames or a double's exposures, the top over the bottom as they lie, and a double's Balance under
/// them — it is about both exposures, so it is on neither's own part of the page. Over the page's controls, and over 摆放
/// while it is open, where a row moves 摆放 to its picture.
struct LayerPictureRows: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    private var stage: LayersStage { .shared }
    @Environment(AppServices.self) private var model
    @Environment(FrameCatalog.self) private var library

    private var piece: LayerPiece { session.layerPiece }
    private var has: (UUID) -> Bool { { library.frame($0) != nil } }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(LayerRules.listed(LayerRules.rows(piece, alone: session.alone, has: has))) { row($0) }
            if LayerRules.showsBalance(piece), case .double(let double) = piece {
                LayerBalance(frameID: frame.id, double: double)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.pictures")
        // An exposure that has gone takes its eye with it.
        .onChange(of: piece) { _, now in
            if case .double(let d) = now, LayerRules.alone(session.alone, in: d, has: has) != session.alone { session.alone = nil }
        }
    }

    private func row(_ row: LayerRow) -> some View {
        let arranging = stage.arranging(frame.id) != nil
        return LayerRowView(row: row, picked: row.pick == session.layerPick,
                            picture: row.photograph.flatMap { library.frame($0)?.picture },
                            pick: {
                                guard arranging else { session.pick(row: row.pick); return }
                                guard LayerRules.arrangeable(row) else { return }
                                session.pick(row: row.pick)
                                stage.arranging = .init(frame: frame.id, pick: row.pick)
                            },
                            eye: {
                                guard case .exposure(let position) = row.pick else { return }
                                model.showAlone(frame.id, LayerRules.eyeTapped(position, alone: session.alone))
                            },
                            add: { stage.asking = .init(frame: frame.id, pick: row.pick) },
                            menu: { if !arranging { LayerMenu(session: session, frame: frame, row: row.pick) } })
            .opacity(arranging && !LayerRules.arrangeable(row) ? 0.4 : 1)
    }
}

/// One picture's row: its thumbnail, its name, and at its end its share, its menu while it is picked, and its eye.
struct LayerRowView<Actions: View>: View {
    let row: LayerRow
    let picked: Bool
    let picture: PictureRef?
    let pick: () -> Void
    let eye: () -> Void
    let add: () -> Void
    @ViewBuilder let menu: () -> Actions
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            thumbnail.frame(width: LayerRowMetric.thumbnail.width, height: LayerRowMetric.thumbnail.height)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(row.name)
                .font(Theme.Font.ui(13.5, picked ? .semibold : .medium))
                .foregroundStyle(row.isEmpty && !picked ? Theme.secondaryText : Theme.text)
                .lineLimit(1)
                .padding(.leading, 11)
            Spacer(minLength: 8)
            trailing
            if picked { LayerRowMenu(menu: menu) }
            eyeSlot
        }
        .padding(.horizontal, 10)
        .frame(height: LayerRowMetric.height)
        .contentShape(Rectangle())
        .onTapGesture(perform: pick)
        .contextMenu(menuItems: menu)
        .modifier(LayerRowGround(picked: picked, hovering: hovering))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.name)
        .accessibilityValue(value)
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, pick)
        .accessibilityIdentifier("layers.row." + row.pick.key)
    }

    /// What VoiceOver says after the name: empty, gone, its share, alone.
    private var value: String {
        var parts: [String] = []
        switch row.content {
        case .empty: parts.append(L("Empty"))
        case .missing: parts.append(L("Not in the library"))
        default: break
        }
        if let share = row.shareText { parts.append(share) }
        if row.eye == .alone { parts.append(L("shown alone")) }
        if row.eye == .out { parts.append(L("not shown")) }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder private var eyeSlot: some View {
        if row.eye != .none, case .exposure(let position) = row.pick {
            Button(action: eye) {
                Image(systemName: row.eye == .out ? "eye.slash" : "eye")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(row.eye == .alone ? Theme.accent : row.eye == .out ? Theme.dim : Theme.secondaryText)
                    .frame(width: 28, height: LayerRowMetric.height).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, -4)
            .help(row.eye == .alone ? L("Show Both Exposures") : L("Show Alone"))
            .accessibilityLabel(row.eye == .alone ? L("Show Both Exposures") : L("Show Alone"))
            .accessibilityIdentifier("layers.eye." + (position == .top ? "top" : "bottom"))
        }
    }

    @ViewBuilder private var thumbnail: some View {
        switch row.content {
        case .photograph:
            if let picture { FramePicture(picture: picture, pointSize: LayerRowMetric.thumbnail.width) } else { Theme.card }
        case .missing:
            ZStack {
                Theme.card
                Image(systemName: "questionmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
            }
        case .empty:
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(picked ? Theme.text.opacity(0.5) : Theme.dim, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        case .film, .mask, .watermark:
            // 胶片 is the column the page came from; a mask's row is `MaskLayerRowView`'s.
            Color.black
        }
    }

    @ViewBuilder private var trailing: some View {
        if row.isEmpty {
            Button(action: add) {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Add a photograph"))
            .accessibilityLabel(L("Add a photograph"))
            .accessibilityIdentifier("layers.add." + row.pick.key)
        } else if case .missing = row.content {
            Text(L("Not in the library")).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.dim).lineLimit(1)
        } else if let share = row.shareText {
            Text(share).font(Theme.Font.ui(12, .medium).monospacedDigit()).foregroundStyle(Theme.dim).lineLimit(1)
                .padding(.trailing, picked ? 0 : 8)      // the picked row's ⋯ has room of its own
        }
    }
}

/// The page's rows, a mask's and a picture's alike.
enum LayerRowMetric {
    static let height: CGFloat = 40
    static let thumbnail = CGSize(width: 42, height: 28)
    /// Where the words start, from the card's inner edge: the parts under a mask line up with its name.
    static let words: CGFloat = 10 + 42 + 11
}

/// The picked row's ground, and the hovered one's: a plain fill, no line round it.
struct LayerRowGround: ViewModifier {
    let picked: Bool
    let hovering: Bool
    func body(content: Content) -> some View {
        content
            .background(picked ? Theme.card : hovering ? Theme.card.opacity(0.5) : .clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .padding(.horizontal, 6)
    }
}

/// ⋯ on the picked row: what a secondary click on the row opens.
struct LayerRowMenu<Actions: View>: View {
    @ViewBuilder let menu: () -> Actions
    var body: some View {
        Menu(content: menu) {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text)
                .frame(width: 28, height: LayerRowMetric.height).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .padding(.leading, 6)
        .accessibilityLabel(L("More"))
        .accessibilityIdentifier("layers.menu")
    }
}

/// Balance, under the rows: the top's share of the frame's light, developed while it is dragged (R2).
struct LayerBalance: View {
    let frameID: LibraryFrame.ID
    let double: DoubleExposure
    @Environment(AppServices.self) private var model
    @State private var dragging = false

    private var share: Double { double.balance ?? 0.5 }

    var body: some View {
        VStack(spacing: 0) {
            // The one slider's parts (`ValueSlider`): its field reads and takes a percentage, which the whole
            // slider's field cannot (it parses a bare number as the value), and "Top 50 %" does not fit 62 units.
            HStack(alignment: .center, spacing: 8) {
                // Whose share the number is (the top's) its tip says; each row over it has its own share.
                Text(L("Balance")).font(Theme.Font.ui(13.5, .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 92, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.setDoubleBalance(frameID, 0.5) }
                    .accessibilityHidden(true)
                SliderTrack(value: Binding(get: { share },
                                           set: { s in
                                               if dragging { model.balanceDrag(frameID, .changed, to: s) } else { model.setDoubleBalance(frameID, s) }
                                           }),
                            range: BalanceTrack.range, rest: 0.5, step: 0.01, detentAtRest: true,
                            onEditingChanged: { down in
                                guard down != dragging else { return }
                                dragging = down
                                model.balanceDrag(frameID, down ? .began : .ended)
                            })
                    .frame(height: 28)
                SliderField(shown: "\(Int((share * 100).rounded())) %", width: 78,
                            parse: { SliderField.number(from: $0.replacingOccurrences(of: "%", with: "")).map { $0 / 100 } },
                            commit: { model.setDoubleBalance(frameID, $0.clamped(to: BalanceTrack.range)) })
            }
            .padding(.horizontal, 16)
            .frame(height: 40)
        }
        .help(L("Top’s share"))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Balance"))
        .accessibilityValue(BalanceTrack.valueText(share))
        .accessibilityIdentifier("layers.balance")
    }
}

/// What a picture's row can be asked to do: its ⋯, and a secondary click.
struct LayerMenu: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let row: LayerPick
    @Environment(AppServices.self) private var model
    @Environment(FrameCatalog.self) private var library
    private var stage: LayersStage { .shared }
    private var has: (UUID) -> Bool { { library.frame($0) != nil } }

    var body: some View {
        switch session.layerPiece {
        case .single: EmptyView()
        case .pair(let pair): pairItems(pair)
        case .double(let double): doubleItems(double)
        }
    }

    @ViewBuilder private func arrange(_ piece: LayerPiece) -> some View {
        let target = LayerRules.arranges(row, piece: piece, last: stage.lastExposure[frame.id], has: has)
        Button {
            guard let target else { return }
            session.pick(row: target)
            stage.arranging = .init(frame: frame.id, pick: target)
        } label: { Label(L("Arrange") + "…", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
        .disabled(target == nil)
    }

    @ViewBuilder private func pairItems(_ pair: HalfFramePair) -> some View {
        arrange(.pair(pair))
        Button {
            model.changePair(frame.id) { piece, look in piece.swap(look: &look.params) }
        } label: { Label(L("Swap the Two Frames"), systemImage: "arrow.left.arrow.right") }
        .disabled(!pair.isFilled)
        if case .frame(let side) = row {
            Divider()
            Button { stage.asking = .init(frame: frame.id, pick: row) } label: {
                Label(pair[side] == nil ? L("Add Frame") + "…" : L("Replace Photograph…"), systemImage: "photo.on.rectangle")
            }
            Button(role: .destructive) {
                model.changePair(frame.id) { piece, look in piece.fill(side, with: nil, look: &look.params) }
            } label: { Label(L("Remove Photograph"), systemImage: "minus.circle") }
            .disabled(pair[side] == nil || !pair.mayChange(side) || pair[side.other] == nil)
        }
    }

    @ViewBuilder private func doubleItems(_ double: DoubleExposure) -> some View {
        arrange(.double(double))
        if case .exposure(let position) = row, double[position] != nil {
            Button { model.flipDouble(frame.id, position) } label: {
                Label(L("Flip Horizontally"), systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
            }
            if LayerRules.eyes(double, has: has) {
                Button { model.showAlone(frame.id, LayerRules.eyeTapped(position, alone: session.alone)) } label: {
                    Label(session.alone == position ? L("Show Both Exposures") : L("Show Alone"), systemImage: "eye")
                }
            }
        }
        Button { model.swapDouble(frame.id) } label: {
            Label(L("Swap Top and Bottom"), systemImage: "arrow.up.arrow.down")
        }
        .disabled(!double.isFilled)
        if case .exposure(let position) = row {
            Divider()
            Button { stage.asking = .init(frame: frame.id, pick: row) } label: {
                Label(double[position] == nil ? L("Add Exposure") + "…" : L("Replace Photograph…"), systemImage: "photo.on.rectangle")
            }
            .disabled(double[position] != nil && !double.mayChange(position) && library.frame(double[position]?.frame) != nil)
            Button(role: .destructive) { model.removeDouble(frame.id, position) } label: {
                Label(L("Remove Photograph"), systemImage: "minus.circle")
            }
            .disabled(double[position] == nil || double[position.other] == nil || !double.mayChange(position))
        }
    }
}
