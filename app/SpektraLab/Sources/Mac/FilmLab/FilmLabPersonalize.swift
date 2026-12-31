//  FilmLabPersonalize.swift — FilmLab's 个性化 mode: the film edge, the date back and the watermark, before 导出.
//
//  The owner, 2026-11-25: "把片边和日期后背加到导出前面吧，命名为个性化之类的意思，导出界面只做导出，个性化界面还可以编辑水印".
//  The mode row reads 图库 · 冲洗 · 二级调色 · 个性化 · 导出. 个性化 and 导出 are both the develop page on its Format step —
//  the one place the picture is shown as it leaves the app, with its edge, its date and its watermarks — and which of
//  the two the column is is `FilmLabFinish.page`, so `DevelopStep` and everything that reads it stay as they were.
//
//  The column (`FilmLabPersonalizeColumn`) is three sections, each a name with a switch and, when on, its choices as
//  pictures (the owner, of the old export presets: "用户不会去看这些小方块。视觉上就要对"):
//  - **片边** (`FilmLabEdgeSection`): this photo drawn in each film format, three across, with the filter in both versions;
//    专业版 adds the edge tools. 底片画幅 belongs with 颗粒·光晕 in the grading column (`FilmLabGradeTabs`).
//  - **日期后背**: the faces as cards, the corner, the size and the brightness (`DateStepPanel(flat:)`).
//  - **水印** (`FilmLabMarkSection`): the library's marks as tiles, a mark made from typed text, where it sits, how big.
//  Under them, when the export will take more than this picture, one row puts all three onto the others.
//
//  Every control is an edit of the frame's session, as the panels were in 导出's column before: Undo walks them.

import SwiftUI

/// Which of the two pages on the develop page's Format step is in front: 个性化 or 导出.
@MainActor
@Observable
final class FilmLabFinish {
    static let shared = FilmLabFinish()
    enum Page: String { case personalize, export }
    var page: Page = .export
}

private struct FilmLabColumnStageKey: EnvironmentKey { static let defaultValue = Int.max }
private struct FilmLabSectionOpeningKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    fileprivate var filmLabColumnStage: Int {
        get { self[FilmLabColumnStageKey.self] }
        set { self[FilmLabColumnStageKey.self] = newValue }
    }
    /// A section's body is being admitted a row a frame as it unfolds (`FilmLabSectionOpenStage`).
    fileprivate var filmLabSectionOpening: Bool {
        get { self[FilmLabSectionOpeningKey.self] }
        set { self[FilmLabSectionOpeningKey.self] = newValue }
    }
}

/// Independent of the scroll offset after installation. The placeholder and the actual row
/// use the same proposal, so admitting a row below the fold cannot move the controls below it.
struct FilmLabStagedRow<Content: View>: View {
    let order: Int
    let height: CGFloat
    @ViewBuilder var content: () -> Content
    @Environment(\.filmLabColumnStage) private var stage
    @Environment(\.filmLabSectionOpening) private var opening
    @State private var seen = false

    var body: some View {
        Group {
            // While its section unfolds, a row waits for its own turn even in view: every row of the first screen is
            // "seen" in the unfolding's first frame, which would make them all in the second.
            if (seen && !opening) || order <= stage { FilmLabSwitchTiming.measure("personalize.row.body", content) }
            else { Color.clear.accessibilityHidden(true).allowsHitTesting(false) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.bounds(of: .scrollView)?.intersects(CGRect(origin: .zero, size: proxy.size)) ?? true
        } action: { if $0 && !seen { seen = true } }
    }
}

struct FilmLabColumnMount: ViewModifier {
    static var formatRows: Int { (FilmEdgeFormat.allCases.count + 2) / 3 }
    @Environment(\.filmLabColumnFrozen) private var frozen
    @State private var stage = 0

