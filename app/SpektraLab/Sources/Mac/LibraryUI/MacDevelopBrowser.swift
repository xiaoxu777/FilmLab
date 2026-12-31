//  MacDevelopBrowser.swift — the library, at the develop page's right (the owner, 2026-10-26).
//
//  Since 2026-10-27 the browser is the window's (`MainWindowLayout`), one grid for every mode; what is left
//  here is the develop page's two ways into it: a row opened on the page, and Export's batch.
//
//  "Library and Develop/Edit should also share the same library preview": the develop page stands its
//  canvas beside the same browser the library page has, over the same rows and the same selection
//  (`MacLibraryBrowser`), so what is filtered in the library is what the develop page shows. The
//  filmstrip at the foot of the picture side is the same set seen the other way, and goes in commit 5.
//
//  The bar is the slim one (`MacBrowserHeader.slim`): the count and the search. The library's sidebar,
//  viewer and loupe controls belong to the window's shared bar there, not to a second row here.
//
//  A row clicked is that picture on the page (`open` → the page's `switchFrame`), and a picture the
//  library has never made a frame of is made one first (`CatalogSourcesStore.frames(for:)`), as opening it
//  from the library would. Two of the grid's actions are not offered here, because their dialogs are
//  the library page's: Remove's confirmation and 组成半格组 (`MacLibraryGrid`).

import Foundation
import Observation
import SwiftUI

/// A picture on the develop page without the mouse: the same thing a click on its row does — its frame,
/// made first if the library has never opened it (`CatalogSourcesStore.frames(for:)`).
@MainActor
enum MacDevelopOpening {
    private static var pending: Task<Void, Never>?
    private static var openingWithoutThumbnail: OpenFrameSession?

    static func cancelPending() {
        pending?.cancel(); pending = nil
        openingWithoutThumbnail?.leave(); openingWithoutThumbnail = nil
    }

    static func open(_ image: MacImage, store: any MacLibraryData, into open: @escaping (LibraryFrame.ID) -> Void) {
        let perf = FilmLabPerfTour.begin("open browser row")
        defer { FilmLabPerfTour.end(perf) }
        cancelPending()
        if FilmLabSourceStatusCheck.restoringSingle == image.id { return }
        #if targetEnvironment(macCatalyst) && SPK_ENGINE
        if !FilmLabSourceStatus.shared.isOffline(image.url) { MacDevelopProxyPrefetch.current?.moving(to: image, in: store) }
        #endif
        // The picture this library last opened: a mode press with nothing chosen opens it
        // (`MacLibraryPage.modePicture`).
        MacLibraryBrowser.shared.lastOpened = image.id
        let macStore = store as? CatalogSourcesStore
        let from = MacShellBar.shared.develop
        let path = macStore?.model?.router.path
        let sourceID = store.selectedSourceID
        let selection = MacLibraryBrowser.shared.selection
        func stillOnPage() -> Bool {
            let now = MacShellBar.shared.develop
            return !Task.isCancelled && macStore?.model?.router.path == path
                && now?.owner == from?.owner && now?.surface == from?.surface && now?.inCrop == from?.inCrop
                && store.selectedSourceID == sourceID && MacLibraryBrowser.shared.selection == selection
                && !FilmLabHome.shared.shown && !FilmLabHome.shared.welcome
        }
        func switchTo(_ id: UUID) { FilmLabPerfTour.mark("switch frame") { open(id) } }
        func show(_ id: UUID) {
            #if targetEnvironment(macCatalyst)
            guard let model = macStore?.model, let frame = model.library.frame(id), from?.surface == .develop,
                  from?.frameID != id, !model.isSnapshot else { switchTo(id); return }
            let thumbnails = ThumbnailStore.shared
            let kept = frame.shownDevelop
            let primary = Layer2Copies.shared.served(frame) ?? kept?.picture ?? frame.picture
            let edit = OpenFrameSession.shownEdit(OpenFrameSession.pageEdit(of: frame), of: frame, showsFilmEdge: false)
            var refs = [primary]
            if let kept, !refs.contains(kept.picture) { refs.append(kept.picture) }
            if !refs.contains(frame.picture) { refs.append(frame.picture) }
            if model.openSession(id)?.developed != nil || refs.contains(where: { thumbnails.pinIfCached($0, for: id) })
                || OpenFrameSession.cachedCanvas(for: frame, edit: edit, darkroom: model.darkroom) != nil {
                switchTo(id)
                return
            }
            for ref in refs {
                if let pixels = FilmLabMotionFlight.current?.retainedImage(for: ref, row: image.id, frame: id) {
                    thumbnails.pin(pixels, picture: ref, for: id)
                    switchTo(id)
                    return
                }
            }
            // A remounted canvas starts with empty view state. Leave the old page on screen while a
            // cold kept preview (or the camera thumbnail) decodes on ThumbnailStore's workers.
            pending = Task {
                for ref in refs {
                    guard stillOnPage() else { return }
                    if ref == frame.picture, macStore?.sourceStatus.isOffline(image.url) == true { continue }
                    let decoded = await thumbnails.image(ref, maxPixel: 768)
                    guard stillOnPage() else { return }
                    guard let current = model.library.frame(id) else { return }
                    let currentRef = Layer2Copies.shared.served(current) ?? current.shownDevelop?.picture ?? current.picture
                    if current.shownDevelop != kept || current.picture != frame.picture || currentRef != primary {
                        show(id)
                        return
                    }
                    if let decoded {
                        thumbnails.pin(decoded, picture: ref, for: id)
                        switchTo(id)
                        return
                    }
                }
                guard stillOnPage() else { return }
                if macStore?.sourceStatus.isOffline(image.url) == true { switchTo(id); return }
                let session = model.session(for: id)
                session.enter()
                openingWithoutThumbnail = session
                let ready = await session.firstCanvasForSwitch()
                guard !Task.isCancelled, openingWithoutThumbnail === session else { return }
                openingWithoutThumbnail = nil
                guard stillOnPage() else { session.leave(); return }
                if ready {
                    switchTo(id)
                    AfterFrame.run(after: 2) { session.leave() }
                } else {
                    session.leave()
                    MacLibraryActions.shared.refusal = MacLibraryError.unreadable(image.fileName).localizedDescription
                }
            }
            #else
            switchTo(id)
            #endif
        }
        if let id = image.develop?.frameID { show(id); return }
        guard let macStore else { return }
        pending = Task {
            let made = try? await macStore.frames(for: [image.id])
            guard stillOnPage() else { return }
            guard let id = made?.frames[image.id] else {
                if macStore.sourceStatus.isOffline(image.url) {
                    macStore.model?.router.toLibrary()
                    macStore.sourceStatus.nudge()
                }
                return
            }
            show(id)
        }
    }
}

