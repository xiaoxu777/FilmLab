//  ExportService.swift — taking pictures out: one job per frame, through the scheduler.
//
//  Export develops again from the original, at the size the recipe names
//  (E1, E2). Each frame is one `.export` job: full tier, the original decoded
//  first, in whatever mode the scheduler finds memory for — and if it finds
//  none, the job waits and the sheet says why. It keeps going when the sheet
//  is closed; Exporting shows the engine's own stages (Decode, Film, Print,
//  Scan, Save).
//
//  **An export ends in a file** (2026-10-08; the owner: "real export must
//  happen"). What a frame's job is made of is worked out first (`ExportPlan`):
//  how large the original is decoded for the size the recipe names, what the
//  host cuts of it, what the engine renders. The engine's host then takes the
//  render into the recipe's colour space, at the file's depth, and writes it
//  (`EngineHost.deliver`, `ExportWriter`) into a folder of the batch's own
//  under the app's temporary files; and from there the file goes where the
//  recipe sends it — added to Photos here, handed to the system's own sheet
//  for Files and for Share when the batch ends (`ExportingSheet`).
//
//  - **The size on the sheet is the file's.** `outputSize` is the plan's, and
//    once a file is written the item carries the size read back from it.
//  - **A frame whose original cannot be read goes out at its preview copy's
//    size, named as that** (`exportsPreview`): an original that is away.
//    Never called full (AGENTS.md).
//  - **An original that stays in Photos is brought here first** (`Originals`,
//    the working copies): as its frame's turn comes, not for the whole batch
//    at once, so a batch holds one original at a time. One that cannot be
//    brought is not saved, and its row says why.
//  - **Nothing is said to be saved that was not.** A file that could not be
//    written is `notSaved`, with why.
//
//  Over the simulated engine — the drawings' own library — an export keeps
//  the measured engine's time and walks its stages, with no pixels to save;
//  the sheet says so (`wroteFiles`).

import Foundation
import Observation
import os

@MainActor
@Observable
final class ExportService {
    struct Item: Identifiable, Equatable, Sendable {
        enum State: Equatable, Sendable {
            case waiting(WaitReason)
            case running(RenderProgress)
            /// Developed, and — where files are written — the file is where
            /// the recipe sends it, or ready for the system's sheet to take.
            case done
            case stopped
            /// The develop itself failed.
            case failed(String)
            /// Developed, and no file where it was to go: why, in the page's words.
            case notSaved(String)
        }
        let id: LibraryFrame.ID
        var fileName: String
        var size: PixelSize
        var picture: PictureRef
        var state: State = .waiting(.queued)
        /// The frame's full size was larger than this device develops: the file
        /// says the size it was made at, and is never called full.
        var cappedFrom: PixelSize?
        /// What held it there: free's 12 MP, or this device's memory.
        var limit: Limit? = nil
        /// The file, once written, while it is still the app's to hand on
        /// (Files, Share). Nil once Photos has taken it.
        var file: URL?
    }

    struct Batch: Equatable, Sendable {
        let id = UUID()
        let credit = FilmLabExportCredit.saved()
        var recipe: ExportRecipe
        /// 导出's FilmLab mark as it was when the batch started (`FilmLabCreditMarkSettings`): a switch moved while the
        /// batch runs is the next batch's. Each frame's photograph box is added as its order is made (`creditBox`).
        var creditMark: ExportCreditMark.Mark? = nil
        /// 导出's 相机信息 as it was when the batch started (`FilmLabCameraCaptionSettings`); each frame's words are made
        /// as its order is.
        var cameraCaption: FilmLabCameraCaptionSettings.Setting? = nil
        var items: [Item]
        var platformPad: ExportPlatformPad? = nil
        var index = 0
        /// Where this batch's files are written. Nil for a batch that writes
        /// none (the snapshot harness's, the simulation's).
        var folder: URL? = nil
        var current: Item? { items.indices.contains(index) ? items[index] : nil }
        /// "1 of 1".
        var countText: String { L("\(min(index + 1, items.count)) of \(items.count)") }
        var finished: Bool { items.allSatisfy { if case .waiting = $0.state { false } else if case .running = $0.state { false } else { true } } }
        /// The files still the app's to hand on: what Files or Share takes.
        var files: [URL] { items.compactMap { $0.state == .done ? $0.file : nil } }
    }

    /// A frame's film edge, as an export needs it: the cut, the turn, and the
    /// film's canvas round a framing of any size. The app's model answers, as
    /// it owns the film's layout (`AppServices.exportFilm`).
    struct Film {
        var ask: ExportPlan.Ask.Film
        var canvas: (PixelSize) -> PixelSize?
    }

