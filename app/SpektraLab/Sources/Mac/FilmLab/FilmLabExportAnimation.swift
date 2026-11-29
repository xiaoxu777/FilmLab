// FilmLabExportAnimation.swift — enlarger → flash → folder.
// Export owns the work; this consumer owns only timestamped presentation. One clock draws the stage;
// the deadline task commits landings even when the page is away. No interpolated SwiftUI stage state.

import SwiftUI
import UIKit

@MainActor
@Observable
final class FilmLabExportStage {
    static let shared = FilmLabExportStage()
    nonisolated static let space = "filmlab.export.page"
    var viewer: CGRect = .zero
    var tray: CGRect = .zero
    var trayGlobal: CGRect = .zero
    var current: LibraryFrame.ID?
    var pageCoordinates: FilmLabExportPageCoordinates?
    var curtainCoordinates: FilmLabExportCoordinateSpace?
    @ObservationIgnored weak var viewerSurface: FilmLabExportViewerSurface?
    @ObservationIgnored weak var curtainSurface: UIView?

    func curtainRect(_ windowRect: CGRect) -> CGRect? {
        guard let curtainSurface, let window = curtainSurface.window else { return nil }
        return curtainSurface.convert(windowRect, from: window)
    }

    func globalPicture(_ rect: CGRect, frameID: LibraryFrame.ID) -> CGRect? {
        guard let pageCoordinates, pageCoordinates.frameID == frameID else { return nil }
        return pageCoordinates.space.toGlobal(rect)
    }
    func swiftUICurtainRect(_ globalRect: CGRect) -> CGRect? {
        curtainCoordinates?.fromGlobal(globalRect)
    }

    func source(_ id: LibraryFrame.ID, library: FrameCatalog, model: AppServices) -> FilmLabExportShow.Source? {
        guard let kept = library.frame(id) else { return nil }
        let frame = MacShownFrame.of(kept, model: model)
        let session = model.openSession(id)
        let edit = id == current ? (session?.shownEdit ?? frame.edit) : frame.edit
        let aspect = CGFloat(DevelopedFrameView.shownAspect(frame: frame, edit: edit, model: model, developed: session?.developed))
        let rect = FilmLabExportGeometry.fit(in: viewer, aspect: aspect)
        let measured = viewerSurface.flatMap { $0.frameID == id ? $0.pictureInWindow : nil }
        let global = id == current ? globalPicture(rect, frameID: id) : nil
        return .init(frame: frame, rect: rect, viewer: viewer, tray: tray,
                     exposure: id == current && global != nil && !FilmLabExportPurposeUI.shared.previewing,
                     windowRect: measured, model: model, edit: edit, globalRect: global)
    }

}

enum FilmLabExportMotion {
    static let slow: Double = CommandLine.arguments.contains("--filmlab-motion-slow") || CommandLine.arguments.contains("--filmlab-export-slow") ? 4 : 1
    static func seconds(_ n: Double) -> Double { n * slow }
    static func fade(_ n: Double) -> Animation { .linear(duration: seconds(n)) }
    @MainActor static let freeze: Double? = FilmLabCheckArgs.value("--filmlab-export-freeze").flatMap(Double.init)
        .flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 / slow : nil }
}

/// One fixed-size raster for all appearances of a photo (positive, negative, easel, flight).
/// DevelopedFrameView owns the complete film canvas and print crop. Decode off the main thread, rasterise once
/// on it; moving/resizing the stage never changes this request or starts another thumbnail task.
@MainActor
@Observable
final class FilmLabExportThumbnail {
    private(set) var image: UIImage?
    init(frame: LibraryFrame, size: CGSize, model: AppServices? = nil, edit: FrameEdit? = nil) {
        let picture = Layer2Copies.shared.served(frame) ?? frame.shownDevelop?.picture ?? frame.picture
        let edge = max(size.width, size.height, 1)
        let scale = UIScreen.main.scale
        func raster() -> UIImage? {
            let renderer = ImageRenderer(content: Group {
                if let model {
                    // FrameView alone omits a not-yet-baked film canvas. Use the canvas's own surface
                    // and shown edit so the first moving copy carries the complete edge and print crop.
                    DevelopedFrameView(frame: frame, edit: edit, pointSize: edge)
                        .environment(model).environment(\.gamutProof, model.settings.canvasGamut)
                } else { FrameView(frame: frame, pointSize: edge, contentMode: .fit) }
            }.frame(width: max(size.width, 1), height: max(size.height, 1)))
            renderer.scale = scale
            return renderer.uiImage
        }
        if ThumbnailStore.shared.cachedAny(picture) != nil { image = raster() }
        else {
            Task { @MainActor [weak self] in
                // Cover a cropped source as well. FrameView uses this same cached bitmap for the final crop.
                let crop = frame.pictureGeometry.crop
                let zoom = min(4, 1 / max(min(crop.width, crop.height), 0.1))
                guard let px = PictureLoading.maxPixel(points: edge, scale: scale, zoom: zoom),
                      await PictureLoading.picture(picture, maxPixel: px) != nil else { return }
                self?.image = raster()
            }
        }
    }
}

