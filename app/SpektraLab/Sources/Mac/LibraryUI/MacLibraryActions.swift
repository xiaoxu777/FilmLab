//  MacLibraryActions.swift — the two library actions both Mac pages offer, in one place (the owner,
//  2026-10-26: the develop page's browser must offer Remove and 组成半格组 as the library's grid does).
//
//  The develop page draws the library's own browser, so its context menu is the library's. Two of its
//  items are acts on the app's library rather than on the page, and they ask questions: Remove's
//  confirmation and a pair's second frame. Their wording and their flows live here once; each page shows the
//  same two presentations (`macLibraryDialogs`), and both pages reach the same object.
//
//  Mac only: the window's library keeps its own (`LibraryScreen`).

import SwiftUI

@MainActor @Observable
final class MacLibraryActions {
    /// FilmLab (the owner, 2026-11-23: "应该支持 cmd 复制所有参数，同步到所有图像或者单独图像"): a paste asked for from a
    /// menu, done by the window (`MainWindowLayout`), which knows the chosen and the shown pictures. `.all` asks first.
    enum PasteRequest: Equatable { case selected, all }
    var pasteRequest: PasteRequest?
    static let shared = MacLibraryActions()

    /// Why something was refused: a pair that cannot be made, a picture that cannot be opened.
    var refusal: String?
    /// The refusal's title, where it is not "This picture cannot be opened" (a paste's); cleared with it.
    var refusalTitle: String?
    /// The frames Remove is about to take, and whether it is asking yet.
    private(set) var removing: Set<LibraryFrame.ID> = []
    var confirmingRemoval = false
    /// A pair just made: its frame, until its row lands in the library and is chosen there.
    var landing: LibraryFrame.ID?
    /// A double exposure's second exposure is being asked for, over the library (`SecondExposurePicker`).
    struct SecondExposure: Identifiable, Equatable {
        var first: LibraryFrame.ID
        var id: LibraryFrame.ID { first }
    }
    var secondExposure: SecondExposure?

    /// Remove, asked first.
    func ask(_ ids: Set<LibraryFrame.ID>) {
        guard !ids.isEmpty else { return }
        removing = ids
        confirmingRemoval = true
    }

    func remove(_ model: AppServices, _ library: FrameCatalog) {
        if !leaving.isEmpty, let store = leavingStore as? CatalogSourcesStore {
            performRemoval(store: store, confirmedVersions: versionRemovalCount > 0)
            return
        }
        model.remove(removing)
        removing = []
        if library.isEmpty { library.endSelecting() }
        trash(leaving, store: leavingStore)
        leaving = []
        sayKept()
    }

    /// Remove chosen cells: a subset permanently removes those versions and always asks, even without frames.
    /// Only a complete photograph goes to its source's 回收站, retaining the ordinary edited-photo question.
    private(set) var leaving: [MacImage.ID] = []
    private var leavingStore: (any MacLibraryData)?
    private var leavingCells: [MacImage] = []
    private(set) var versionRemovalCount = 0
    private var removalAlsoTrashes = false
    private(set) var removalBusy = false
    @ObservationIgnored private(set) var removalTask: Task<Void, Never>?
    func removeFromSpektraLab(_ images: [MacImage], frames: Set<LibraryFrame.ID>, store: any MacLibraryData) {
        guard !images.isEmpty, !removalBusy, !confirmingRemoval else { return }
        if let why = Self.removeRefusal(images, frames: frames, store: store) {
            refusalTitle = L("Remove from SpektraLab"); refusal = why
            return
        }
        // Capture One's own pictures stay where Capture One has them (2026-11-16): what SpektraLab has of them (a
        // frame) goes, and then it says why they are still listed, rather than doing nothing without a word.
        let held = Self.captureOnes(images, store: store)
        kept = held.isEmpty ? nil : (held.count, Self.keptWords(held, store: store))
        versionRemovalCount = 0; removalAlsoTrashes = false
        for group in Dictionary(grouping: images, by: { $0.id.source.uuidString + "/" + $0.id.image }).values {
            guard let first = group.first, !held.contains(where: { $0.id == first.id }) else { continue }
            let count = Set(group.map(\.id)).count
            if count < first.variantCount { versionRemovalCount += count } else { removalAlsoTrashes = true }
        }
        leaving = images.map(\.id)
        leavingStore = store
        leavingCells = images
        removing = frames
        if !frames.isEmpty || versionRemovalCount > 0 { confirmingRemoval = true }
        else if let store = store as? CatalogSourcesStore { performRemoval(store: store, confirmedVersions: false) }
        else { trash(leaving, store: store); sayKept(); cancelRemoval() }
    }