    /// What one frame's export is made of.
    struct Prepared {
        var plan: ExportPlan
        var borderLayout: ExportFrameLayout?
        var output: PixelSize { borderLayout?.output ?? plan.output }
        /// The recipe's size, or the preview copy's where that is all there is.
        var size: ExportRecipe.Size
        /// The file to decode; nil where there is none to read.
        var source: URL?
        var isRAW: Bool
        var fromPreview: Bool
    }

    @ObservationIgnored private let library: FrameCatalog
    @ObservationIgnored private let scheduler: RenderQueue
    @ObservationIgnored private let darkroom: EngineRouter?
    @ObservationIgnored private var jobs: [UUID: LibraryFrame.ID] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var planned: (frame: LibraryFrame, size: ExportRecipe.Size, cap: Double, cropIsFrame: Bool,
                                               edgeBody: Int?, border: ExportRecipe.FrameBorder?, platformPad: ExportPlatformPad?, made: Prepared)?
    /// Settings' *Crop re-maps the frame* (`AppSettings.cropRemapsFrame`), set by the app's model: the
    /// film's size the plan follows the cut from is the one the develop page was sent
    /// (`FrameEdit.wireFilmFormatMM`), so an export is at the page's pitch.
    @ObservationIgnored var cropIsFrame: () -> Bool = { false }
    /// The open pages' edits written to the library before a batch reads its frames (`AppServices.settleEdits`).
    @ObservationIgnored var settleEdits: () -> Void = {}
    /// A double exposure sized again as its photographs are cut now, before its file is planned
    /// (`AppServices.layDoubleAgain`). Nothing for any other frame.
    @ObservationIgnored var laysDouble: (LibraryFrame.ID) -> Void = { _ in }
    /// The photograph's box on a frame's finished picture (unit, y down: the gate under a film edge), where the FilmLab
    /// mark goes; set by the app's model (`AppServices.creditMarkBox`). The whole picture where it is not known.
    @ObservationIgnored var creditBox: (LibraryFrame) -> CGRect = { _ in CGRect(x: 0, y: 0, width: 1, height: 1) }
    /// The ink the mark takes on a frame's photograph, as the page decided it (`AppServices.creditMarkTone`): the
    /// mark, the finished picture's pixels in the file, and the file's long side. Nil: the file reads its own corner.
    @ObservationIgnored var creditTone: (LibraryFrame, ExportCreditMark.Mark, CGSize, Double) -> ExportCreditMark.Tone? = { _, _, _, _ in nil }
    /// The same for 相机信息's words on the photograph (`AppServices.cameraCaptionTone`).
    @ObservationIgnored var captionTone: (LibraryFrame, ExportCameraCaption.Caption, ExportCreditMark.Mark?, CGSize, CGRect?, Double)
        -> ExportCreditMark.Tone? = { _, _, _, _, _, _ in nil }
    @ObservationIgnored private let log = Logger(subsystem: "com.spektralab.mac", category: "export")

    // A Mac placement can be awaiting a copy after rendering has finished. Keep its batch and
    // files alive across clear()/start(); only that consumer releases its lease.
    @ObservationIgnored private var retainedBatches: [UUID: Batch] = [:]
    @ObservationIgnored private let sweepOwner = UUID()
    private(set) var batch: Batch? {
        didSet {
            if let batch, retainedBatches[batch.id] != nil { retainedBatches[batch.id] = batch }
            if batch?.folder != oldValue?.folder { protectTempFiles() }
        }
    }

    func retainBatch(_ id: UUID) {
        if let batch, batch.id == id { retainedBatches[id] = batch }
        protectTempFiles()
    }
    func retainedBatch(_ id: UUID) -> Batch? {
        if let batch, batch.id == id { return batch }
        return retainedBatches[id]
    }
    func releaseBatch(_ id: UUID) {
        let released = retainedBatches.removeValue(forKey: id)
        protectTempFiles()
        guard let released, batch?.id != id, let folder = released.folder else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }
    /// The process registry includes every service's current batch (even a finished Share batch)
    /// and retained placement snapshots. A second window must not sweep either out from under us.
    private func protectTempFiles() {
        let folders = retainedBatches.values.compactMap(\.folder) + [batch?.folder].compactMap { $0 }
        ExportTempSweep.shared.protect(folders, owner: sweepOwner)
    }

    /// Whether an export here ends in a file: where the engine makes pictures.
    var wroteFiles: Bool { scheduler.engine.makesPictures }

    /// `darkroom` nil is a service with no engine to hand anything to (a test).
    init(library: FrameCatalog, scheduler: RenderQueue, darkroom: EngineRouter? = nil) {
        self.library = library
        self.scheduler = scheduler
        self.darkroom = darkroom
        // The shared root can contain another window's batch. Only old, unowned UUID directories
        // are crash leftovers; registration and the sweep's final check share a process-wide lock.
        let root = Self.folder
        Task.detached(priority: .utility) { ExportTempSweep.shared.sweep(root, kind: .batches) }
    }