@MainActor
@Observable
final class FilmLabExportShow {
    static let shared = FilmLabExportShow()

    struct Source {
        let frame: LibraryFrame
        let rect: CGRect
        let viewer: CGRect
        let tray: CGRect
        let exposure: Bool
        var thumbnail: FilmLabExportThumbnail?
        var windowRect: CGRect? = nil
        var model: AppServices? = nil
        var edit: FrameEdit? = nil
        var globalRect: CGRect? = nil
        var size: CGSize { rect.size }
        var edge: CGFloat { max(size.width, size.height, 1) }
    }
    struct Photo: Identifiable {
        let id: Int
        var source: Source?
        var progress = 0.0
        var received: Double
        var saved: Double?
        var failed: Double?
        var exposure: Double?
        var flash: Double?
        var off: Double?
        var flight: Double?
        var landed: Double?
        var silent = false
        var k = 1.0
    }

    private(set) var photos: [Int: Photo] = [:]
    private(set) var opening: Source?
    private(set) var activeID: Int?
    private(set) var flightID: Int?
    private(set) var previousID: Int?
    private(set) var landed = 0
    private(set) var total = 0
    private(set) var fraction = 0.0
    private(set) var running = false
    private(set) var clockFrozen = false
    private(set) var ready = false
    private(set) var stopped = false
    private(set) var problems: [MacExportRun.Line] = []
    private(set) var folder: URL?
    private(set) var demo = false
    private(set) var began = Date.now
    private(set) var stopAt: Double?
    private(set) var exitAt: Double?
    private(set) var checkAt: Double?
    private(set) var abortAt: Double?
    private(set) var bumps: [Double] = []
    private(set) var bumpAt: Double?
    private(set) var readyAt: Double?
    var calm = false
    private(set) var collapsedAt: Double?
    private(set) var curtainHidden = false
    private(set) var estimate = FilmLabExportProgress()
    var completed: Int {
        guard clockFrozen else { return terminals.count }
        return (frozenPhotos ?? photos).values.filter { min($0.saved ?? .infinity, $0.failed ?? .infinity) <= clock() }.count
    }
    func collapse() {
        guard collapsedAt == nil else { return }
        collapsedAt = clock()
        let token = generation
        collapseTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(FilmLabExportMotion.seconds(0.24))) } catch { return }
            guard let self, self.generation == token else { return }
            self.curtainHidden = true
        }
    }
    func updateEstimate(at date: Date = .now) {
        guard !clockFrozen else { return }
        estimate.update(at: date, total: total, completed: completed)
    }

    var hasRun: Bool { total > 0 }
    var identity: UUID { generation }
    func photo(_ id: Int) -> Photo? { (frozenPhotos ?? photos)[id] }
    var active: Photo? { activeID.flatMap { photo($0) } }
    var flying: Photo? { flightID.flatMap { photo($0) } }
    var previous: Photo? { previousID.flatMap { photo($0) } }
    var idle: Bool { !hasRun || ready }

    @ObservationIgnored private var frozenPhotos: [Int: Photo]?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var deadlineAt: Double?
    @ObservationIgnored private var collapseTask: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var stopSeen = false
    @ObservationIgnored private var finishedAt: Double?
    @ObservationIgnored private var nextAt = 0.0
    @ObservationIgnored private var lastLanding: Double?
    @ObservationIgnored private var filed: Set<Int> = []
    @ObservationIgnored private var terminals: Set<Int> = []
    @ObservationIgnored private var resolve: ((LibraryFrame.ID) -> Source?)?

    /// Design seconds; slowing the drawing never delays the exporter. Freeze affects this consumer only.
    func clock(_ date: Date = .now) -> Double {
        let t = max(0, date.timeIntervalSince(began) / FilmLabExportMotion.slow)
        return FilmLabExportMotion.freeze.map { min(t, $0) } ?? t
    }
    func begin(total: Int, folder: URL?, demo: Bool = false, at date: Date = .now, opening: Source? = nil) {
        reset()
        self.opening = opening.map(prepared)
        self.total = total; self.folder = folder; self.demo = demo; began = date
        estimate.begin(at: date)
        running = true
    }
    func reset() {
        cancelDeadline(); watcher?.cancel(); watcher = nil; collapseTask?.cancel(); collapseTask = nil
        collapsedAt = nil; curtainHidden = false; bumps = []; estimate = FilmLabExportProgress()
        generation = UUID(); stopSeen = false; finishedAt = nil; nextAt = 0
        photos = [:]; frozenPhotos = nil; opening = nil; activeID = nil; flightID = nil; previousID = nil
        landed = 0; total = 0; fraction = 0; running = false; clockFrozen = false; ready = false; stopped = false
        problems = []; folder = nil; demo = false; stopAt = nil; exitAt = nil; checkAt = nil
        abortAt = nil; bumpAt = nil; readyAt = nil; lastLanding = nil; filed = []; terminals = []
    }

    /// Each terminal is consumed once. Keep following while away: returning draws today's timestamps,
    /// rather than reconstructing a new fly-in from a stale view's onAppear.
    func follow(_ run: MacExportRun, source: @escaping (LibraryFrame.ID) -> Source?) {
        guard !demo else { return }
        resolve = source
        guard !run.lines.isEmpty else { if hasRun && !running { reset() }; return }
        if !hasRun {
            let date = run.lines.compactMap(\.began).min() ?? .now
            begin(total: run.lines.count, folder: run.folder, at: date)
            resolve = source
        }
        if run.stopping && !stopSeen { requestStop() }
        // Read every line: completion order can differ from input order. A cursor that stops at the
        // first running line hides concurrent completions and makes the wall-clock estimate wrong.
        let incoming = run.lines.filter { !terminals.contains($0.id) }
        for line in incoming {
            if case .waiting = line.state, line.id != 0 || photos[0] != nil { continue }
            accept(line, source: photos[line.id]?.source ?? line.frameID.flatMap(source), tracksInterval: false)
        }
        // Several concurrent completions may arrive in one observation. Their wall-clock order,
        // rather than their input order, defines the EMA samples.
        let observedAt = Date.now
        for line in incoming.filter(\.isEnded).sorted(by: {
            let a = $0.ended ?? observedAt, b = $1.ended ?? observedAt
            return a == b ? $0.id < $1.id : a < b
        }) {
            switch line.state {
            case .saved, .failed: estimate.completion(at: line.ended ?? observedAt)
            default: break
            }
        }
        // Prepare one neighbour, not every waiting frame on every progress tick.
        if let id = activeID, let next = run.lines.first(where: { $0.id == id + 1 }),
           photos[next.id] == nil, let source = next.frameID.flatMap(source) {
            photos[next.id] = Photo(id: next.id, source: prepared(source), received: .infinity)
        }
        updateEstimate()
        if !run.isRunning { finish() }
        if run.isRunning && watcher == nil {
            let token = generation
            watcher = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(25))
                    guard let self, self.generation == token, let resolver = self.resolve else { return }
                    self.follow(run, source: resolver)
                    if !run.isRunning { self.watcher = nil; return }
                }
            }
        }
    }

    func accept(_ line: MacExportRun.Line, source: Source?, tracksInterval: Bool = true) {
        let event = max(0, Date.now.timeIntervalSince(began) / FilmLabExportMotion.slow)
        let t = FilmLabExportMotion.freeze.map { min(event, $0) } ?? event
        if case .waiting = line.state {
            if line.id == 0, photos[0] == nil {
                photos[0] = Photo(id: 0, source: source.map(prepared), received: 0)
                advance(t)
            }
            return
        }
        if terminals.contains(line.id) { return }
        var photo = photos[line.id] ?? Photo(id: line.id, source: source, received: event)
        if photo.source == nil { photo.source = source }
        if photo.received == .infinity { photo.received = event }
        switch line.state {
        case .waiting: return
        case .running(let p):
            if FilmLabExportMotion.freeze.map({ event <= $0 }) ?? true { photo.progress = min(1, max(0, p.fraction)) }
        case .saved:
            // Real event time is retained even while the visual clock is frozen.
            photo.saved = event
            if tracksInterval { estimate.completion(at: line.ended ?? .now) }
            terminals.insert(line.id)
        case .failed, .leftOut:
            photo.failed = event
            if tracksInterval, case .failed = line.state { estimate.completion(at: line.ended ?? .now) }
            problems.append(line); terminals.insert(line.id)
        case .stopped:
            terminals.insert(line.id)
            if !stopSeen { requestStop() }
        }
        photos[line.id] = photo
        let work = photos.values.reduce(0.0) { $0 + (terminals.contains($1.id) ? 1 : $1.progress) }
        if FilmLabExportMotion.freeze.map({ event <= $0 }) ?? true {
            fraction = max(fraction, min(1, work / Double(max(total, 1))))
            if tracksInterval { updateEstimate() }
        }
        advance(t)
    }

    private func prepared(_ source: Source) -> Source {
        var s = source
        if s.thumbnail == nil { s.thumbnail = FilmLabExportThumbnail(frame: s.frame, size: s.size, model: s.model, edit: s.edit) }
        return s
    }

    func requestStop() {
        guard !stopSeen else { return }
        stopSeen = true; stopped = true; stopAt = max(0, Date.now.timeIntervalSince(began) / FilmLabExportMotion.slow)
        if let id = activeID, var p = photos[id] { p.off = stopAt; photos[id] = p }
        advance(clock())
    }
    func finish() {
        guard finishedAt == nil else { return }
        running = false; finishedAt = max(clock(), Date.now.timeIntervalSince(began) / FilmLabExportMotion.slow)
        if !calm, (finishedAt ?? .infinity) <= clock(), landed == 0, photos.values.allSatisfy({ $0.saved == nil }),
           photos.values.filter({ $0.received.isFinite }).allSatisfy({ ($0.failed ?? .infinity) < ($0.flash ?? .infinity) }) {
            activeID = nil; abortAt = finishedAt; exitAt = finishedAt; readyAt = (finishedAt ?? clock()) + 0.4
        }
        advance(clock())
    }

    private func file(_ id: Int, at t: Double, silent: Bool) {
        guard !filed.contains(id), var p = photos[id] else { return }
        filed.insert(id); landed += 1; p.landed = t; p.silent = silent; photos[id] = p
        lastLanding = t
        // Closely spaced landings cannot turn a fast producer into a vibrating folder.
        if bumpAt.map({ t - $0 >= 0.15 }) ?? true {
            bumpAt = t
            bumps = bumps.filter { t - $0 < 1.5 } + [t]
        }
    }

    /// Only event/deadline work lives here. Positions, fades and lighting are pure clock functions below.
    /// Every saved photo receives a carrier, sheet and landing, even if its thumbnail is unavailable.
    private func advance(_ t: Double) {
        guard hasRun, !ready, !clockFrozen else { cancelDeadline(); return }
        let freezesNow = FilmLabExportMotion.freeze.map { t >= $0 } ?? false
        if freezesNow { clockFrozen = true }
        defer { if freezesNow { frozenPhotos = photos } }
        if let id = flightID, let p = photos[id], let start = p.flight, t >= start + 0.34 * p.k {
            file(id, at: start + 0.34 * p.k, silent: false); flightID = nil
        }
        let saved = photos.values.filter { ($0.saved ?? .infinity) <= t && !filed.contains($0.id) }.sorted { $0.id < $1.id }
        if calm || stopSeen {
            for p in saved where p.id != flightID { file(p.id, at: t, silent: true) }
        }
        // Never silently discard a backlog. Only active/next/previous and one flying print are drawn;
        // queued records cost no views, and catch-up changes tempo rather than skipping photographs.
        if stopSeen {
            if let at = stopAt, t >= at + 0.2 { activeID = nil }
        } else if calm {
            activeID = nil
        } else if abortAt == nil {
            if let id = activeID, var p = photos[id], let flash = p.flash {
                if let fail = p.failed, fail <= t {
                    p.off = fail
                    if t >= fail + 0.56 { previousID = id; activeID = nil; nextAt = fail + 0.56 }
                } else if let save = p.saved, save <= t {
                    let minimum = flash + 0.4 * p.k
                    let off = max(minimum, save > minimum ? save + 0.16 * p.k : minimum)
                    p.off = off
                    let launch = off + (total == 1 ? 0.02 : 0) * p.k
                    if t >= launch, flightID == nil {
                        // A delayed main-actor wake must not backdate an entire flight out of visibility.
                        p.flight = t; flightID = id; previousID = id; activeID = nil; nextAt = t
                    }
                }
                photos[id] = p
            }
            if activeID == nil, exitAt == nil {
                let candidate = photos.values.filter {
                    $0.received <= t && $0.exposure == nil && !filed.contains($0.id)
                }.min { $0.id < $1.id }
                if var p = candidate, t >= nextAt {
                    let first = !photos.values.contains { $0.exposure != nil }
                    p.k = saved.count > 2 ? 0.12 : p.id < 3 ? 1 : p.id < 9 ? 0.75 : 0.55
                    if let source = p.source { p.source = prepared(source) }
                    let start = max(t, nextAt, p.received)
                    p.exposure = first ? 0 : start
                    p.flash = first ? 0.46 : start + 0.3 * p.k
                    if first {
                        // Demo's viewer lift can be a different frame from the first selected negative.
                        if opening == nil { opening = p.source }
                        if let source = opening, let rect = source.windowRect {
                            Log.note(.export, "export lift geometry", ["window": String(describing: rect),
                                "curtain": curtainRectForLog(rect), "fit": String(describing: source.rect)])
                        }
                    }
                    if var next = photos[p.id + 1], let source = next.source, source.thumbnail == nil {
                        next.source = prepared(source); photos[next.id] = next
                    }
                    // A failed sheet before its flash must never light the lamp.
                    photos[p.id] = p; activeID = p.id
                }
            }
        }
        let pending = photos.values.contains { ($0.saved ?? .infinity) <= t && !filed.contains($0.id) }
        if let finish = finishedAt, finish <= t, activeID == nil, flightID == nil, !pending, exitAt == nil {
            let wholeFailure = landed == 0 && !stopped
            if calm { exitAt = t; readyAt = t + 0.4 }
            else if wholeFailure { abortAt = t; exitAt = t; readyAt = t + 0.4 }
            else {
                let last = max(lastLanding ?? t, stopAt.map { $0 + 0.2 } ?? 0)
                if !stopped && landed > 0 { checkAt = last }
                exitAt = stopped ? max(t, last) : last + (total == 1 ? 0.18 : 0.53)
                readyAt = (exitAt ?? t) + 0.85
            }
        }
        // Retain only visible neighbours/prints, plus the opening copy until the scrim has gone.
        let retained = Set([activeID, flightID, previousID, activeID.map { $0 + 1 }].compactMap { $0 })
        for id in filed where !retained.contains(id) && photos[id]?.source != nil { photos[id]?.source = nil }
        if let end = readyAt, t >= end { ready = true; opening = nil; cancelDeadline(); return }
        schedule(after: t)
    }

    private func curtainRectForLog(_ rect: CGRect) -> String {
        FilmLabExportStage.shared.curtainRect(rect).map { String(describing: $0) } ?? "not mounted"
    }

    private func cancelDeadline() {
        deadline?.cancel(); deadline = nil; deadlineAt = nil
    }

    private func schedule(after t: Double) {
        var times: [Double] = []
        if let freeze = FilmLabExportMotion.freeze, t < freeze { times.append(freeze) }
        if let p = flying, let a = p.flight { times.append(a + 0.34 * p.k) }
        if let p = active {
            if let f = p.failed { times.append(f + 0.56) }
            else if flightID == nil, let save = p.saved, let flash = p.flash {
                let minimum = flash + 0.4 * p.k
                times.append(max(minimum, save > minimum ? save + 0.16 * p.k : minimum) + (total == 1 ? 0.02 * p.k : 0))
            }
        }
        if let s = stopAt, activeID != nil { times.append(s + 0.2) }
        if let end = readyAt { times.append(end) }
        guard !clockFrozen, let at = times.min(),
              FilmLabExportMotion.freeze.map({ at <= $0 }) ?? true else { cancelDeadline(); return }
        // Progress does not move a saved photo's deadline. Replacing its task on every tick could
        // cancel the only wake-up, then drop it in the old 10-us near-deadline exclusion window.
        // A newly selected queued photo can already be due (especially after a failed sheet); wake
        // once to consume it, rather than filtering its past deadline away and stranding the batch.
        guard deadlineAt != at else { return }
        cancelDeadline()
        deadlineAt = at
        let token = generation
        deadline = Task { @MainActor [weak self] in
            guard let self, self.generation == token else { return }
            // Measure when this task actually starts, including any wait for the main actor.
            let remaining = FilmLabExportMotion.seconds(max(0, at - self.clock()))
            do { try await Task.sleep(for: .seconds(max(0.001, remaining))) } catch { return }
            guard !Task.isCancelled, self.generation == token, self.deadlineAt == at else { return }
            self.deadline = nil; self.deadlineAt = nil
            self.advance(self.clock())
        }
    }
}