    func body(content: Content) -> some View {
        content.environment(\.filmLabColumnStage, stage)
            .task(id: frozen) {
                let last = Self.formatRows + 5
                guard !frozen, stage < last else { return }
                let press = FilmLabModeMotion.switchedAt
                do { try await Task.sleep(for: .seconds(FilmLabModeMotion.remainingColumnMotion)) } catch { return }
                while stage < last {
                    await withCheckedContinuation { continuation in AfterFrame.run { continuation.resume() } }
                    guard !Task.isCancelled, press == FilmLabModeMotion.switchedAt else { return }
                    stage += 1
                }
            }
    }
}

/// A section's body as its switch unfolds it: its rows admitted one a frame (`FilmLabStagedRow`), the chosen
/// format's first, instead of all in the turn of the press. The film edge's body is eighteen pictures of this photo
/// and five panels; made whole at the press it held the main thread 110 ms (Release, an M1 Max, the library's write
/// already out of the press: `OpenFrameSession.commit`) before the unfolding and the edge's morph could draw a
/// frame (the owner, 2026-12-26: 「加片边怎么没有丝滑的动画了」). Each row keeps its height from the first frame
/// (`FilmLabStagedRow`'s placeholder), so nothing below it moves; the rows are all in by ~0.1 s, inside the
/// unfolding's 0.3. A body mounted with its column (the page opened with the edge on) follows the column's own
/// staging as before: the lesser of the two.
/// `open` false: only what is of order 0 is made (画幅's one row, `FilmLabRowFold`), until it is true, which starts the
/// rows' turns.
struct FilmLabSectionOpenStage: ViewModifier {
    var open = true
    @Environment(\.filmLabColumnStage) private var outer
    @State private var stage = 0
    /// Mounted open while its column was still being staged (the page opened with the section on): the column's alone.
    @State private var withColumn: Bool?

    func body(content: Content) -> some View {
        let last = FilmLabColumnMount.formatRows + 5
        let column = withColumn ?? (outer < last)
        content
            .environment(\.filmLabColumnStage, !open ? 0 : column ? outer : min(outer, stage))
            .environment(\.filmLabSectionOpening, !open || (!column && stage < last))
            .onAppear { if withColumn == nil { withColumn = open && outer < last } }
            .task(id: open) {
                guard open else { stage = 0; withColumn = false; return }
                guard !(withColumn ?? (outer < last)) else { return }
                while stage < last {
                    await withCheckedContinuation { continuation in AfterFrame.run { continuation.resume() } }
                    guard !Task.isCancelled else { return }
                    stage += 1
                }
            }
    }
}

/// 个性化's column: 片边, 日期后背, 水印, and the row that puts them onto the rest of the batch.
struct FilmLabPersonalizeColumn: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    /// The pictures the export will take (`DevelopWorkspace.exportIDs`).
    let ids: [LibraryFrame.ID]
    /// A pair's or a double's own panel, drawn first (专业版): their film edge and date are theirs.
    var piece: AnyView? = nil
    private let edit, shownEdit: FrameEdit
    private let shownMarks: [WatermarkPlacement]
    private let pickedMark: WatermarkPlacement?
    private let single, takesWatermarks: Bool

    init(session: OpenFrameSession, frame: LibraryFrame, ids: [LibraryFrame.ID], piece: AnyView? = nil) {
        self.session = session; self.frame = frame; self.ids = ids; self.piece = piece
        edit = session.edit; shownEdit = session.shownEdit
        shownMarks = session.shownMarks; pickedMark = session.pickedMark
        single = frame.pair == nil && session.pair == nil
        takesWatermarks = session.takesWatermarks
    }

    @State private var checkScrollRoom: CGFloat = 0
    @State private var watermarkTyping = false
    @KeptSetting("filmlab.personalize.edge.more") private var edgeMore = false
    @KeptSetting("filmlab.personalize.edge.allFormats") private var edgeAll = false

    private var foldStates: [Bool] {
        let e = edit
        return [(e.appliesFilm || frame.allowsEdgeOnly) && e.filmEdge.active,
                e.appliesFilm && e.dateBack.active && !FilmEdgeOptions.printsNothing(e.dateBack, e.filmEdge),
                e.watermarks.contains { $0.on } || watermarkTyping,
                !FeatureFlags.simpleWindow && edgeMore, edgeAll]
    }

    private var checkScrollTarget: String? {
        if FilmLabPersonalizeCheck.datePosition {
            let back = session.edit.dateBack, edge = session.edit.filmEdge
            return FilmEdgeOptions.corner(back, edge) && back.prints(back.style, filmEdge: edge) ? "date-position" : "date-back"
        }
        return FilmLabPersonalizeCheck.scrollTarget
    }