#if targetEnvironment(macCatalyst) && SPK_ENGINE
/// One speculative proxy per idle visit, in the arrow's row order. Never inserts a frame, opens
/// a session or submits a develop: a frameless neighbour borrows ImportService's normal recipe.
@MainActor final class MacDevelopProxyPrefetch {
    private(set) static weak var current: MacDevelopProxyPrefetch?
    private weak var model: AppServices?
    private var anchor: UUID?, source: UUID?, lastRow: MacImage.ID?
    private var requestedRow: MacImage.ID?
    private var direction = 1
    private var work: Task<Void, Never>?
    private var stopped: ProxyPrefetchTicket?
    private var observation = UUID()
    private var visit = UUID()
    private var completed: Context?

    init(model: AppServices) { self.model = model; Self.current = self }

    func moving() {
        anchor = nil; observation = UUID(); visit = UUID(); completed = nil; cancel(reason: "move")
    }
    func moving(to row: MacImage, in store: any MacLibraryData) {
        // Keep the selected neighbour alive through frame adoption; prepare(.canvas) confirms
        // the exact proxy key. Other moves cancel it normally.
        if stopped?.source == row.url.standardizedFileURL { stopped?.claim() }
        let rows = store.images
        if let id = MacShellBar.shared.develop?.frameID, let i = index(id, in: rows),
           let j = rows.firstIndex(where: { $0.id == row.id }), i != j { direction = j > i ? 1 : -1 }
        requestedRow = row.id; moving()
    }
    private func cancel(force: Bool = false, reason: String = "context changed") {
        stopped?.cancel(force: force, reason: reason)
        if force || stopped?.isClaimed != true { work?.cancel() }
    }
    func editing(_ id: UUID) {
        guard anchor == id else { return }
        visit = UUID(); completed = nil
        cancel(force: true, reason: "user edit")
        observe()
    }

    func landed(_ id: UUID) {
        guard DevicePolicy.current.limits.rawProxyNeighbourPrefetch,
              let model, !model.isSnapshot, model.darkroom.makesPictures, model.openSession(id) != nil else { return }
        // A second canvas pass/readback of this same photo does not invalidate its neighbour.
        if anchor == id { observe(); schedule(); return }
        cancel(reason: "different photo landed")
        visit = UUID(); completed = nil
        let rows = model.macLibrary.images, nextSource = model.macLibrary.selectedSourceID
        if let i = index(id, in: rows), requestedRow != rows[i].id, source == nextSource,
           let previous = lastRow.flatMap({ row in rows.firstIndex { $0.id == row } }), previous != i {
            direction = i > previous ? 1 : -1
        } else if source != nextSource { direction = 1 }
        source = nextSource; lastRow = index(id, in: rows).map { rows[$0].id }; anchor = id
        requestedRow = nil
        observe(); schedule()
    }