    func removalTitle(library: FrameCatalog) -> String {
        versionRemovalCount > 0 ? (versionRemovalCount == 1 ? L("Remove this version?") : L("Remove these versions?"))
            : RemovalWords.title(removing, library: library)
    }
    func removalMessage(library: FrameCatalog) -> String {
        guard versionRemovalCount > 0 else { return RemovalWords.message(removing, library: library) }
        return removalAlsoTrashes
            ? L("Other versions stay. Photos with every version selected go to the library trash. This step cannot be undone.")
            : L("The photo and other versions stay. This step cannot be undone.")
    }
    private func performRemoval(store: CatalogSourcesStore, confirmedVersions: Bool) {
        guard !removalBusy else { return }
        let cells = leavingCells
        let confirmedFrames = !removing.isEmpty || confirmedVersions
        leaving = []; leavingCells = []; leavingStore = nil; removing = []
        versionRemovalCount = 0; removalAlsoTrashes = false; confirmingRemoval = false
        removalBusy = true
        removalTask = Task {
            defer {
                removalBusy = false
                if refusal == nil { sayKept() } else { kept = nil }
            }
            do { try await store.removeLibraryCells(cells, confirmedVersions: confirmedVersions, confirmedFrames: confirmedFrames) }
            catch { refusalTitle = L("Remove from SpektraLab"); refusal = error.localizedDescription }
        }
    }

    /// Why Remove from SpektraLab has nothing to do for `images`, or nil (2026-11-16): every one is Capture One's
    /// own (`MacSource.isCaptureOnes`) and none has a frame of SpektraLab's. The picture's menu greys the item with
    /// this under it, as it greys Capture One's read-only edits (Delete Variant's).
    static func removeRefusal(_ images: [MacImage], frames: Set<LibraryFrame.ID>, store: any MacLibraryData) -> String? {
        if let model = (store as? CatalogSourcesStore)?.model, model.exporter.isExporting,
           model.exporter.batch?.items.contains(where: { frames.contains($0.id) }) == true {
            return L("This version is being exported. Remove it after export finishes.")
        }
        guard !images.isEmpty, frames.isEmpty else { return nil }
        let held = captureOnes(images, store: store)
        return held.count == images.count ? keptWords(held, store: store) : nil
    }

    /// The chosen pictures Capture One holds: SpektraLab cannot take them out of its catalog or session.
    static func captureOnes(_ images: [MacImage], store: any MacLibraryData) -> [MacImage] {
        images.filter { i in store.sources.first { $0.id == i.id.source }?.isCaptureOnes(i) == true }
    }

    /// Why they stay, and the way that works: in Capture One; for a catalog, its copy into SpektraLab.
    private static func keptWords(_ held: [MacImage], store: any MacLibraryData) -> String {
        let session = held.contains { i in store.sources.first { $0.id == i.id.source }?.kind == .captureOneSession }
        return session
            ? L("SpektraLab never changes a Capture One session, so its pictures stay. Remove them in Capture One.")
            : L("SpektraLab never changes a Capture One catalog, so its pictures stay. Remove them in Capture One, or use Copy to SpektraLab Catalog… to manage them in SpektraLab.")
    }

    /// Capture One's pictures among the last removal, and why they stay: said once the removal is done.
    @ObservationIgnored private var kept: (count: Int, words: String)?
    private func sayKept() {
        guard let kept else { return }
        self.kept = nil
        refusalTitle = kept.count == 1 ? L("This picture stays in Capture One") : L("\(kept.count) pictures stay in Capture One")
        refusal = kept.words
    }

    func cancelRemoval() {
        leaving = []; leavingCells = []; leavingStore = nil; removing = []; kept = nil
        versionRemovalCount = 0; removalAlsoTrashes = false; confirmingRemoval = false
    }

    private func trash(_ ids: [MacImage.ID], store: (any MacLibraryData)?) {
        guard let store, !ids.isEmpty else { return }
        Task {
            do { try await store.setTrashed(true, for: ids) } catch { refusal = error.localizedDescription }
        }
    }

    /// 放回: out of 回收站, as it was.
    func putBack(_ images: [MacImage], store: any MacLibraryData) {
        Task {
            do { try await store.setTrashed(false, for: images.map(\.id)) } catch { refusal = error.localizedDescription }
        }
    }

    /// 移到废纸篓, from 回收站 only, asked first: the files go to the system's Trash.
    private(set) var discarding: [MacImage.ID] = []
    private var discardingStore: (any MacLibraryData)?
    var confirmingDiscard = false
    func askDiscard(_ images: [MacImage], store: any MacLibraryData) {
        guard !images.isEmpty else { return }
        discarding = images.map(\.id)
        discardingStore = store
        confirmingDiscard = true
    }

    func discard() {
        let ids = discarding, store = discardingStore
        discarding = []
        guard let store else { return }
        Task {
            do { try await store.moveToSystemTrash(ids) } catch { refusal = error.localizedDescription }
        }
    }

    /// The words are the dialogs' (`RemovalWords`, through the environment's library).