/// Page-space geometry/source bridge. The window curtain owns all drawing and click interception.
@MainActor
struct FilmLabExportFlight: View {
    let current: LibraryFrame.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    static let calmCheck = CommandLine.arguments.contains("--filmlab-reduce-motion")
    private var show: FilmLabExportShow { .shared }
    private var run: MacExportRun { .shared }
    private var calm: Bool { reduceMotion || Self.calmCheck }
    var body: some View {
        GeometryReader { geo in
            let stage = FilmLabExportStage.shared
            // This overlay is attached outside the page's `.coordinateSpace(name:)` (PadDevelopPage), so a
            // `.named` lookup here falls back to `.global`. Its box is the page's box: same origin, page units.
            let rect = stage.viewer
            if let frame = library.frame(current) {
                let session = model.openSession(current)
                let aspect = CGFloat(DevelopedFrameView.shownAspect(frame: frame, edit: session?.shownEdit ?? frame.edit,
                                                                   model: model, developed: session?.developed))
                FilmLabExportViewerProbe(frameID: current, aspect: aspect)
                    .frame(width: max(0, rect.width), height: max(0, rect.height))
                    .position(x: rect.midX, y: rect.midY)
            }
        }
            .onGeometryChange(for: FilmLabExportPageCoordinates.self) { geo in
                // export5 (measured): `.named` here returned the global box (1376 wide, y 90.9), giving scale 1 and a
                // start ~85 pt too high. The page's own units are the overlay's size (interfaceScaled: 0.8 of global).
                .init(frameID: current, space: .init(local: CGRect(origin: .zero, size: geo.size),
                                                   global: geo.frame(in: .global)))
            } action: { FilmLabExportStage.shared.pageCoordinates = $0 }
            .onChange(of: run.lines, initial: true) { _, _ in follow() }
            .onChange(of: run.isRunning) { _, _ in follow() }
            .onChange(of: run.stopping) { _, _ in follow() }
            .onChange(of: calm, initial: true) { _, value in show.calm = value; follow() }
            .onAppear { FilmLabExportStage.shared.current = current; FilmLabExportCheck.source = source }
            .onChange(of: current) { _, value in
                FilmLabExportStage.shared.current = value; FilmLabExportCheck.source = source
            }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
    private func follow() { show.calm = calm; show.follow(run, source: source) }
    private func source(_ id: LibraryFrame.ID) -> FilmLabExportShow.Source? {
        FilmLabExportStage.shared.source(id, library: library, model: model)
    }

}

@MainActor
struct FilmLabExportPrintFace: View {
    let source: FilmLabExportShow.Source?
    var number = 1
    var negative = 0.0
    var body: some View {
        ZStack {
            if let image = source?.thumbnail?.image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                if negative > 0 {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                        .saturation(0.45).colorInvert().colorMultiply(Color(hex: 0xB08A62)).opacity(negative)
                }
            } else {
                Rectangle().fill(Color(hex: negative > 0 ? 0x4A2B14 : 0xDDD6C8))
                Text(String(number)).font(.system(size: 20, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: negative > 0 ? 0xB59366 : 0x776C5A))
            }
        }
        .frame(width: source?.size.width ?? 184, height: source?.size.height ?? 106)
        .animation(.linear(duration: 0.15), value: source?.thumbnail?.image != nil)
    }
}