    deinit { ExportTempSweep.shared.protect([], owner: sweepOwner) }

    var batchIdentity: UUID { generation }
    var isExporting: Bool { batch.map { !$0.finished } ?? false }

    /// Where every batch's folder is.
    nonisolated static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true) }

    /// The film a frame is exported in, when it wears a film edge. Set by the
    /// app's model.
    @ObservationIgnored var film: (LibraryFrame) -> Film? = { _ in nil }
    /// A frame's 成片 layers (`AppServices.finishedLayers`), captured into its order at submit: the file is the page's
    /// picture, layers and all (PRD-E). Set by the app's model.
    @ObservationIgnored var finishedLayers: (LibraryFrame) -> FinishedLayers? = { _ in nil }

    /// A frame's number among its image's variants (PRD-G §3), for its file's name (`Naming.Context.variant`). Set by
    /// the app's model: the library knows it, a frame does not.
    @ObservationIgnored var variantNumber: (LibraryFrame.ID) -> Int? = { _ in nil }

    // MARK: what an export will make

    /// A frame the app can only export from its preview copy: its original is
    /// away. (One that stays in Photos is not away: it is brought into the
    /// working copies as its export begins, `run`.)
    func exportsPreview(_ frame: LibraryFrame) -> Bool {
        !frame.original.isAvailable
    }

    /// The frame whose original an export is reading now: its working copy is
    /// not cleared from under it (`WorkingCopies.inUse`).
    var reading: LibraryFrame.ID? { isExporting ? batch?.current?.id : nil }

    /// What `recipe` makes of `frame` on this device, worked out before
    /// anything is decoded.
    func prepared(_ frame: LibraryFrame, _ recipe: ExportRecipe, ceiling: Double? = nil,
                  platformPad: ExportPlatformPad? = nil) -> Prepared {
        let fromPreview = exportsPreview(frame)
        let size = fromPreview ? ExportRecipe.Size.preview : recipe.size
        // This device's ceiling: a long or short edge is held to it.
        let cap = ceiling ?? DevicePolicy.current.developCapMegapixels
        let cropIsFrame = self.cropIsFrame()
        let edgeFilm = frame.usesEdgeOnly(frame.edit) ? film(frame) : nil
        if let planned, planned.frame == frame, planned.size == size, planned.cap == cap,
           planned.border == recipe.frame, planned.platformPad == platformPad,
           planned.cropIsFrame == cropIsFrame, planned.edgeBody == edgeFilm?.ask.edgeRequest?.cameraSeed { return planned.made }
        let filmFormatMM = frame.isPair ? frame.edit.params.filmFormatMM
            : frame.edit.wireFilmFormatMM(photo: frame.originalSize, cropIsFrame: cropIsFrame)
        var ask = ExportPlan.Ask(source: fromPreview ? frame.previewSize : frame.originalSize, photo: frame.edit.geometry,
                                 filmFormatMM: filmFormatMM, size: size,
                                 capMegapixels: cap)
        // Edit's crop of the finished picture; a pair's is its own page's, and has none.
        if !frame.isPair { ask.printCrop = frame.edit.printCrop }
        var canvas: (PixelSize) -> PixelSize? = { _ in nil }
        let resolvedFilm = edgeFilm ?? film(frame)
        if let film = resolvedFilm {
            ask.film = film.ask
            canvas = film.canvas
        }
        // A pair is exported from its two frames' own files (`EngineRouter.exportSource`); a photograph
        // from its original — a Photos frame's working copy, where that has been brought (`run`) —
        // or, while the original is away, from the picture the frame keeps.
        // A double exposure is made of photographs as a pair is, and asks the router too — never its guide's file.
        let source = frame.isComposite ? darkroom?.exportSource(frame)
            : frame.isDemo ? nil : (fromPreview ? nil : frame.developSource) ?? frame.picture.fileURL
        let framed = ExportPlan.framed(size: size, frame: recipe.frame, platformPad: platformPad) { renderSize in
            ask.size = renderSize
            if frame.usesEdgeOnly(frame.edit), ask.film?.edgeRequest == nil {
                return ExportPlan.edgeOnly(ask, layout: { _ in nil })
            }
            return ExportPlan.make(ask, canvas: canvas)
        }
        let made = Prepared(plan: framed.render, borderLayout: framed.layout, size: size,
                            source: source.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
                            isRAW: fromPreview ? false : frame.developsFromRAW, fromPreview: fromPreview)
        planned = (frame, size, cap, cropIsFrame, edgeFilm?.ask.edgeRequest?.cameraSeed, recipe.frame, platformPad, made)
        return made
    }

    /// The size a recipe makes from a frame on this device: the file's
    /// pixels. A frame in its film exports the film: the border is part of
    /// the file.
    func outputSize(_ frame: LibraryFrame, _ recipe: ExportRecipe) -> PixelSize { prepared(frame, recipe).output }

    /// This device's cap, not the recipe, sets the file's size.
    func isCapped(_ frame: LibraryFrame, _ recipe: ExportRecipe) -> Bool { prepared(frame, recipe).plan.isCapped }

    /// What held the file under the size the recipe names, where something did:
    /// this device's memory.
    enum Limit { case device }
    func limit(_ frame: LibraryFrame, _ recipe: ExportRecipe) -> Limit? {
        isCapped(frame, recipe) ? .device : nil
    }

    // MARK: running

    func start(_ frameIDs: [LibraryFrame.ID], recipe: ExportRecipe, platformPad: ExportPlatformPad? = nil) {
        guard !frameIDs.isEmpty else { return }
        // A page's last tap may not be the library's yet (`OpenFrameSession.commit`): the batch is of the page's edit.
        settleEdits()
        let recipe = FilmLabFrameBorderSettings.shared.capture(recipe)
        stop()
        discardFiles()
        var taken = Set<String>()
        // One date for the batch: a batch that runs past midnight names its files alike (issue #111).
        let today = Date()
        let items: [Item] = frameIDs.compactMap { id in
            laysDouble(id)
            guard let f = library.frame(id) else { return nil }
            let made = prepared(f, recipe, platformPad: platformPad)
            // An original that cannot be read exports at the preview size, named as such.
            var r = recipe
            r.size = made.size
            let name = r.fileName(StockCatalog.shared.namingContext(originalName: f.stem, params: f.edit.params, date: today,
                                                                    variant: variantNumber(id)))
            return Item(id: id, fileName: Self.free(name, among: &taken), size: made.output, picture: f.picture,
                        cappedFrom: made.plan.isCapped ? f.originalSize : nil, limit: made.plan.isCapped ? .device : nil)
        }
        guard !items.isEmpty else { return }
        batch = Batch(recipe: recipe, creditMark: FilmLabCreditMarkSettings.shared.current,
                      cameraCaption: FilmLabCameraCaptionSettings.shared.current, items: items, platformPad: platformPad,
                      folder: wroteFiles ? Self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true) : nil)
        worker = Task { [weak self] in await self?.run() }
    }

    /// Two frames of one name in a batch are two files: "IMG_0001.jpg", "IMG_0001-2.jpg".
    private static func free(_ name: String, among taken: inout Set<String>) -> String {
        var candidate = name, n = 1
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        while !taken.insert(candidate.lowercased()).inserted {
            n += 1
            candidate = "\(stem)-\(n)" + (ext.isEmpty ? "" : "." + ext)
        }
        return candidate
    }

    /// Stop: the frame under way is cancelled and the rest are not started.
    func stop() {
        generation = UUID()
        worker?.cancel(); worker = nil
        for id in jobs.keys { scheduler.cancel(id); darkroom?.forget(id) }
        jobs = [:]
        guard var b = batch else { return }
        for i in b.items.indices {
            switch b.items[i].state {
            case .waiting, .running: b.items[i].state = .stopped
            default: break
            }
        }
        batch = b
    }

    /// The sheet is done with the batch: its files, wherever they have not
    /// been taken, go with it.
    func clear() {
        guard !isExporting else { return }
        discardFiles()
        batch = nil
    }

    private func discardFiles() {
        guard let batch, retainedBatches[batch.id] == nil, let folder = batch.folder else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    private struct Flight {
        let index: Int
        let job: RenderJob
        let frame: LibraryFrame
        let made: Prepared
        let began: Date
        let fetched: Double?
        // Begin waiting in the SAME actor turn as submit. RenderQueue keeps only 100 outcomes;
        // waiting until an earlier encoder drains can otherwise turn a finished job into cancelled.
        var outcome: Task<JobOutcome, Never>?
    }

    private func allowsPipeline(_ frame: LibraryFrame) -> Bool {
        // Photos working copies and composite sessions retain their original serial ownership rules.
        !frame.isComposite && !frame.readsFromPhotos && frame.original.isAvailable && !frame.isDemo
    }

    private func fits(_ next: Flight, beside flights: [Flight]) -> Bool {
        guard allowsPipeline(next.frame), flights.allSatisfy({ allowsPipeline($0.frame) }) else { return false }
        var price = scheduler.costModel.estimate(next.job, mode: .whole)
        for f in flights {
            let c = scheduler.costModel.estimate(f.job, mode: .whole)
            price.peakBytes += c.peakBytes; price.phoneBytes += c.phoneBytes
        }
        // The registered job acquires this charge at submit. Overlap is decided earlier.
        for flight in [next] + flights {
            let extra = flight.made.plan.edgeOnly?.scratchBytes(scan: flight.frame.edit.filmEdge.scanLook != .clean,
                                                               scene: flight.job.scenePlanes > 0) ?? 0
            price.peakBytes += extra
            price.phoneBytes += extra
        }
        // Owned output plus codec scratch can overlap the queued decodes/renders.
        let outputs = ([next] + flights).reduce(UInt64(0)) { $0 + UInt64($1.made.plan.output.width * $1.made.plan.output.height) * 24 + (64 << 20) }
        price.peakBytes += outputs; price.phoneBytes += outputs
        return scheduler.budgetNow().budget.fits(price)
    }

    private func run() async {
        guard let count = batch?.items.count, let recipe = batch?.recipe else { return }
        let folder = batch?.folder, token = generation
        var next = 0, flights: [Flight] = [], deferred: Flight?
        while next < count || !flights.isEmpty || deferred != nil {
            guard !Task.isCancelled, generation == token else { return }
            // Three stages: previous encode, current render, next queued decode. A tight budget
            // drains the current flight before another is submitted, giving the old serial path.
            while flights.count < 3 && (next < count || deferred != nil) {
                if !flights.isEmpty {
                    if !flights.allSatisfy({ allowsPipeline($0.frame) }) { break }
                    if deferred == nil, let id = batch?.items[next].id, let f = library.frame(id), !allowsPipeline(f) { break }
                }
                let candidate: Flight?
                if let held = deferred { candidate = held; deferred = nil }
                else { candidate = await prepare(next, recipe: recipe, folder: folder); next += 1 }
                guard !Task.isCancelled, generation == token else {
                    if let candidate { darkroom?.forget(candidate.job.id) }; return
                }
                guard var candidate else { continue }
                let job = candidate.job, index = candidate.index
                // Removal keeps a linked original readable. Check the row and catalog, including
                // the actor turn that actually submits a flight held behind the preceding writer.
                func stillInBatch() -> Bool {
                    guard generation == token, let batch, batch.items.indices.contains(index),
                          batch.items[index].id == job.frameID, library.frame(job.frameID) != nil else { return false }
                    switch batch.items[index].state {
                    case .waiting, .running: return true
                    default: return false
                    }
                }
                guard stillInBatch() else {
                    scheduler.cancel(job.id)
                    jobs[job.id] = nil
                    darkroom?.forget(job.id)
                    set(index, .notSaved("Nothing to develop it from"))
                    continue
                }
                jobs[candidate.job.id] = candidate.frame.id
                if !flights.isEmpty, !fits(candidate, beside: flights) {
                    deferred = candidate
                    if flights.count == 1, let current = flights.first, recipe.size == .full,
                       allowsPipeline(candidate.frame), candidate.made.isRAW, current.made.isRAW {
                        scheduler.offerExportDecode(candidate.job, after: current.job, currentOutput: current.made.plan.output)
                    }
                    break
                }
                candidate.outcome = Task { [weak self, scheduler] in
                    guard let self, !Task.isCancelled, self.generation == token else { return .cancelled }
                    guard stillInBatch() else {
                        scheduler.cancel(job.id)
                        return .failed("Nothing to develop it from")
                    }
                    scheduler.submit(job)
                    return await scheduler.outcome(of: job.id)
                }
                flights.append(candidate)
            }
            guard !flights.isEmpty else { continue }
            let first = flights.removeFirst()
            batch?.index = first.index
            await complete(first, recipe: recipe, folder: folder, token: token)
        }
        guard !Task.isCancelled, generation == token else { return }
        // A preparation path must either submit a flight or give the row a terminal reason.
        // Do not leave an unsubmitted row waiting forever if its source disappeared mid-batch.
        for i in 0..<count {
            switch batch?.items[i].state {
            case .waiting, .running: set(i, .notSaved("The file was not written"))
            default: break
            }
        }
        darkroom?.originals?.copies.trim()
    }

    private func prepare(_ i: Int, recipe: ExportRecipe, folder: URL?) async -> Flight? {
        guard !Task.isCancelled, let item = batch?.items[i] else { return nil }
        // The frame as its page has it now, a tap made since the batch began with it (`start`).
        settleEdits()
        laysDouble(item.id)
        guard var frame = library.frame(item.id) else {
            set(i, .notSaved("Nothing to develop it from")); return nil
        }
        guard !FilmLabSourceExportPlan.unavailable(frame, requireFullSize: true, find: { library.frame($0) }) else {
            set(i, .notSaved("Photo original disconnected")); return nil
        }
        let began = Date()
        var fetched: Double?
        // An original that stays in Photos is brought here before its export is planned from it.
        if let darkroom, darkroom.isAway(frame) {
            let brought = await darkroom.bring(frame, asked: true)
            guard !Task.isCancelled else { return nil }
            fetched = Date().timeIntervalSince(began)
            guard brought == .here, let now = library.frame(item.id) else {
                set(i, .notSaved(brought.words))
                Log.exported(frame, recipe: recipe, made: nil, outcome: "not saved", why: brought.words,
                             seconds: Date().timeIntervalSince(began), brought: fetched)
                return nil
            }
            frame = now
        }
        // A RAW is held to its file before its export is planned from it. A frame a build
        // before 2026-10-12 took for its embedded preview's size was written at that size —
        // 1,616 x 1,080 of a 33 MP file — while the whole RAW was decoded with a plan for the
        // small one, 4 GB where half a gigabyte was planned (`Originals.holdToItsFile`).
        if let darkroom, await darkroom.holdToItsFile(frame) {
            guard !Task.isCancelled else { return nil }
            if let now = library.frame(item.id) { frame = now }
        }
        frame.edit.resolveFilmOffEdge(eligible: frame.allowsEdgeOnly)
        // Its lens correction resolved, as its page resolves it (`LensResolver`), so the file is the canvas's picture.
        if let darkroom { _ = await darkroom.resolveLens(frame) }
        guard !Task.isCancelled else { return nil }
        // Planned afresh: what the sheet planned may be of a file that was not here then.
        planned = nil
        let platformPad = batch?.platformPad
        let made = prepared(frame, recipe, platformPad: platformPad)
        if frame.usesEdgeOnly(frame.edit), recipe.size == .full, made.fromPreview {
            set(i, .notSaved("Photo original disconnected"))
            return nil
        }
        if made.plan.unavailable {
            set(i, .notSaved(L("Full film edge exceeds the device limit.")))
            return nil
        }
        // Enable HDR (the export round, D8): a gain map of the curve the export's own
        // render gives, or a slide's second rendition (`HDRGain`); neither, no map, and the log says why.
        let hdr = HDRGain.export(for: frame.edit, format: recipe.format)
        if let why = hdr.why { log.info("\(item.fileName, privacy: .public): HDR on, no gain map: \(why, privacy: .public)") }
        // A pair's frames are not rendered twice: its map is the curve's.
        let slideHeadroom = frame.pair == nil ? hdr.slideHeadroom : nil
        // The log's line for this item, once it has ended.
        func noted(_ outcome: String, _ why: String? = nil, file: URL? = nil, hdr: String? = nil) {
            Log.exported(frame, recipe: recipe, made: made, outcome: outcome, why: why,
                         seconds: Date().timeIntervalSince(began), file: file, brought: fetched, hdr: hdr)
        }
        // A frame the host cuts renders in bands like any other; one whose
        // cut is left to the engine is one piece: planned whole, or it waits.
        // A pair whose frames print as their own is that many prints more of the same negative.
        let job = RenderJob(frameID: item.id, kind: .export, tier: made.fromPreview ? .preview : .full,
                            canvas: made.plan.engineCanvas, what: item.fileName, decodesOriginal: true,
                            bandable: !made.plan.engineCuts, original: made.plan.decoded,
                            printLayers: darkroom?.printLayers(frame, edit: frame.edit) ?? 0,
                            // 135 Full Width's frame has more pixels than its film (`ExportPlan.opens`).
                            opens: made.plan.opens,
                            gainMap: hdr.map, gainMaps: recipe.hdrLayoutInEffect == .iso ? 1 : 2,
                            hdrRendition: slideHeadroom != nil,
                            scenePlanes: frame.isComposite ? 0 : SceneLayerWire.priced(frame.edit.layers, source: frame.originalSize).planes,
                            scenePlaneBytes: frame.isComposite ? 0 : SceneLayerWire.priced(frame.edit.layers, source: frame.originalSize).bytes)
        if let folder {
            guard let source = made.source, let darkroom else {
                // A pair with an empty hole, or one whose frame has left the library, is
                // not exported (the desktop's answer B9), and says which it is.
                // A double exposure with a layer empty, or its photographs gone, the same (R10, gap G2).
                let why = frame.pair.flatMap { PairWords.exportRefusal($0) { [library] in library.frame($0.frame) != nil } }
                    ?? frame.double.flatMap { DoubleWords.exportRefusal($0) { [library] in library.frame($0) != nil } }
                set(i, .notSaved(why ?? "Nothing to develop it from"))
                noted("not saved", why ?? "Nothing to develop it from")
                return nil
            }
            // Every export bakes Edit's Light, Curve and Colour (design/v5 §3.5): the frame's layer as it stands.
            var order = ExportOrder(format: recipe.format, colour: recipe.colour, quality: recipe.quality,
                                    url: folder.appendingPathComponent(String(i + 1), isDirectory: true)
                                        .appendingPathComponent(item.fileName), metadataFrom: source, credit: batch?.credit,
                                    adjustments: frame.edit.editPassActs ? frame.edit.adjustments : nil,
                                    layers: frame.edit.editPassActs ? finishedLayers(frame) : nil,
                                    printCrop: made.plan.printCrop, gainMap: hdr.map, slideHeadroom: slideHeadroom,
                                    frame: recipe.frame, platformPad: platformPad, borderLayout: made.borderLayout, sizeLimit: recipe.size,
                                    creditMark: batch?.creditMark.map { mark in
                                        var m = mark
                                        m.box = creditBox(frame)
                                        let picture = made.borderLayout?.pictureOutput.size
                                            ?? CGSize(width: made.plan.output.width, height: made.plan.output.height)
                                        // The file: the border's sheet where there is one, else the picture.
                                        let file = made.borderLayout?.output ?? made.plan.output
                                        m.tone = creditTone(frame, m, picture, Double(max(file.width, file.height)))
                                        return m
                                    },
                                    cameraCaption: batch?.cameraCaption.flatMap { setting in
                                        guard var c = FilmLabCameraCaptionSettings.caption(for: frame, edit: frame.edit, setting: setting)
                                        else { return nil }
                                        c.box = creditBox(frame)
                                        let picture = made.borderLayout?.pictureOutput.size
                                            ?? CGSize(width: made.plan.output.width, height: made.plan.output.height)
                                        let file = made.borderLayout?.output ?? made.plan.output
                                        let band = made.borderLayout.flatMap { l in
                                            l.bandOutput.map { $0.offsetBy(dx: -l.pictureOutput.minX, dy: -l.pictureOutput.minY) }
                                        }
                                        let mark = batch?.creditMark.map { mark -> ExportCreditMark.Mark in var m = mark; m.box = c.box; return m }
                                        c.tone = captionTone(frame, c, mark, picture, band, Double(max(file.width, file.height)))
                                        return c
                                    },
                                    hdrLayout: recipe.hdrLayoutInEffect)
            if allowsPipeline(frame), !made.fromPreview {
                var reserve = scheduler.costModel.estimate(job, mode: .whole)
                let extra = made.plan.edgeOnly?.scratchBytes(scan: frame.edit.filmEdge.scanLook != .clean,
                                                            scene: job.scenePlanes > 0) ?? 0
                reserve.peakBytes += extra; reserve.phoneBytes += extra
                reserve.peakBytes *= 2; reserve.phoneBytes *= 2
                order.encodingAdmission = ExportEncodingAdmission(reserve: reserve, frontend: scheduler.frontend, tuning: scheduler.tuning)
            }
            guard darkroom.prepareExport(job, frame: frame, source: source, isRAW: made.isRAW, plan: made.plan, order: order) else {
                set(i, .notSaved("Nothing to develop it from")); return nil
            }
        }
        return Flight(index: i, job: job, frame: frame, made: made, began: began, fetched: fetched)
    }

    private func complete(_ flight: Flight, recipe: ExportRecipe, folder: URL?, token: UUID) async {
        let i = flight.index, job = flight.job, frame = flight.frame, made = flight.made
        let began = flight.began, fetched = flight.fetched
        guard let receipt = flight.outcome else {
            set(i, .notSaved("The file was not written")); return
        }
        let watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.generation == token else { return }
                if let s = self?.scheduler.snapshot(jobID: job.id) {
                    switch s.state {
                    case .running(let p): self?.set(i, .running(p))
                    case .waiting(let why): self?.set(i, .waiting(why))
                    default: break
                    }
                } else { self?.set(i, .running(RenderProgress(stage: .save, fraction: 0.97))) }
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        let outcome = await receipt.value
        let file = await darkroom?.awaitExport(job.id)
        let detail = darkroom?.exportFailureDetail(job.id)
        watcher.cancel(); jobs[job.id] = nil; darkroom?.forget(job.id)
        guard !Task.isCancelled, generation == token else {
            if case .written(let w)? = file { try? FileManager.default.removeItem(at: w.url) }
            return
        }
        func noted(_ outcome: String, _ why: String? = nil, file: URL? = nil, hdr: String? = nil) {
            Log.exported(frame, recipe: recipe, made: made, outcome: outcome, why: why,
                         seconds: Date().timeIntervalSince(began), file: file, brought: fetched, hdr: hdr)
        }
        guard let item = batch?.items[i] else { return }
        switch outcome {
        case .finished:
            guard folder != nil else { set(i, .done); return }       // the simulation: its time, and no file
            switch file {
            case .written(let written):
                batch?.items[i].size = written.size
                batch?.items[i].file = written.url
                MacPerfProbe.shared?.exported(i, file: written.url)
                // Files and Share are the system's own sheets, shown over Exporting when the batch
                // has ended, so the file waits in the batch's folder.
                set(i, .done)
                noted("saved", file: written.url, hdr: written.hdr)
            case .failed(let why):
                probeFailure(i, detail ?? why)
                set(i, .notSaved(why))
                noted("not saved", why)
            case nil:
                probeFailure(i, detail ?? "The file was not written")
                set(i, .notSaved("The file was not written"))
                noted("not saved", "The file was not written")
            }
        case .cancelled:
            if let written = file, case .written(let w) = written { try? FileManager.default.removeItem(at: w.url) }
            // Explicit Stop changes generation and returns above. A cancellation that reaches
            // here was not Stop: expose the lost job as a failure, never a successful short batch.
            let why = detail ?? "Export job cancelled without Stop"
            set(i, .failed(why))
            noted("failed", why)
            return
        case .failed(let message):
            // The engine's words may name a profile: they go to the log, not to the page.
            log.error("the export of \(item.fileName, privacy: .public) failed: \(message, privacy: .public)")
            probeFailure(i, detail ?? message)
            set(i, .failed(detail ?? message))
            noted("failed", message)
        }
    }

    private func set(_ i: Int, _ state: Item.State) {
        guard var b = batch, b.items.indices.contains(i), b.items[i].state != state else { return }
        switch state {
        case .notSaved(let why), .failed(let why): probeFailure(i, why)
        case .stopped: probeFailure(i, "Stopped")
        default: break
        }
        b.items[i].state = state
        batch = b
    }
    private func probeFailure(_ i: Int, _ message: String) {
        guard let probe = MacPerfProbe.shared, let items = batch?.items, items.indices.contains(i) else { return }
        let item = items[i]
        probe.exportFailed(i, file: library.frame(item.id)?.fileName ?? item.fileName, message: message)
    }
}