    /// 组成半格组 Make Half-Frame Pair, from a picture's menu (`MacLibraryPage.makePair` until
    /// 2026-10-26): the frames of the chosen pictures (made for those without, as Develop makes them),
    /// then `AppServices.makePair`. Two fill the holes in the library's order
    /// and the pair lands as a row beside them, chosen (`landing`); one asks for the second
    /// (`PairWay.ask`, the window library's *Pair With*), which then opens the pair's darkroom as it does there.
    func makePair(_ images: [MacImage], store: any MacLibraryData, model: AppServices) {
        guard (1...2).contains(images.count), !images.contains(where: { $0.kind == .pair }) else { return }
        guard !images.contains(where: { FilmLabJPEG.barred($0.fileName) }) else { refusal = L("A JPEG can't be combined"); return }
        Task {
            do {
                let (frames, _) = try await store.frames(for: images.map(\.id), focus: images[0].id)
                let ids = images.compactMap { frames[$0.id] }
                guard let first = ids.first, !ids.contains(where: { model.library.frame($0)?.isComposite != false }) else { return }
                if ids.count > 1 {
                    guard let pair = model.makePair(ids[0], ids[1]) else {
                        refusal = L("This half-frame pair could not be made.")
                        return
                    }
                    // The first picked is the left frame (R6): `makePair` lays two by the library's order.
                    if model.library.frame(pair)?.pair?.left?.frame != ids[0], ids[0] != ids[1] {
                        model.changePair(pair) { piece, look in piece.swap(look: &look.params) }
                    }
                    landing = pair
                } else {
                    PairWay.ask(for: first, on: model.router)
                }
            } catch {
                refusal = error.localizedDescription
            }
        }
    }

    /// **合成 › 多重曝光** (PRD-D §3.6, LAYERS-SPEC §6.1): the chosen pictures' frames, then `AppServices.makeDouble`.
    /// `images` come **in the order they were picked** (`MacLibraryBrowser.picked`, R6): two make the double at
    /// once, the first picked its bottom, and it lands as a row, chosen; one asks for the second exposure
    /// (`secondExposure`, `SecondExposurePicker`), the double then beginning with it.
    func makeDouble(_ images: [MacImage], store: any MacLibraryData, model: AppServices) {
        guard (1...2).contains(images.count), !images.contains(where: { $0.kind == .pair }) else { return }
        guard !images.contains(where: { FilmLabJPEG.barred($0.fileName) }) else { refusal = L("A JPEG can't be combined"); return }
        Task {
            do {
                let (frames, _) = try await store.frames(for: images.map(\.id), focus: images[0].id)
                let ids = images.compactMap { frames[$0.id] }
                guard let first = ids.first, !ids.contains(where: { model.library.frame($0)?.isComposite != false }) else { return }
                if ids.count > 1 {
                    guard let double = model.makeDouble(ids[0], ids[1], keepsOrder: true) else {
                        refusal = L("This double exposure could not be made.")
                        return
                    }
                    await land(double, store: store)
                } else {
                    secondExposure = SecondExposure(first: first)
                }
            } catch {
                refusal = error.localizedDescription
            }
        }
    }

    /// The second exposure was chosen for a double that begins with `first`: made, and landed.
    func makeDouble(from first: LibraryFrame.ID, with second: LibraryFrame.ID, model: AppServices) {
        secondExposure = nil
        guard let double = model.makeDouble(first, second, beginsWithFirst: true) else {
            refusal = L("This double exposure could not be made.")
            return
        }
        Task { await land(double, store: MacLibraryUI.store(model)) }
    }