    var body: some View {
        GeometryReader { room in
            FilmLabSwitchTiming.measure("personalize.body") {
                column(width: max(280, (room.size.width / 2).rounded() * 2))
            }
        }
        .modifier(FilmLabColumnMount())
    }

    private func column(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        if let piece { FilmLabLiveControls { piece } }
                        if single {
                            if FeatureFlags.filmEdge { FilmLabEdgeSection(session: session, frame: frame, width: width, edit: edit).equatable() }
                            if FeatureFlags.dateBack { FilmLabDateSection(session: session, frame: frame, width: width, edit: edit,
                                previewVisible: edit.dateBack.active || FilmLabPersonalizeCheck.expands("date-back")).equatable() }
                        }
                        if takesWatermarks { FilmLabMarkSection(session: session, frame: frame, width: width,
                                edit: edit, shownEdit: shownEdit, shownMarks: shownMarks,
                                pickedMark: pickedMark, typingInput: watermarkTyping, typing: $watermarkTyping).equatable() }
                    }
                    .filmLabFoldAnimation(value: foldStates)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(.bottom, checkScrollTarget == nil ? 12 : max(12, checkScrollRoom))
                }
                .scrollIndicators(.hidden)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { if checkScrollTarget != nil { checkScrollRoom = $0 } }
                .task(id: frame.id) {
                    FilmLabPersonalizeCheck.walkTrace("scroll task start target=\(checkScrollTarget ?? "none")")
                    defer { FilmLabPersonalizeCheck.walkTrace("scroll task end cancelled=\(Task.isCancelled)") }
                    await FilmLabPersonalizeCheck.applyDate(session, frame: frame)
                    guard let target = checkScrollTarget,
                          await FilmLabPersonalizeCheck.settle(session, frameID: frame.id) else { return }
                    // Edge edits can change the heights above the requested section; let that layout finish too.
                    guard await FilmLabPersonalizeCheck.settle(session, frameID: frame.id),
                          FilmLabPersonalizeCheck.consume(.scroll) else { return }
                    scroll.scrollTo(target, anchor: .top)
                    FilmLabPersonalizeCheck.walkTrace("scroll applied target=\(target)")
                }
            }
            FilmLabPersonalizeBatchRow(session: session, frame: frame, ids: ids, edit: edit)
        }
        .accessibilityIdentifier("filmlab.personalize")
        .environment(\.filmLabIndependentSegments, true)
        .onAppear { FilmLabPersonalizeCheck.columnAppeared() }
    }
}

/// A section of 个性化: its glyph, its name, what it is set to, and its switch; its choices under it while on.
struct FilmLabPersonalizeSection<Content: View>: View {
    let title: String
    let symbol: String
    /// What it is set to, under the name ("135 · 整条"); nil while off.
    var value: String? = nil
    var offValue: String? = nil
    @Binding var isOn: Bool
    var enabled = true
    let id: String
    @ViewBuilder var content: () -> Content
    @Environment(\.filmLabColumnOuter) private var columnOuter
    @Environment(\.filmLabColumnRising) private var columnRising