// MARK: - pinned foot (fixed height, reserved folder slot)

@MainActor
struct FilmLabExportTray: View {
    private var show: FilmLabExportShow { .shared }
    var body: some View {
        HStack(spacing: 12) {
            Group {
                if show.ready, show.landed > 0, let folder = show.folder, !show.demo {
                    Button { UIApplication.shared.open(folder) } label: { icon }
                        .buttonStyle(.plain).accessibilityLabel(L("Show in Finder"))
                } else { icon.accessibilityHidden(true) }
            }
            .frame(width: 30, height: 24)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FilmLabExportStage.space)) } action: {
                FilmLabExportStage.shared.tray = $0
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                FilmLabExportStage.shared.trayGlobal = $0
            }
            ZStack(alignment: .topLeading) {
                Text(show.total == 1 ? L("Exporting print…") : "\(show.landed) / \(show.total)")
                    .font(Theme.Font.ui(15, .medium)).monospacedDigit().foregroundStyle(Theme.text)
                    .id(show.landed).transition(.opacity)
                    .opacity(show.ready ? 0 : 1).accessibilityHidden(show.ready)
                if show.ready { FilmLabExportDone().transition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 48, alignment: .topLeading)
            .offset(y: 14)
            // Foot cross-fades only. Stage trajectories are never SwiftUI animations.
            .animation(FilmLabExportMotion.fade(0.15), value: show.landed)
            .animation(FilmLabExportMotion.fade(0.15), value: show.ready)
        }
        .frame(height: 72)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("filmlab.export.tray")
    }
    private var icon: some View {
        FilmLabExportFolder(count: show.ready ? show.landed : 0, check: show.ready && !show.stopped && show.landed > 0 ? 1 : 0)
            .scaleEffect(0.25).frame(width: 30, height: 24)
            .opacity(show.ready && show.landed > 0 ? 1 : 0.35)
            .animation(FilmLabExportMotion.fade(0.15), value: show.ready)
    }
}