    /// A double just made is chosen where its row is. Its row is the helper's, in the catalog (`placeDouble`):
    /// a collection that does not hold it — an import's session, a filter — never shows it, and a piece made
    /// and nowhere to be seen reads as nothing having happened. Waited for a moment; then All Images.
    private func land(_ double: LibraryFrame.ID, store: any MacLibraryData) async {
        landing = double
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(250))
            if landing == nil { return }
            if store.images.contains(where: { $0.develop?.frameID == double }) { return }
        }
        if store.selectedCollectionID != store.tree.defaultSelection { await store.select(collection: store.tree.defaultSelection) }
    }

    /// The library a pair's frames are judged by (`model.library`, the app's one store).
    private func isPair(_ id: LibraryFrame.ID, _ model: AppServices) -> Bool? {
        model.library.frame(id)?.isPair
    }

    // MARK: Copy and Paste Settings (the owner, 2026-11-05)

    /// A one-line reminder over the picture for a few seconds (个性化: a new camera moved the light leak, the owner,
    /// 2026-12-20). It takes the toast's place rather than stacking under it, and never the place of a paste still
    /// being made, whose line stays until it lands.
    func remind(_ said: String) {
        guard pasteProgress == nil, makingCount == 0 else { return }
        say(Notice(said: said, reminder: true), for: .seconds(6))
    }

    /// ⌘C: the frame's settings into the clipboard with the groups last ticked on the Copy Settings sheet
    /// (`ClipboardGroup.remembered`), and no sheet. Capture One's ⇧⌘C copies at once too, with the groups
    /// its Adjustments Clipboard tool has ticked; here the ticks are changed on the sheet, which ⇧⌘C and
    /// the menus' Copy Settings open.
    func copySettings(of frameID: LibraryFrame.ID, model: AppServices) {
        model.copySettings(of: frameID, groups: ClipboardGroup.remembered())
    }

    /// What the last paste onto pictures that are not open says, for a while: in the sidebar's activity
    /// line (图库) and in the info strip under the picture while several are chosen (all three modes).
    /// Their tiles keep their old develop until each is opened or exported (the Mac's rule, below), so
    /// without it a paste of Light alone onto nine frames changes nothing on screen (the review, 2026-11-05).
    private(set) var notice: Notice?
    private(set) var pasteProgress: FilmLabPasteBatch?
    /// A notice: what was done, and what to expect of it, which a narrow strip leaves off whole.
    struct Notice: Equatable {
        var said: String
        var more: String?
        var pasteBatch: UUID? = nil
        /// A reminder of what an act did that is easy to miss (`remind`), not a report of work done: its own mark.
        var reminder = false
        var line: String { more.map { said + " " + $0 } ?? said }
    }
    private var noticeShown: Task<Void, Never>?
    /// A paste that is making frames, until it has pasted onto them. Another paste waits behind it for the
    /// pictures that still have no frame (`pasteSettings`).
    private var making: Task<Void, Never>?
    @ObservationIgnored private var pasteTasks: [UUID: Task<Void, Never>] = [:]
    /// How many pictures the pastes in flight are making frames for (the notice's "Pasting…" line).
    private var makingCount = 0

    /// Paste Settings onto every one of `images` (the owner, 2026-11-05: "if multiple images is selected,
    /// pasting would mean pasting the copied setting to all selected images"), from a cell's menu or ⌘V,
    /// in 图库, 冲洗 and 编辑 alike. The clip is the one held at the press, whenever the paste lands.
    ///
    /// - Pictures that have a frame are pasted in small main-actor slices, after the progress card appears.
    /// - A picture SpektraLab has never opened has no frame to hold an edit: one is made for it, as
    ///   Develop and Export make theirs (`MacLibraryData.frames(for:focus:)`, one arrival, nothing
    ///   queued), `CatalogSourcesStore.carryLimit` at a time — a carry's limit, so ⌘A ⌘V over a catalog of
    ///   800 never-opened pictures pastes onto all 800 (the review, 2026-11-05: it pasted onto none, and
    ///   said Develop's "Choose 500 pictures…"). Each batch is pasted onto as its frames arrive.
    /// - One paste makes frames at a time: a second one (⌘V again while 200 RAWs are probed, the menu and
    ///   then the key) waits for the first and finds the frames it made, so no file gets two frames.
    /// - An offline picture without a frame is left out, and one that cannot be read; each said so.
    /// - A frame whose develop page is open is pasted through its session, so the page moves with it and
    ///   one Undo takes it back (the bar's Paste); every other is pasted in the library, which saves it.
    /// - Each frame pasted onto outside a page has its preview developed again (the owner, 2026-11-05:
    ///   a tile that kept the old picture until it was opened "would make user wonder what is actually
    ///   happening"). A paste is a person's act on those frames, `DevelopCause.asked` — the 2026-10-24
    ///   rule is against develops nobody asked for (an import, a launch, a sweep), not against this.
    ///   One `importDevelop` at the preview tier each, in the order pasted, priority 5: behind the
    ///   page's edits, Edit's render, an export and the cards; one at a time, each yielding to a page
    ///   edit (`RenderQueue`). Opening one cancels its own (`OpenFrameSession.open`); a second paste
    ///   replaces the queued ones; Stop on the activity line takes them out (`stopPreviews`).
    func pasteSettings(onto images: [MacImage], store: any MacLibraryData, model: AppServices, clip held: SettingsClip? = nil) {
        guard let clip = held ?? model.library.clipboard else { return }
        if MacLibraryBrowser.shared.allSelectionPending {
            let generation = stops
            let source = store.selectedSourceID, collection = store.selectedCollectionID, query = store.query
            let filters = FilmLabRollFilterState.shared
            let filter = filters.current, label = filters.label, hides = filters.hideRejected
            Task {
                guard await MacLibraryBrowser.shared.selectionLanded() else { return }
                guard generation == self.stops, !Task.isCancelled,
                      source == store.selectedSourceID, collection == store.selectedCollectionID, query == store.query,
                      filters.current == filter, filters.label == label, filters.hideRejected == hides else { return }
                let rows = store.images.filter { MacLibraryBrowser.shared.selection.contains($0.id) }
                self.pasteSettings(onto: rows, store: store, model: model, clip: clip)
            }
            return
        }
        guard !images.isEmpty else { return }
        if let line = clip.missingMaterialsLine {
            refusalTitle = L("Settings cannot be pasted")
            refusal = line
            return
        }
        var known: [LibraryFrame.ID] = []
        var frameless: [MacImage] = []
        for image in images {
            if let id = image.develop?.frameID, model.library.frame(id) != nil { known.append(id) } else { frameless.append(image) }
        }
        let generation = stops, before = making
        makingCount += images.count
        let progress = images.count > 1 ? FilmLabPasteBatch(total: images.count) : nil
        if progress == nil, pasteProgress?.showingDone == true { pasteProgress = nil }
        if let progress {
            pasteProgress = progress
            MacPerfProbe.shared?.pasteProgressEvent("pasteBatchStarted", batch: progress)
        }
        say(Notice(said: L("Pasting settings onto \(makingCount) pictures…"), pasteBatch: pasteProgress?.id), for: nil)
        let ticket = UUID()
        making = Task { [weak self] in
            guard let self else { return }
            var landed: Pasted?
            defer {
                makingCount -= images.count
                pasteTasks[ticket] = nil
                if generation == stops, !Task.isCancelled, let landed { tell(landed) }
                finishPasteProgress()
            }
            await before?.value
            guard generation == stops, !Task.isCancelled else { return }
            // Let the progress card commit before bulk mutation; keep subsequent slices below a frame.
            try? await Task.sleep(for: .milliseconds(20))
            var pasted = Pasted()
            for start in stride(from: 0, to: known.count, by: 64) {
                guard generation == stops, !Task.isCancelled else { break }
                pasted += self.paste(clip, onto: Array(known[start..<min(start + 64, known.count)]), model: model, stops: generation, progress: progress)
                try? await Task.sleep(for: .milliseconds(1))
            }
            let result = await self.make(frameless, clip: clip, pasted: pasted, store: store, model: model, stops: generation, progress: progress)
            // Checkpoint even a stopped paste's applied prefix. The probe waits for this task too.
            do { try await model.library.checkpoint() }
            catch {
                guard generation == stops, !Task.isCancelled else { return }
                MacPerfProbe.shared?.pasteProgressEvent("pasteCheckpointFailed", batch: progress, reason: error.localizedDescription)
                refusalTitle = L("Settings cannot be pasted"); refusal = error.localizedDescription
                say(nil, for: nil)
                return
            }
            guard generation == stops, !Task.isCancelled else { return }
            progress?.editsSaved = true
            if progress?.isFinished == true { model.macLibrary.refreshDevelopInfo(changedOnly: true) }
            landed = result.pasted
            if !result.problems.isEmpty {
                refusalTitle = L("Settings cannot be pasted")
                refusal = result.problems.joined(separator: "\n")
            }
        }
        if let making { pasteTasks[ticket] = making }
    }

    /// Every page is loaded before All is resolved; keep the clip from the button press.
    func pasteAll(store: any MacLibraryData, model: AppServices) {
        guard let clip = model.library.clipboard else { return }
        let generation = stops
        let source = store.selectedSourceID, collection = store.selectedCollectionID, query = store.query
        let filters = FilmLabRollFilterState.shared
        let filter = filters.current, label = filters.label, hides = filters.hideRejected
        Task {
            await store.loadAll()
            guard generation == self.stops, !Task.isCancelled,
                  source == store.selectedSourceID, collection == store.selectedCollectionID, query == store.query,
                  filters.current == filter, filters.label == label, filters.hideRejected == hides else { return }
            guard self.requireCompleteSelection(store) else { return }
            self.pasteSettings(onto: FilmLabRollFilterState.shared.apply(store.images, library: model.library), store: store, model: model, clip: clip)
        }
    }

    /// All never silently means the pages loaded before a refresh or helper failure.
    func requireCompleteSelection(_ store: any MacLibraryData) -> Bool {
        guard !store.hasMore, store.activity.problem == nil else {
            refusalTitle = L("This library cannot be shown")
            refusal = store.activity.problem ?? L("This library cannot be shown")
            return false
        }
        return true
    }

    /// The frames of `images`, made `carryLimit` at a time, each batch pasted onto as it arrives.
    private func make(_ images: [MacImage], clip: SettingsClip, pasted: Pasted, store: any MacLibraryData, model: AppServices, stops generation: Int, progress: FilmLabPasteBatch?) async -> (pasted: Pasted, problems: [String]) {
        var total = pasted
        var offline = 0, unreadable = 0
        var failure: String?
        var start = 0
        while start < images.count {
            guard generation == stops, !Task.isCancelled else { break }
            let batch = Array(images[start..<min(start + CatalogSourcesStore.carryLimit, images.count)])
            start += batch.count
            do {
                let made = try await store.frames(for: batch.map(\.id), focus: nil).frames
                guard generation == stops, !Task.isCancelled else { break }
                let ids = batch.compactMap { made[$0.id] }
                // Header probing is off-main; history/edit application also yields between small slices.
                for offset in stride(from: 0, to: ids.count, by: 64) {
                    guard generation == stops, !Task.isCancelled else { break }
                    total += paste(clip, onto: Array(ids[offset..<min(offset + 64, ids.count)]), model: model, stops: generation, progress: progress)
                    try? await Task.sleep(for: .milliseconds(1))
                }
                // Left out: offline when its file is not there, unreadable when it is (`adoptLibraryFiles`
                // makes no frame of a file it cannot probe).
                for image in batch where made[image.id] == nil {
                    if FileManager.default.fileExists(atPath: image.url.path) { unreadable += 1 } else { offline += 1 }
                }
            } catch {
                failure = error.localizedDescription
                break
            }
        }
        let lines = [failure,
                     offline > 0 ? L("\(offline) of the pictures are offline: they kept their settings.") : nil,
                     unreadable > 0 ? L("\(unreadable) of the pictures could not be read: they kept their settings.") : nil]
            .compactMap { $0 }
        return (total, lines)
    }

    /// How many frames one paste reached, how many of them through their open page, and how many previews
    /// it owes again (fed to the queue a few at a time, `feed`).
    struct Pasted {
        var frames = 0, paged = 0, developing = 0
        static func += (a: inout Pasted, b: Pasted) { a.frames += b.frames; a.paged += b.paged; a.developing += b.developing }
    }

    /// `stops`: the paste's generation. Stop leaves the unprocessed frames and their history alone.
    /// 导出's "这次导出的 N 张都用这套片边" (design A, 2026-11-23): the film edge and the date back of `frame` as `edit`
    /// has them, onto the other pictures being exported — pasted as a paste is (one step of history on each, a page's
    /// own when it is open), without touching what the clipboard holds. A film edge is each picture's own setting.
    func applyFilmEdge(of frame: LibraryFrame, edit: FrameEdit, onto ids: [LibraryFrame.ID], model: AppServices) {
        let clip = SettingsClip(groups: [.filmEdgeAndDateBack], settings: edit, sourceName: frame.fileName,
                                sourceAspect: SettingsClip.shownAspect(frame.originalSize, quarterTurns: edit.geometry.quarterTurns))
        tell(paste(clip, onto: ids.filter { $0 != frame.id }, model: model, stops: stops))
    }

    private func paste(_ clip: SettingsClip, onto frames: [LibraryFrame.ID], model: AppServices, stops generation: Int, progress: FilmLabPasteBatch? = nil) -> Pasted {
        guard generation == stops, !Task.isCancelled, !frames.isEmpty else { return Pasted() }
        var library: Set<LibraryFrame.ID> = []
        for id in frames {
            if let session = model.openSession(id) {
                // Through the open page: one step of its history (PRD-F §3.3).
                session.recording(.paste, .paste(from: clip.sourceName)) { model.applyLook(clip, to: session) }
            } else { library.insert(id) }
        }
        let before = Dictionary(library.compactMap { id in model.library.frame(id).map { (id, $0.edit) } }, uniquingKeysWith: { a, _ in a })
        // One step of history on each frame the paste changed (`pasteOntoLibrary`).
        let redo = Set(clip.pasteOntoLibrary(library, model: model))
        // What must be developed again: what `paste` says (a film-side change), and a frame with no develop
        // of its own whose edit the paste changed at all — Edit's layer alone has nothing to lie on there
        // (`Layer2Copies` copies a develop). In the order pasted (the grid's), so the tiles fill in order.
        var owed: [LibraryFrame.ID] = []
        var seen: Set<LibraryFrame.ID> = []
        for id in frames where library.contains(id) && seen.insert(id).inserted {
            // A pair too: `prepare` develops its two frames' piece, as the window's Select paste does.
            guard let f = model.library.frame(id) else { continue }
            let changed = before[id].map { $0 != f.edit } ?? false
            if redo.contains(id) || (changed && f.shownDevelop == nil) { owed.append(id) }
        }
        if generation != stops { owed = [] }
        progress?.applied += Set(frames).count
        progress?.register(owed)
        feed(owed, model: model)
        #if DEBUG
        NSLog("[clipboard] pasted onto %ld frames (%ld through a page), %ld previews owed", frames.count, frames.count - library.count, owed.count)
        #endif
        return Pasted(frames: Set(frames).count, paged: frames.count - library.count, developing: owed.count)
    }

    /// Previews owed by pastes, not yet handed to the queue, in order.
    private var owedPreviews: [LibraryFrame.ID] = []
    @ObservationIgnored private var owedCursor = 0
    @ObservationIgnored private var owedSet: Set<UUID> = []
    private var feeding: Task<Void, Never>?
    /// Owed previews the queue could not take (the original away or unreadable), since the feed began.
    private var feedRefused = 0

    /// Keep pending intent here and only a small window in the scheduler. Preparation and snapshot
    /// publication stay bounded even while frame adoption continues; Stop discards the remaining intent.
    private func feed(_ ids: [LibraryFrame.ID], model: AppServices) {
        guard !ids.isEmpty else { return }
        let replacing = Set(ids)
        owedPreviews = Array(owedPreviews.dropFirst(owedCursor)).filter { !replacing.contains($0) }
        owedCursor = 0
        owedPreviews.append(contentsOf: ids)
        owedSet = Set(owedPreviews)
        guard feeding == nil else { return }
        feedRefused = 0
        let generation = stops
        feeding = Task { [weak self] in
            guard let self else { return }
            // Five library previews total (running + four waiting), with completion-driven refill.
            await withTaskGroup(of: UUID.self) { group in
                var active = 0
                while self.owedCursor < self.owedPreviews.count || active > 0 {
                    while self.owedCursor < self.owedPreviews.count, active < 5,
                          model.scheduler.libraryPreviewCount < 5 {
                        let id = self.owedPreviews[self.owedCursor]; self.owedCursor += 1; self.owedSet.remove(id)
                        guard let f = model.library.frame(id), model.openSession(id) == nil, model.darkroom.needsDevelop(f) else {
                            self.previewWritten(id, model: model); continue
                        }
                        model.develop(id, previewLongEdge: model.darkroom.batchPreviewLongEdge(f))
                        let job = model.scheduler.latestSnapshot(frameID: id, where: { $0.kind == .importDevelop && $0.tier == .preview })?.id
                        guard job != nil || model.library.frame(id)?.develop.isBusy == true else {
                            self.feedRefused += 1; continue
                        }
                        active += 1
                        group.addTask {
                            await Self.waitForPreview(id, submitted: job, model: model)
                            return id
                        }
                    }
                    if active > 0, let id = await group.next() {
                        // A second paste can owe this frame again while its earlier render finishes.
                        if !self.owedSet.contains(id), !model.darkroom.previewWritePending(frame: id), model.scheduler.snapshot(frameID: id, where: { $0.kind == .importDevelop && $0.tier == .preview }) == nil {
                            self.previewWritten(id, model: model)
                        }
                        active -= 1
                    }
                    else if let other = model.scheduler.snapshots.first(where: { $0.job.kind == .importDevelop && $0.job.tier == .preview }) {
                        _ = await model.scheduler.outcome(of: other.id)
                    }
                }
            }
            self.owedPreviews.removeAll(keepingCapacity: true); self.owedCursor = 0; self.owedSet.removeAll()
            self.feeding = nil
            self.finishPasteProgress()
            let refused = self.feedRefused
            if refused > 0, self.stops == generation {
                self.say(Notice(said: refused == 1 ? L("1 could not be developed now: it keeps its earlier preview.")
                                                   : L("\(refused) could not be developed now: they keep their earlier preview.")), for: .seconds(8))
            }
        }
    }

    private static func waitForPreview(_ id: UUID, submitted: UUID?, model: AppServices) async {
        if let submitted {
            _ = await model.scheduler.outcome(of: submitted)
            _ = await model.darkroom.awaitPreviewWrite(submitted)
            return
        }
        // Photos first brings its original on a serial line. That wait occupies a feed slot too.
        while !Task.isCancelled, model.library.frame(id)?.develop.isBusy == true {
            if let job = model.scheduler.latestSnapshot(frameID: id, where: { $0.kind == .importDevelop && $0.tier == .preview }) {
                _ = await model.scheduler.outcome(of: job.id)
                _ = await model.darkroom.awaitPreviewWrite(job.id)
                return
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
    }

    /// Stop on the activity line: every preview develop still to run or running is taken out (the
    /// Mac's full-size renders of the page and its neighbours are not touched). Their tiles keep the
    /// preview they had, marked out of date (`MacPreviewStaleness`).
    func stopPreviews(model: AppServices) {
        stops += 1
        for task in pasteTasks.values { task.cancel() }
        MacPerfProbe.shared?.pasteProgressEvent("pasteBatchStopped", batch: pasteProgress)
        pasteProgress = nil
        told = Pasted()
        say(nil, for: nil)
        owedPreviews.removeAll(); owedCursor = 0; owedSet.removeAll()
        model.stopPreviewDevelops()
        model.macLibrary.refreshDevelopInfo(changedOnly: true)
        // The notice no longer says they are developing.
        if let n = notice, n.more != nil { say(Notice(said: n.said, more: L("Stopped: their previews keep the earlier picture.")), for: .seconds(8)) }
    }

    /// How many times Stop was pressed (`paste`'s `stops`).
    private var stops = 0

    /// **Develop Previews** (a picture's menu): the chosen pictures whose preview is not of their edit
    /// (after a Stop, or a paste the app was quit during), developed again; a page's own frame is left to
    /// its page. How many were asked.
    @discardableResult
    func developPreviews(of frames: [LibraryFrame.ID], model: AppServices) -> Int {
        let owed = frames.filter { id in
            model.library.frame(id).map { !$0.develop.isBusy && model.openSession(id) == nil && model.darkroom.needsDevelop($0) } ?? false
        }
        // Through the feed, as a paste's: 500 at once held the window for over a second.
        feed(owed, model: model)
        return owed.count
    }

    /// The notice of a paste that reached frames outside their page; none when the page itself shows it.
    private func tell(_ landed: Pasted) {
        // Pastes that overlap (one still making frames when another lands) are told as one, when the
        // last lands: neither's count is lost.
        told += landed
        if makingCount > 0 { say(Notice(said: L("Pasting settings onto \(makingCount) pictures…"), pasteBatch: pasteProgress?.id), for: nil); return }
        let pasted = told
        told = Pasted()
        guard pasted.frames > pasted.paged else {
            if notice != nil { say(nil, for: nil) }
            return
        }
        let said = pasted.frames == 1 ? L("Settings pasted onto 1 picture.") : L("Settings pasted onto \(pasted.frames) pictures.")
        var more: [String] = []
        let outside = pasted.frames - pasted.paged
        if pasted.developing > 0 {
            more.append(pasted.developing == outside ? (outside == 1 ? L("Its preview is developing.") : L("Their previews are developing."))
                        : pasted.developing == 1 ? L("1 preview is developing.") : L("\(pasted.developing) previews are developing."))
        }
        say(Notice(said: said, more: more.isEmpty ? nil : more.joined(separator: " "), pasteBatch: pasteProgress?.id), for: .seconds(8))
    }

    /// What the pastes landed since the notice last said so (`tell`).
    private var told = Pasted()

    /// `line` in the notice, for `time` (nil: until it is said otherwise).
    private func say(_ line: Notice?, for time: Duration?) {
        noticeShown?.cancel()
        notice = line
        guard let time, line != nil else { return }
        noticeShown = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled, let self, self.notice == line else { return }
            self.notice = nil
        }
    }

    /// A scheduler outcome is only render completion. Count a target after its accepted file
    /// lands (or is already current), including a page that took the job over from the batch.
    func previewWritten(_ id: UUID, model: AppServices) {
        guard let batch = pasteProgress, batch.owes(id), let frame = model.library.frame(id),
              !model.darkroom.needsDevelop(frame) else { return }
        batch.complete(id)
        // The last accepted preview publishes exact sidebar/column state before the card leaves.
        if batch.isFinished { model.macLibrary.refreshDevelopInfo(changedOnly: true) }
        finishPasteProgress()
    }

    private func finishPasteProgress() {
        guard makingCount == 0, let shown = pasteProgress, shown.isFinished, !shown.showingDone else { return }
        Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            // The feed can register another slice while settling. Only one queued completion
            // may claim this batch's done state after its edits and previews have landed.
            guard let self, self.pasteProgress?.id == shown.id, self.makingCount == 0,
                  shown.isFinished, !shown.showingDone else { return }
            shown.showingDone = true
            let hold = shown.isDemo ? FilmLabCheckArgs.pasteDemoHold : 1.6
            do { try await Task.sleep(for: .seconds(hold)) } catch { return }
            guard self.pasteProgress?.id == shown.id else { return }
            MacPerfProbe.shared?.pasteProgressEvent("pasteBatchFinished", batch: shown)
            // Only this batch's notice leaves with its panel; another act may have spoken since.
            if self.notice?.pasteBatch == shown.id { self.say(nil, for: nil) }
            self.pasteProgress = nil
        }
    }

    /// Check-only progress. No photo, render queue, edit or preference participates.
    func startPasteDemo(_ count: Int) {
        guard count > 0, makingCount == 0, pasteProgress == nil else { return }
        let batch = FilmLabPasteBatch(total: count)
        batch.demoFraction = 0
        pasteProgress = batch
        Task { [weak self] in
            for step in 1...80 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, self.pasteProgress?.id == batch.id else { return }
                batch.demoFraction = Double(step) / 80
                batch.applied = count / 80 * step + (count % 80) * step / 80
            }
            guard let self, self.pasteProgress?.id == batch.id else { return }
            batch.applied = count; batch.editsSaved = true
            self.finishPasteProgress()
        }
    }
    func stopPasteDemo() { if pasteProgress?.isDemo == true { pasteProgress = nil } }

    func perfPasteLanded() async { await making?.value }
    var perfPastePending: Bool { makingCount > 0 || feeding != nil || owedCursor < owedPreviews.count || (pasteProgress?.previewsPending ?? 0) > 0 }

    #if DEBUG
    /// A check waits for edits and the initial feed window, never the entire background develop.
    func pastesLanded() async {
        await making?.value
        while feeding != nil, owedCursor == 0 { try? await Task.sleep(for: .milliseconds(5)) }
    }
    func previewIsOwed(_ id: UUID) -> Bool { owedSet.contains(id) }
    #endif
}