    var body: some View {
        // The perf tour flips the switch by its own binding (`FilmLabPerfTour`'s `menu:sw:`).
        if FilmLabPerfTour.enabled { FilmLabTourHooks.switches[id] = $isOn }
        return VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(Theme.Font.ui(14, .medium))
                    .foregroundStyle(isOn ? Theme.accent : Theme.secondaryText)
                    .frame(width: 32, height: 32)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.Font.ui(15, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    Text(isOn ? (value ?? L("On")) : (offValue ?? L("Off")))
                        .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 8)
                SpkToggle(isOn: $isOn, size: .regular)
                    .scaleEffect(0.8, anchor: .trailing)
                    .rowEnabled(enabled)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("filmlab.personalize." + id)
            }
            .padding(.horizontal, 16)
            .frame(height: 60)
            // The title line has one thing to do — its switch — and does it wherever it is clicked (`View.switchRow`,
            // 2026-12-26: only the switch took a click on a 60 pt line). Nothing where the switch itself is stood down
            // (a camera that prints no date).
            .switchRow($isOn, enabled: enabled)
            FilmLabFoldBody(open: isOn || FilmLabPersonalizeCheck.expands(id)) {
                Group {
                    // The embedded WatermarkPage reads the live preview and session directly.
                    // The enclosing mark editor still owns typing, selection and its sheets while parked.
                    if id == "watermark" { FilmLabLiveControls(content: content) }
                    else { content() }
                }
                    .modifier(FilmLabSectionOpenStage())
                    .padding(.bottom, 14)
                    .onAppear { FilmLabPersonalizeCheck.walkTrace("fold body appear id=\(id) open=\(isOn || FilmLabPersonalizeCheck.expands(id))") }
                    .onDisappear { FilmLabPersonalizeCheck.walkTrace("fold body disappear id=\(id) open=\(isOn || FilmLabPersonalizeCheck.expands(id))") }
            }
            Rectangle().fill(Theme.rule).frame(height: 1)
        }
        .filmLabFoldAnimation(value: isOn || FilmLabPersonalizeCheck.expands(id))
        .filmLabFoldCheck("personalize", section: id, enabled: id == "film-edge" && enabled,
                          open: isOn) { isOn.toggle() }
        .accessibilityElement(children: .contain)
        .filmLabColumnCard()
        .id(id)
        .onAppear { FilmLabPersonalizeCheck.walkTrace("section appear id=\(id) outer=\(columnOuter) rising=\(columnRising)") }
        .onDisappear { FilmLabPersonalizeCheck.walkTrace("section disappear id=\(id) outer=\(columnOuter) rising=\(columnRising)") }
        .onChange(of: isOn || FilmLabPersonalizeCheck.expands(id)) { _, next in
            FilmLabPersonalizeCheck.walkTrace("section fold target id=\(id) open=\(next)")
        }
        .task(id: id) {
            await FilmLabPersonalizeCheck.runToggle(id: id, selection: $isOn, enabled: enabled)
        }
    }
}

/// A small heading over a group of choices inside a section.
struct FilmLabPersonalizeLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Theme.Font.ui(11.5, .semibold)).foregroundStyle(Theme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 日期后背

/// 日期后背: the switch, then the faces as cards, the corner, the size and the brightness.
struct FilmLabDateSection: View, Equatable {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let width: CGFloat
    let edit: FrameEdit
    let previewVisible: Bool
    @Environment(\.filmLabColumnFrozen) private var frozen

    nonisolated static func == (a: Self, b: Self) -> Bool {
        guard a.session === b.session, a.frame == b.frame, a.width == b.width,
              a.edit.dateBack == b.edit.dateBack, a.edit.appliesFilm == b.edit.appliesFilm,
              a.edit.filmEdge.effective == b.edit.filmEdge.effective,
              a.edit.filmEdge.format == b.edit.filmEdge.format,
              a.previewVisible == b.previewVisible else { return false }
        // A closed date section needs camera capability, not scan/holes/mode. An open
        // position preview must still follow a real change in its film canvas.
        return !a.previewVisible
            || FilmLabPersonalizeFilmInputs(a.edit, previewOnly: true) == FilmLabPersonalizeFilmInputs(b.edit, previewOnly: true)
    }

    private var edge: FilmEdgeSettings { edit.filmEdge }
    private var back: DateBackSettings { edit.dateBack }
    private var appliesFilm: Bool { edit.appliesFilm }
    private var printsNothing: Bool { FilmEdgeOptions.printsNothing(back, edge) }

    var body: some View {
        FilmLabPersonalizeSection(title: L("Date Back"), symbol: "calendar",
                                  value: back.style.label,
                                  offValue: printsNothing ? L("This camera prints no date") : nil,
                                  isOn: Binding(get: {
                                      let value = frozen ? edit : session.edit
                                      return value.appliesFilm && value.dateBack.active && !FilmEdgeOptions.printsNothing(value.dateBack, value.filmEdge)
                                  }, set: { setDate($0) }),
                                  enabled: appliesFilm && !printsNothing, id: "date-back") {
            DateStepPanel(frame: frame, draft: FilmLabEdgeDraft.dateBinding(session, snapshot: edit), control: .constant(.corner), width: width,
                          editing: { down in if down { session.began(.shoot) } else { session.ended() } }, changed: {},
                          pick: pickFace, flat: true, liveDraft: FilmLabEdgeDraft.binding(session))
        }
    }

    /// The date's switch (as `FilmEdgeColumn`'s): switched on with a face this camera cannot print, it takes one it can.
    private func setDate(_ on: Bool) {
        guard on != session.edit.dateBack.active else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            session.change { e in
                e.dateBack.active = on
                if on, !e.dateBack.prints(e.dateBack.style, filmEdge: e.filmEdge),
                   let face = DateBackFace.offered.first(where: { e.dateBack.prints($0, filmEdge: e.filmEdge) }) {
                    e.dateBack.style = face
                }
            }
        }
    }

    private func pickFace(_ face: DateBackFace) {
        let live = session.edit
        guard FilmEdgeOptions.face(face, live.dateBack, live.filmEdge) else { return }
        var b = live.dateBack
        b.tap(face)
        guard b != live.dateBack else { return }
        session.change { $0.dateBack = b }
    }
}