/// Sweeping runs only on the utility tasks that call sweep(). The lock makes the final
/// age/type/ownership check and removal indivisible with a service or copy claiming a path.
/// It is process-wide: a per-service list would miss a second window's active export.
final class ExportTempSweep: @unchecked Sendable {
    static let shared = ExportTempSweep()
    enum Kind: Equatable { case batches, parts }
    private let lock = NSLock()
    private var protectedPaths: [UUID: Set<String>] = [:]
    private static let timeLog = CommandLine.arguments.contains("--filmlab-export-time-log")

    private func path(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    func protect(_ urls: [URL], owner: UUID) {
        let paths = Set(urls.map(path))
        lock.lock(); defer { lock.unlock() }
        if paths.isEmpty { protectedPaths[owner] = nil } else { protectedPaths[owner] = paths }
    }

    /// UUID().uuidString is uppercase, canonical 8-4-4-4-12. Do not widen this to a prefix match.
    private func matches(_ name: String, kind: Kind) -> Bool {
        let uuid: String
        switch kind {
        case .batches: uuid = name
        case .parts:
            guard name.hasPrefix("."), name.hasSuffix(".spkpart") else { return false }
            uuid = String(name.dropFirst().dropLast(".spkpart".count))
        }
        return UUID(uuidString: uuid)?.uuidString == uuid
    }

    func sweep(_ folder: URL, kind: Kind, now: Date = Date()) {
        let fm = FileManager.default
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        trace("root", folder)
        // Never follow a root symlink, traverse recursively in search of candidates, or infer age
        // from a name. Unknown attributes are kept. Children include hidden entries for .spkpart.
        guard let root = try? fm.attributesOfItem(atPath: folder.path), root[.type] as? FileAttributeType == .typeDirectory,
              let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        let cutoff = now.addingTimeInterval(-3_600)
        for child in children {
            let candidate = path(child)
            var removed = false
            lock.lock()
            if matches(child.lastPathComponent, kind: kind),
               !protectedPaths.values.contains(where: { $0.contains(candidate) }),
               let attributes = try? fm.attributesOfItem(atPath: child.path),
               let modified = attributes[.modificationDate] as? Date, modified < cutoff,
               attributes[.type] as? FileAttributeType == (kind == .batches ? .typeDirectory : .typeRegular) {
                // attributesOfItem reports symlinks as .typeSymbolicLink, so matching names cannot
                // turn a symlink to a live directory or a person's file into a removal candidate.
                do { try fm.removeItem(at: child); removed = true } catch { /* kept, including a failed removal */ }
            }
            lock.unlock()
            if removed { Log.note(.export, "export sweep removed", ["path": child.path]) }
            trace(removed ? "removed" : "kept", child)
        }
    }

    private func trace(_ action: String, _ url: URL) {
        guard Self.timeLog else { return }
        // Preserve the timing log's one-record-per-line rule for unusual paths.
        let shown = url.path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
        FileHandle.standardError.write(Data("EXPORT-TIME 0.000 sweep \(action)=\(shown)\n".utf8))
    }
}