/// Both presentations, once: the refusal alert and Remove's confirmation, for whichever Mac page draws
/// the library's browser (`MacLibraryPage`, the develop page). What they are about is `RemovalWords`'.
struct MacLibraryDialogs: ViewModifier {
    @Environment(AppServices.self) private var model
    @Environment(FrameCatalog.self) private var library
    private var actions: MacLibraryActions { MacLibraryActions.shared }

    func body(content: Content) -> some View {
        content
            .filmLabReconnectPresentation(active: !MacLibraryBrowser.shared.exportAsked && !model.router.sheets.contains(where: \.isMacExportPage))
            .alert(actions.refusalTitle ?? L("This picture cannot be opened"),
                   isPresented: Binding(get: { actions.refusal != nil },
                                        set: { if !$0 { actions.refusal = nil; actions.refusalTitle = nil } })) {
                Button(L("OK"), role: .cancel) {}
            } message: {
                Text(actions.refusal.map { L(shown: $0) } ?? "")
            }
            .confirmationDialog(actions.removalTitle(library: library),
                                isPresented: Binding(get: { actions.confirmingRemoval },
                                                     set: { actions.confirmingRemoval = $0 }),
                                titleVisibility: .visible) {
                Button(L("Remove from SpektraLab"), role: .destructive) { actions.remove(model, library) }
                Button(L("Cancel"), role: .cancel) { actions.cancelRemoval() }
            } message: {
                Text(actions.removalMessage(library: library))
            }
            .confirmationDialog(actions.discarding.count == 1 ? L("Move this picture to the Trash?")
                                                              : L("Move \(actions.discarding.count) pictures to the Trash?"),
                                isPresented: Binding(get: { actions.confirmingDiscard },
                                                     set: { actions.confirmingDiscard = $0 }),
                                titleVisibility: .visible) {
                Button(L("Move to Trash"), role: .destructive) { actions.discard() }
                Button(L("Cancel"), role: .cancel) {}
            } message: {
                Text(L("The files go to the system's Trash, where Finder can still put them back."))
            }
            // Delete Variant's question (MacVariantActions.swift), on the same pages.
            .modifier(MacVariantDialogs())
    }
}

extension View {
    /// The library's two questions, drawn by whichever Mac page shows its browser.
    func macLibraryDialogs() -> some View { modifier(MacLibraryDialogs()) }
}