    private func index(_ id: UUID, in rows: [MacImage]) -> Int? {
        guard let frame = model?.library.frame(id) else { return nil }
        return rows.firstIndex { row in
            row.develop?.frameID == id || (row.url == frame.picture.fileURL && (row.isPrimaryVariant ? nil : row.variant) == frame.variant)
        }
    }

    private struct Context: Equatable, Sendable {
        var frame: UUID?, surface: String?, crop: Bool, held: Bool, edge: Bool
        var source: UUID?, collection: String?, query: MacImageQuery
        var next: MacImage.ID?, previewEdge: Int, decoder: String, allowed: Bool
    }
    /// Compare what matters, not notification frequency: the bar is republished during progress
    /// and card completion without any navigation/edit change. Those must not kill the helper.
    private func context() -> Context? {
        guard let model, let anchor else { return nil }
        let bar = MacShellBar.shared.develop, path = model.router.path
        let session = model.openSession(anchor), held = session?.controlHeld
        let frontend = model.scheduler.frontend, exporting = model.exporter.isExporting
        let home = FilmLabHome.shared.shown || FilmLabHome.shared.welcome
        let currentSource = model.macLibrary.selectedSourceID
        let rows = model.macLibrary.actionRows, i = index(anchor, in: rows)
        let next = i.map { $0 + direction }.flatMap { rows.indices.contains($0) ? rows[$0].id : nil }
        let allowed = bar?.frameID == anchor && bar?.surface == .develop && bar?.inCrop == false
            && MacShellPath.develop(path) != nil && model.router.cover == nil && model.router.sheets.isEmpty
            && model.router.inlineCrop == nil && !home && !exporting && currentSource == source
            && session != nil && held == false && frontend.scene == .active
            && frontend.interaction == .idle && !frontend.cameraLive && !frontend.lowPower && frontend.thermal <= .fair
        return Context(frame: bar?.frameID, surface: bar?.surface.rawValue, crop: bar?.inCrop ?? false,
                       held: held ?? false, edge: session?.showsFilmEdge ?? false,
                       source: currentSource, collection: model.macLibrary.selectedCollectionID, query: model.macLibrary.query,
                       next: next, previewEdge: model.settings.previewLongEdge,
                       decoder: model.settings.rawDecoder.rawValue, allowed: allowed)
    }
    private func allowed() -> Bool { context()?.allowed == true }
    private func observe() {
        let ticket = UUID(); observation = ticket
        let before = context()
        _ = withObservationTracking { context() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.observation == ticket else { return }
                if self.context() != before { self.cancel() }
                self.observe(); self.schedule()
            }
        }
    }
    func scheduled(_ job: RenderJob, in scheduler: RenderQueue) {
        guard model?.scheduler === scheduler else { return }
        // GPU card renders and their progress are allowed beside the background RAW helper.
        if job.kind.isCanvas, job.frameID != anchor { cancel(reason: "different-photo canvas submitted") }
    }
    func queueIdle(in scheduler: RenderQueue) {
        guard model?.scheduler === scheduler else { return }; schedule()
    }
    func pressure(in scheduler: RenderQueue) {
        guard model?.scheduler === scheduler else { return }; cancel(force: true, reason: "memory pressure"); moving()
    }
    private func fits(_ size: PixelSize, preview: PixelSize) -> Bool {
        guard let model else { return false }
        // Price a whole RAW preview (including a render we never run): conservative room for
        // the helper's unpack/output plus CI/proxy scratch, beside the currently held canvas.
        let job = RenderJob(frameID: UUID(), kind: .importDevelop, tier: .preview, canvas: preview,
                            decodesOriginal: true, original: size, rawDecode: true)
        return model.scheduler.budgetNow().budget.fits(model.scheduler.costModel.estimate(job, mode: .whole))
    }
    private func schedule() {
        guard work == nil, let state = context(), state.allowed, completed != state, let model, let anchor,
              let i = index(anchor, in: model.macLibrary.images) else { return }
        let rows = model.macLibrary.images, j = i + direction
        guard rows.indices.contains(j), !FilmLabSourceStatus.shared.isOffline(rows[j].url) else { return }
        let row = rows[j], stop = ProxyPrefetchTicket(source: rows[j].url, owner: anchor), generation = visit
        stopped = stop; observe()
        work = Task(priority: .background) { [weak self] in
            guard let self else { return }
            defer {
                let retry = Task.isCancelled
                if !retry, visit == generation { completed = state }
                work = nil; stopped = nil; observe()
                // A new canvas can land before the previous async task unwinds. Always feed
                // the latest visit then, including when its predecessor was taken over rather than cancelled.
                if retry || visit != generation || context() != state { schedule() }
            }
            var began: Double?, frameID = row.develop?.frameID
            let transient = frameID == nil
            @MainActor func record(_ outcome: String, decoder: String = "", message: String = "") {
                guard let began else { return }
                let start = stop.startedAt ?? began
                MacPerfProbe.shared?.prefetched(frame: frameID, source: row.url, seconds: Self.now() - start, startedAt: start,
                                               outcome: outcome, transient: transient, decoder: decoder,
                                               message: stop.cancellationReason ?? message,
                                               claimed: stop.isClaimed)
            }
            do {
                try await Task.sleep(for: .milliseconds(150))
                // Wait only for canvas decodes, never the whole queue of GPU stock cards.
                while model.scheduler.snapshots.contains(where: { $0.job.kind.isCanvas && $0.job.decodesOriginal }) {
                    guard !stop.isCancelled, allowed() else { return }
                    try await Task.sleep(for: .milliseconds(20))
                }
                guard !stop.isCancelled, allowed() else { return }
                began = Self.now()
                let size = row.pixelSize ?? model.library.frame(anchor)?.originalSize ?? PixelSize(width: 1, height: 1)
                guard fits(size, preview: size.scaled(toLongEdge: model.settings.previewLongEdge)) else { record("memory"); return }
                let frame: LibraryFrame
                if let id = frameID, let kept = model.library.frame(id) { frame = kept }
                else {
                    // Header only (~60 ms for the measured ARW); no catalog adoption/save/history.
                    let probe = await Task.detached(priority: .background) { ImportService.probe(row.url) }.value
                    guard !Task.isCancelled, !stop.isCancelled else { record("cancelled"); return }
                    guard let probe, probe.isRAW else { record("unsupported"); return }
                    frame = ImportService(model: model).proxyFrame(probe); frameID = frame.id
                }
                guard !Task.isCancelled, !stop.isCancelled, allowed() else { record("cancelled"); return }
                guard let ask = model.darkroom.neighbourProxy(frame, showsFilmEdge: model.openSession(anchor)?.showsFilmEdge ?? false),
                      let proxy = ask.proxy else { record("unsupported"); return }
                if model.originals.copies.hasProxy(proxy.url) { record("cached"); return }
                guard fits(frame.originalSize, preview: frame.previewSize) else { record("memory"); return }
                let report = try await model.darkroom.prefetchProxy(ask, ticket: stop)
                // A valid atomic write may finish just as the user moves. Account for it without
                // publishing pixels or deleting a proxy the foreground may already be reading.
                if let event = report.proxy { model.originals.copies.noteProxy(event.url, bytes: event.bytes) }
                if stop.isCancelled || Task.isCancelled { record("cancelled", decoder: report.how) }
                else { record(report.proxy == nil ? "notWritten" : "ready", decoder: report.how) }
            } catch SpkEngine.ProxyPrefetchSkip.decodeBusy {
                record("busy")
            } catch {
                record(Task.isCancelled || stop.isCancelled ? "cancelled" : "failed", message: String(describing: error))
            }
        }
    }
    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
}
#endif