/// The film edge panels' `draft`, as the frame itself: what they set is one film-side edit through the session — the
/// film edge, the date and the advance's seed, nothing else (`FilmEdgeColumn.draft`).
@MainActor
enum FilmLabEdgeDraft {
    /// A value getter keeps the date panel out of Observation's whole-session edit dependency.
    /// Its setter merges ONLY the date into the live edit: an equal date section may have skipped
    /// an unrelated watermark change, and must never write that older snapshot back.
    static func dateBinding(_ session: OpenFrameSession, snapshot: FrameEdit) -> Binding<FrameEdit> {
        Binding(get: { snapshot }, set: { new in
            // A ruler's long-lived task may carry an older snapshot. Merge changed fields
            // into today's date rather than replacing other date controls with that snapshot.
            var date = session.edit.dateBack
            func merge<T: Equatable>(_ path: WritableKeyPath<DateBackSettings, T>) {
                if new.dateBack[keyPath: path] != snapshot.dateBack[keyPath: path] {
                    date[keyPath: path] = new.dateBack[keyPath: path]
                }
            }
            merge(\.active); merge(\.style); merge(\.order); merge(\.placement); merge(\.corner)
            merge(\.insetXMM); merge(\.insetYMM); merge(\.size); merge(\.brightnessEV)
            merge(\.customText); merge(\.alsoData); merge(\.brightness)
            guard date != session.edit.dateBack else { return }
            session.change { $0.dateBack = date }
        })
    }

    static func binding(_ session: OpenFrameSession) -> Binding<FrameEdit> {
        Binding(get: { session.edit }, set: { new in
            let (e, d, seed) = (new.filmEdge, new.dateBack, new.frameSeed)
            guard e != session.edit.filmEdge || d != session.edit.dateBack || seed != session.edit.frameSeed else { return }
            session.change { $0.filmEdge = e; $0.dateBack = d; $0.frameSeed = seed }
        })
    }
}

// MARK: - onto the rest of the batch