@MainActor
struct FilmLabExportDone: View {
    private var show: FilmLabExportShow { .shared }
    private var run: MacExportRun { .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if show.problems.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { title.fixedSize(); reveal }
                    VStack(alignment: .leading, spacing: 4) { title; reveal }
                }
            } else {
                HStack(spacing: 4) { title; reveal }
                // The fixed result area has two lines: summary and reason. Keep all details available on hover
                // without expanding the foot or letting another reason displace the folder.
                Text(problemText).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.danger)
                    .lineLimit(1).truncationMode(.middle).help(problemText)
            }
        }
        .font(Theme.Font.ui(15, .medium))
        .foregroundStyle(Theme.text)
        .task {
            guard !show.stopped, show.problems.isEmpty else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, !show.running, !run.isRunning else { return }
            withAnimation(FilmLabExportMotion.fade(0.25)) { run.reset(); show.reset() }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if show.stopped || !show.problems.isEmpty {
                withAnimation(FilmLabExportMotion.fade(0.2)) { run.reset(); show.reset() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.done")
    }
    private var title: some View {
        Text(titleText).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
    }
    @ViewBuilder private var reveal: some View {
        if let folder = show.folder, show.landed > 0, !show.demo {
            HStack(spacing: 4) {
                Text("·").foregroundStyle(Theme.dim)
                Button { UIApplication.shared.open(folder) } label: { Text(L("Show in Finder")) }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("filmlab.export.reveal")
            }
            .fixedSize()
        }
    }
    private var problemText: String {
        show.problems.map { $0.name + Fmt.dot + L(shown: $0.problem ?? "") }.joined(separator: Fmt.dot)
    }
    private var titleText: String {
        let n = show.landed, problems = show.problems.count
        let saved = n == 1 ? L("1 photo exported") : L("\(n) photos exported")
        if show.stopped { return L("Stopped") + Fmt.dot + saved }
        if problems == 0 { return saved }
        return n == 0 ? L("\(problems) not exported") : L("\(n) saved") + Fmt.dot + L("\(problems) not exported")
    }
}

// MARK: - launch checks (kept in this owned source so no project or page-host edit is needed)

@MainActor
enum FilmLabExportCheck {
    static var source: ((LibraryFrame.ID) -> FilmLabExportShow.Source?)?
    private static var started = false
    private static var launchTask: Task<Void, Never>?
    private static var task: Task<Void, Never>?

    /// Wait for the real store, make the strip's frames, then select them as command-clicks would. No export opens
    /// the viewer or changes the pipeline. The caller waits for this before resolving the footer's batch IDs.
    static func launch(model: AppServices, current: LibraryFrame.ID?, go: @escaping @MainActor ([LibraryFrame.ID]?) -> Void) {
        let args = CommandLine.arguments
        let demo = args.firstIndex(of: "--filmlab-export-demo").flatMap { i in i + 1 < args.count ? Int(args[i + 1]) : nil }
        let choose = FilmLabCheckArgs.value("--filmlab-choose").flatMap(Int.init) ?? demo
        let demoIndex = args.firstIndex(of: "--filmlab-export-demo")
        guard choose != nil || demoIndex != nil || FilmLabCheckArgs.value("--filmlab-export-go") != nil else { return }
        guard !started else { return }
        started = true
        // The selection can replace the footer's frame identity. Its .task must not cancel the launch halfway
        // through making frames or waiting to press Export.
        launchTask = Task { await prepare(model: model, current: current, choose: choose, demoIndex: demoIndex, go: go) }
    }

    private static func prepare(model: AppServices, current: LibraryFrame.ID?, choose: Int?, demoIndex: Int?,
                                go: @escaping @MainActor ([LibraryFrame.ID]?) -> Void) async {
        let args = CommandLine.arguments
        let store = MacLibraryUI.store(model)
        var chosenIDs: [LibraryFrame.ID]?
        while store.images.isEmpty && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { started = false; return }
        if let choose, choose > 0 {
            while store.hasMore && store.images.count < choose && !Task.isCancelled { await store.loadMore() }
            let rows = Array(FilmLabRollFilterState.shared.apply(store.images, library: model.library).prefix(choose))
            if let catalog = store as? CatalogSourcesStore {
                if let made = try? await catalog.frames(for: rows.map(\.id)) {
                    chosenIDs = rows.compactMap { made.frames[$0.id] }
                }
            } else {
                chosenIDs = rows.compactMap { $0.develop?.frameID }
            }
            let browser = MacLibraryBrowser.shared
            for (i, row) in rows.enumerated() { browser.click(row.id, command: i > 0, shift: false, in: rows) }
            browser.scrollTarget = rows.first?.id
        }
        // A separate turn lets the footer receive frameIDs after the selection / frame index refresh.
        await Task.yield()
        if let i = demoIndex, i + 2 < args.count, let count = Int(args[i + 1]), count > 0,
           let seconds = Double(args[i + 2]), seconds.isFinite, seconds >= 0 {
            let rows = FilmLabRollFilterState.shared.apply(store.images, library: model.library)
            var ids = chosenIDs ?? rows.compactMap { $0.develop?.frameID }.filter { model.library.frame($0) != nil }
            // Demo uses the real selected project frames prepared above, never ExportService. Missing
            // preview pixels become numbered negatives; they do not remove a batch event.
            if ids.isEmpty, let current, model.library.frame(current) != nil { ids = [current] }
            guard !ids.isEmpty else { return }
            task = Task { await demo(count: count, seconds: seconds, ids: ids, model: model) }
        } else if let wait = FilmLabCheckArgs.value("--filmlab-export-go").flatMap(Double.init),
                  wait.isFinite, wait >= 0, FilmLabCheckArgs.value("--filmlab-export-folder") != nil, !FilmLabCheckArgs.exportWent {
            FilmLabCheckArgs.exportWent = true
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            go(chosenIDs)
        }
    }

    static func stop() {
        let show = FilmLabExportShow.shared
        guard show.demo else { return }
        task?.cancel(); show.requestStop(); show.finish()
    }

    private static func settledViewer(_ preferred: LibraryFrame.ID?, model: AppServices) async -> FilmLabExportShow.Source? {
        let stage = FilmLabExportStage.shared
        let deadline = CACurrentMediaTime() + 6
        var readiness = FilmLabExportViewerReadiness()
        var opening: FilmLabExportShow.Source?
        while !Task.isCancelled && CACurrentMediaTime() < deadline {
            // A batch selection does not navigate the open viewer. Only a single-photo demo
            // waits for its selected first frame; a batch follows whichever frame is actually shown.
            let id = preferred ?? stage.current
            let surface = stage.viewerSurface
            let matching = id != nil && stage.current == id && surface?.frameID == id
            let rect = surface?.pictureInWindow
            var candidate = id.flatMap { source?($0) }
            let picture = candidate.map { Layer2Copies.shared.served($0.frame) ?? $0.frame.shownDevelop?.picture ?? $0.frame.picture }
            let pixels = picture.flatMap { ThumbnailStore.shared.cachedAny($0) } != nil
            let stamp = picture.map { "\(String(describing: id))|\($0)|\(candidate?.frame.shownDevelop?.stamp ?? "")" }
            switch readiness.observe(matching: matching, pixelsReady: pixels, rect: candidate?.globalRect, stamp: stamp, at: CACurrentMediaTime()) {
            case .needsPresentation:
                guard deadline - CACurrentMediaTime() >= 2 else { break }
                if let source = candidate {
                    candidate?.thumbnail = FilmLabExportThumbnail(frame: source.frame, size: source.size, model: model, edit: source.edit)
                }
                opening = candidate
                // The fence has a two-second timeout. Do not enter it when it could exceed the cap.
                if deadline - CACurrentMediaTime() >= 2,
                   await FilmLabExportDisplayFence.wait() { readiness.presented(at: CACurrentMediaTime()) }
            case .ready:
                if opening?.thumbnail?.image != nil {
                    opening?.windowRect = rect
                    opening?.globalRect = candidate?.globalRect
                    if CommandLine.arguments.contains("--filmlab-export-rect-log"), let s = surface, let w = s.window {
                        let c = stage.curtainSurface
                        let page = stage.pageCoordinates?.space
                        let curtain = stage.curtainCoordinates
                        let nativeCurtain = c.map { $0.convert($0.bounds, to: w) }
                        let oldStart = rect.flatMap { stage.curtainRect($0) }
                        let newStart = opening?.globalRect.flatMap { stage.swiftUICurtainRect($0) }
                        // Diagnostic only: put the new local rect in the old log's UIKit-window units.
                        // The flight itself uses newStart directly; it never reads a UIView position.
                        let newWindow = newStart.flatMap { r in
                            curtain.flatMap { space in nativeCurtain.flatMap { FilmLabExportGeometry.map(r, from: space.local, to: $0) } }
                        }
                        let deltaY = newWindow.flatMap { r in rect.map { r.minY - $0.minY } }
                        FileHandle.standardError.write(Data("export5 rect: picture \(String(describing: rect)) surface \(s.convert(s.bounds, to: w)) curtain \(String(describing: nativeCurtain)) toCurtain \(String(describing: oldStart)) viewer \(stage.viewer) window \(w.bounds) safe \(w.safeAreaInsets) pageNamed \(String(describing: page?.local)) pageGlobal \(String(describing: page?.global)) curtainGlobal \(String(describing: curtain?.global)) curtainLocal \(String(describing: curtain?.local)) pageScale \(String(describing: page?.toGlobalScale)) globalToCurtainScale \(String(describing: curtain?.toGlobalScale.map { 1 / $0 })) computedGlobal \(String(describing: opening?.globalRect)) computedStart \(String(describing: newStart)) computedWindow \(String(describing: newWindow)) oldToNewY \(String(describing: deltaY))\n".utf8))
                    }
                    return opening
                }
            case .waiting: break
            }
            do { try await Task.sleep(for: .seconds(min(0.025, max(0, deadline - CACurrentMediaTime())))) } catch { return nil }
        }
        guard !Task.isCancelled else { return nil }
        Log.note(.export, "export demo viewer wait capped", [:])
        return stage.current.flatMap { source?($0) }
    }

    private static func demo(count: Int, seconds: Double, ids: [LibraryFrame.ID], model: AppServices) async {
        let show = FilmLabExportShow.shared
        let fail = (FilmLabCheckArgs.value("--filmlab-export-demo-fail") ?? FilmLabCheckArgs.value("-demo-fail")).flatMap(Int.init)
        let stopAt = (FilmLabCheckArgs.value("--filmlab-export-demo-stop") ?? FilmLabCheckArgs.value("-demo-stop")).flatMap(Int.init)
        guard let first = ids.first else { return }
        let opening = await settledViewer(count == 1 ? first : nil, model: model)
        guard !Task.isCancelled else { return }
        let firstPhoto = opening.flatMap { $0.frame.id == first ? $0 : nil } ?? source?(first)
        show.begin(total: count, folder: nil, demo: true, opening: opening)
        show.accept(.init(id: 0, frameID: first, name: model.library.frame(first)?.fileName ?? "", state: .waiting("")), source: firstPhoto)
        // First layout of the folder slot is caused by begin(), not by the check's wall clock.
        while FilmLabExportStage.shared.tray.width <= 1 && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
        // SECONDS is the whole batch's render budget, including repeated library pictures. Use
        // absolute monotonic deadlines: 25-ms sleeps plus a busy main actor must not stretch every
        // photo's render (formerly N * SECONDS, with all scheduling delays added to every tick).
        let clock = ContinuousClock()
        let began = clock.now
        let perPhoto = seconds / Double(count)
        for index in 0..<count {
            guard !Task.isCancelled else { return }
            let id = ids[index % ids.count]
            let photo = index == 0 ? firstPhoto : source?(id)
            // The batch index identifies the event; a repeated library ID only supplies the pixels.
            var line = MacExportRun.Line(id: index, frameID: id, name: model.library.frame(id)?.fileName ?? "", state: .waiting(""))
            let start = began.advanced(by: .seconds(Double(index) * perPhoto))
            let end = began.advanced(by: .seconds(Double(index + 1) * perPhoto))
            while true {
                guard !Task.isCancelled else { return }
                let elapsed = start.duration(to: clock.now).components
                let age = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let fraction = perPhoto > 0 ? min(1, max(0, age / perPhoto)) : 1
                line.state = .running(RenderProgress(stage: .save, fraction: fraction))
                show.accept(line, source: photo)
                if stopAt == index + 1 && fraction >= 0.5 { stop(); return }
                if fraction >= 1 { break }
                let wake = min(end, clock.now.advanced(by: .milliseconds(25)))
                do { try await clock.sleep(until: wake) } catch { return }
            }
            line.state = fail == index + 1 ? .failed(L("Could not develop")) : .saved(URL(fileURLWithPath: "/filmlab-animation-demo/\(index).jpg"))
            show.accept(line, source: photo)
            await Task.yield()
        }
        show.finish()
    }
}