/// What the picture bar's Export takes on the Mac (the owner, 2026-10-26: the browser replaces the
/// filmstrip, so the browser is where a batch is chosen): the frames chosen in the browser, in its order;
/// with fewer than two, the open picture alone — one chosen is no batch, as the strip had it.
@MainActor
enum MacDevelopExport {
    static func ids(current: LibraryFrame.ID, model: AppServices) -> [LibraryFrame.ID] {
        plan(current: current, model: model).connectedIDs
    }

    static func plan(current: UUID, model: AppServices) -> FilmLabSourceExportPlan {
        let plan = plan(current: current, rows: MacLibraryUI.store(model).images, selection: MacLibraryBrowser.shared.selection, library: model.library)
        plan.log()
        return plan
    }

    static func ids(current: LibraryFrame.ID, rows: [MacImage], selection: Set<MacImage.ID>) -> [LibraryFrame.ID] {
        plan(current: current, rows: rows, selection: selection, library: FilmLabSourceStatus.shared.library).connectedIDs
    }

    private static func plan(current: UUID, rows: [MacImage], selection: Set<MacImage.ID>, library: FrameCatalog?) -> FilmLabSourceExportPlan {
        let chosen = rows.filter { selection.contains($0.id) }
        if chosen.count < 2 { return FilmLabSourceExportPlan(requested: [current], library: library) }
        return FilmLabSourceExportPlan(requested: chosen, library: library)
    }
}