/// At the column's foot while the export will take more than this picture: this picture's film edge, date back and
/// watermarks onto the others, in one go (each is a picture's own setting, so without it a batch exports each with its
/// own). Pasted as a paste is: one step of history on each picture.
struct FilmLabPersonalizeBatchRow: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let ids: [LibraryFrame.ID]
    let edit: FrameEdit
    @Environment(AppServices.self) private var model
    @State private var done = false

    var body: some View {
        let others = ids.filter { $0 != frame.id }
        if !others.isEmpty {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Use these on all \(ids.count) pictures"))
                        .font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.85)
                    Text(done ? L("Done. Each picture has its own Undo.") : L("Otherwise each picture keeps its own."))
                        .font(Theme.Font.note).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 8)
                Button(done ? L("Applied") : L("Apply")) {
                    done = Self.putOnOthers(session.edit, from: frame, ids: ids, model: model)
                }
                    .buttonStyle(FilmLabPanelButtonStyle(primary: !done))
                    .disabled(done || MacLibraryBrowser.shared.allSelectionPending)
                    .accessibilityIdentifier("filmlab.personalize.to-all")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(Theme.chrome)
            .overlay(alignment: .top) { Rectangle().fill(Theme.rule).frame(height: 1) }
            // Changed again after applying: offered again.
            .onChange(of: edit.filmEdge) { _, _ in done = false }
            .onChange(of: edit.dateBack) { _, _ in done = false }
            .onChange(of: edit.watermarks) { _, _ in done = false }
            .onChange(of: ids) { _, _ in done = false }
        }
    }

    /// Each recipient's film switch and personalization settings travel in the same undoable paste.
    @MainActor
    static func putOnOthers(_ edit: FrameEdit, from frame: LibraryFrame, ids: [LibraryFrame.ID], model: AppServices) -> Bool {
        var groups: Set<ClipboardGroup> = [.filmEdgeAndDateBack]
        if ClipboardGroup.offered.contains(.watermark) { groups.insert(.watermark) }
        let clip = SettingsClip(groups: groups, settings: edit, sourceName: frame.fileName,
                                sourceAspect: SettingsClip.shownAspect(frame.originalSize, quarterTurns: edit.geometry.quarterTurns))
        let store = MacLibraryUI.store(model)
        let wanted = Set(ids.filter { $0 != frame.id })
        let rows = store.images.filter { $0.develop.map { wanted.contains($0.frameID) } ?? false }
        guard !rows.isEmpty, !MacLibraryBrowser.shared.allSelectionPending else { return false }
        let order = Self.counting(edit, ids: ids, from: frame.id)
        if let order {
            for row in rows {
                guard let id = row.develop?.frameID, let step = order[id] else { continue }
                var one = clip
                // The recipient keeps its stock; count positions its own edge can print.
                let stock = model.library.frame(id)?.edit.params.filmStock ?? edit.params.filmStock
                one.settings.filmEdge = edit.filmEdge.roll(stockID: stock).counted(edit.filmEdge, by: step)
                MacLibraryActions.shared.pasteSettings(onto: [row], store: store, model: model, clip: one)
            }
        } else {
            MacLibraryActions.shared.pasteSettings(onto: rows, store: store, model: model, clip: clip)
        }
        return true
    }

    /// Each picture's place against this one in the batch's order, when this one's edge carries a chosen number;
    /// nil when every picture gets the same (自动, or a format without numbers).
    static func counting(_ edit: FrameEdit, ids: [LibraryFrame.ID], from here: LibraryFrame.ID) -> [LibraryFrame.ID: Int]? {
        guard edit.filmEdge.active, edit.filmEdge.frameNumber > 0, edit.filmEdge.format.rollFrames != nil,
              let at = ids.firstIndex(of: here) else { return nil }
        var order: [LibraryFrame.ID: Int] = [:]
        for (i, id) in ids.enumerated() where id != here && order[id] == nil { order[id] = i - at }
        return order
    }
}

extension SettingsClip {
    /// Closed frames have no page commit to resolve a paste. Keep bulk history and preview scheduling.
    @MainActor func pasteOntoLibrary(_ ids: Set<LibraryFrame.ID>, model: AppServices) -> [LibraryFrame.ID] {
        guard edgeOnly else { return model.pasteOntoLibrary(self, onto: ids) }
        let batches = Dictionary(grouping: ids) { model.library.frame($0)?.allowsEdgeOnly == true }
        return batches.flatMap { eligible, ids in
            model.pasteOntoLibrary(forRecipient(allowsEdgeOnly: eligible), onto: Set(ids))
        }
    }
}

// controls6/h part 2: the film inputs read by the two sections, separate from watermarks,
// Layer 2 and render-completion bookkeeping. The action closures still edit the live session.
struct FilmLabPersonalizeFilmInputs: Equatable {
    let edge: FilmEdgeSettings
    let photo: Geometry
    let stock: String
    let frameSeed: Int
    let appliesFilm: Bool

    init(_ edit: FrameEdit, previewOnly: Bool = false) {
        var visible = edit.filmEdge
        if previewOnly {
            // Equality keys only: these engine finish controls do not enter FilmPainter.
            // Never normalise the live edit or the geometry handed to the painter.
            visible.fog = 0; visible.leaks = 0; visible.edgeBrightness = 1; visible.orientation = nil
            if visible.view != .strip { visible.scan = .clean }
        }
        edge = visible; photo = edit.geometry; stock = edit.params.filmStock
        frameSeed = edit.frameSeed; appliesFilm = edit.appliesFilm
    }
}
