// The producer reports facts. Only the presentation owns a top sheet, its neighbour and two flights.
import SwiftUI
import UIKit

@MainActor @Observable
final class FilmLabExportShow {
    static let shared = FilmLabExportShow()
    typealias Beat = FilmLabExportBeat
    struct Source: Sendable {
        let frame: LibraryFrame
        let picture: PictureRef
        let bodySeed: Int
        let geometry: any FilmGeometrySource
        let gamut: CanvasGamut
        let edit: FrameEdit
    }
    struct Flight: Identifiable {
        let print: FilmLabExportPrint
        let start: Double
        let fade: Bool
        let filed: Bool
        var stillAt: Double?
        var id: Int { print.id }
        var duration: Double {
            if let stillAt { return stillAt - start + Beat.fade }
            return fade ? Beat.fade : Beat.lift + Beat.travel
        }
    }

    private(set) var identity = UUID()
    private(set) var total = 0
    private(set) var written = 0
    private(set) var completed = 0
    private(set) var fraction = 0.0
    private(set) var problemText = ""
    private(set) var failureCount = 0
    private(set) var problems: [MacExportRun.Line] = []
    private(set) var estimate = FilmLabExportProgress()
    private(set) var running = false
    private(set) var stopped = false
    private(set) var ready = false
    private(set) var curtainHidden = false
    private(set) var exiting = false
    private(set) var clockFrozen = false
    private(set) var demo = false
    private(set) var folder: URL?
    private(set) var inheritedDim = 0.0
    private(set) var began: Date?
    private(set) var collapsedAt: Double?
    private(set) var endRampAt: Double?
    private(set) var endAt: Double?
    private(set) var exitAt: Double?
    private(set) var top: FilmLabExportPrint?
    private(set) var under: FilmLabExportPrint?
    private(set) var flights: [Flight] = []
    private(set) var filed = 0
    private(set) var landedAt: Double?
    private(set) var lastFlapLanding: Double?
    private(set) var topID = 0
    private(set) var calm = false
    private var aspectFrom: CGFloat = 1
    private var aspectTo: CGFloat = 1
    private var aspectAt = 0.0
    var hasRun: Bool { FilmLabExportOptions.animation ? total > 0 : !MacExportRun.shared.lines.isEmpty }
    var up: Bool { began != nil && !curtainHidden && !ready && !exiting && collapsedAt == nil }
    var edgeCount: Int {
        if let stoppedEdges { return stoppedEdges }
        guard running, completed < total, !stopped else { return 0 }
        let waiting = total - completed - missingUnfinished
        let future = waiting - (terminals.contains(topID) ? 0 : 1)
        return min(3, max(0, future) + (standbySave == nil ? 0 : 1))
    }

    private var stoppedEdges: Int?
    @ObservationIgnored private var background = false
    @ObservationIgnored private var source: ((Int) -> Source?)?
    @ObservationIgnored private var terminals: Set<Int> = []
    @ObservationIgnored private var successes: Set<Int> = []
    @ObservationIgnored private var omitted: Set<Int> = []
    @ObservationIgnored private var standbySave: Int?
    @ObservationIgnored private var firstPending = 0
    @ObservationIgnored private var missingUnfinished = 0
    @ObservationIgnored private var decoding: Task<Void, Never>?
    @ObservationIgnored private var loadingID: Int?
    @ObservationIgnored private var box = CGSize.zero
    @ObservationIgnored private var scale: CGFloat = 1
    @ObservationIgnored private var firstPrintDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var installed: Int?
    @ObservationIgnored private var mountedAt = 0.0
    @ObservationIgnored private var lastLaunch = -Double.infinity
    @ObservationIgnored private var rampLogged = false
    @ObservationIgnored private var roomOff = false
    @ObservationIgnored private var dimGone = false
    @ObservationIgnored private var offLogged = false
    @ObservationIgnored private var freezeAt: Double?
    @ObservationIgnored private var releasedFreeze = false
    @ObservationIgnored private var clockOffset = 0.0
    @ObservationIgnored private var hoveredButton: FilmLabExportAction?
    @ObservationIgnored private var lastETA = Date.distantPast

    func clock(_ date: Date = .now) -> Double {
        if clockFrozen, let freezeAt { return freezeAt }
        guard let began else { return 0 }
        return min(freezeAt ?? .infinity, max(0, date.timeIntervalSince(began) / FilmLabExportMotion.slow - clockOffset))
    }

    /// 收起 clears the group first, then lifts the dim, so the returning window never shows through it.
    private var dimDownAt: Double? { collapsedAt.map { $0 + Beat.clear } ?? exitAt }
    func dim(at t: Double) -> Double {
        let up = Beat.ease(min(t, collapsedAt ?? t), Beat.ramp)
        let down = dimDownAt.map { Beat.ease(t - $0, Beat.ramp) } ?? 0
        return (inheritedDim + (1 - inheritedDim) * up) * (1 - down)
    }

    func reset(logBatch: Bool = true) {
        // The footer resets synchronously just before starting the next writer. Keep the dim
        // across that handoff and the first decode; the live viewer must never flash through.
        if began != nil { inheritedDim = ready || curtainHidden ? 0 : dim(at: clock()) }
        else if logBatch { inheritedDim = 0 }
        if began != nil && !offLogged { flights = []; logOff() }
        if logBatch { FilmLabExportTimeLog.resetBatch() }
        decoding?.cancel(); decoding = nil; loadingID = nil; source = nil
        identity = UUID(); total = 0; written = 0; completed = 0; fraction = 0
        problemText = ""; failureCount = 0; problems = []; estimate = .init(); running = false; stopped = false; ready = false
        curtainHidden = false; exiting = false; clockFrozen = false; demo = false; folder = nil
        began = nil; collapsedAt = nil; endRampAt = nil; endAt = nil; stoppedEdges = nil; exitAt = nil
        top = nil; under = nil; flights = []; filed = 0; landedAt = nil; lastFlapLanding = nil
        topID = 0; terminals = []; successes = []; omitted = []; standbySave = nil; firstPending = 0; missingUnfinished = 0
        firstPrintDeadline = nil; installed = nil; lastLaunch = -.infinity; rampLogged = false; offLogged = false; roomOff = false; dimGone = false
        clockOffset = 0; releasedFreeze = false; freezeAt = FilmLabExportMotion.freeze; hoveredButton = nil; lastETA = .distantPast
    }

    func begin(total: Int, folder: URL?, demo: Bool = false, source: @escaping (Int) -> Source?) {
        reset(logBatch: false)
        self.total = total; self.folder = folder; self.demo = demo; self.source = background ? nil : source
        running = true; curtainHidden = background
    }

    func follow(_ run: MacExportRun, includeFinished: Bool, source lookup: @escaping (LibraryFrame.ID) -> Source?) {
        guard FilmLabExportOptions.animation, !demo else { return }
        if run.lines.isEmpty { if hasRun { reset() }; return }
        if !hasRun {
            guard run.isRunning || includeFinished else { return }
            let ids = run.lines.map(\.frameID)
            begin(total: ids.count, folder: run.folder) { ids[$0].flatMap(lookup) }
        }
        guard running, !clockFrozen else { return }
        if run.stopping { requestStop() }
        let arrivals = run.lines.filter { $0.isEnded && !terminals.contains($0.id) }
        for line in arrivals.sorted(by: {
            let a = $0.ended ?? .distantPast, b = $1.ended ?? .distantPast
            return a == b ? $0.id < $1.id : a < b
        }) { accept(line) }
        fraction = max(fraction, run.fraction)
        if !run.isRunning { finish() }
    }

    func accept(_ line: MacExportRun.Line) {
        guard !clockFrozen, !terminals.contains(line.id) else { return }
        if case .running(let p) = line.state {
            if demo { fraction = max(fraction, (Double(completed) + p.fraction) / Double(total)) }
            return
        }
        guard line.isEnded else { return }
        if case .stopped = line.state { requestStop() }
        if omitted.contains(line.id) { missingUnfinished -= 1 }
        terminals.insert(line.id); completed += 1
        // A photo the owner stopped is not a fault: the summary says how many were written.
        if case .stopped = line.state {} else if let reason = line.problem {
            problems.append(line)
            if !problemText.isEmpty { problemText += Fmt.dot }
            problemText += line.name + Fmt.dot + L(shown: reason)
        }
        switch line.state {
        case .saved(let url):
            successes.insert(line.id); written += 1
            if line.id != topID && !omitted.contains(line.id) { standbySave = line.id }
            if folder == nil { folder = url.deletingLastPathComponent() }
            estimate.completion(at: line.ended ?? .now)
        case .failed, .leftOut:
            failureCount += 1
            omitted.insert(line.id)
            if case .failed = line.state { estimate.completion(at: line.ended ?? .now) }
        default: break
        }
        advanceCursor()
        fraction = max(fraction, Double(completed) / Double(total))
    }

    func configure(box: CGSize, scale: CGFloat) { self.box = box; self.scale = scale }
    /// The folder stands beside the widest print so far: it may step aside once, smoothly, never back.
    func stackAspect(at t: Double) -> CGFloat {
        aspectFrom + (aspectTo - aspectFrom) * CGFloat(calm ? Beat.ease(t - aspectAt, 0.01) : Beat.ease(t - aspectAt, 0.5))
    }
    private func widen(_ print: FilmLabExportPrint, at t: Double) {
        guard began != nil else { aspectFrom = print.aspect; aspectTo = print.aspect; aspectAt = 0; return }
        guard print.aspect > aspectTo + 0.005 else { return }
        aspectFrom = stackAspect(at: t); aspectTo = print.aspect; aspectAt = t
    }
    func mounted(_ id: Int) { if under?.id == id { installed = id; mountedAt = clock() } }
    func setCalm(_ value: Bool) {
        guard value != calm else { return }
        calm = value
        if value {
            let t = clock()
            // Keep a travelling sheet where it was when motion was turned off. It dissolves
            // there once, even if the setting changes back before that dissolve finishes.
            for i in flights.indices where !flights[i].fade && flights[i].stillAt == nil { flights[i].stillAt = t }
            lastFlapLanding = nil
        }
    }
    func requestStop() {
        guard !stopped, running else { return }
        if clockFrozen { releaseFreeze() }
        stoppedEdges = edgeCount; stopped = true
    }
    func finish() {
        guard running, !clockFrozen else { return }
        running = false
        if curtainHidden { ready = true; releaseStack() }
        else if top == nil && began == nil {
            // Give a cold single print one opening ramp's worth of time to arrive. A missing
            // geometry report or a blocked volume must not hold the result indefinitely.
            firstPrintDeadline = .now.advanced(by: .seconds(Beat.ramp))
        }
        FilmLabExportTimeLog.animation("show-finished")
    }

    // A named freeze is relative to the actual decode/save/landing, even on a cold library.
    private func pin(_ name: String, _ t: Double) {
        guard !releasedFreeze, freezeAt == nil, FilmLabExportMotion.freezeName == name else { return }
        freezeAt = t
    }
    private func releaseFreeze() {
        guard freezeAt != nil else { return }
        if let began { clockOffset = max(0, Date.now.timeIntervalSince(began) / FilmLabExportMotion.slow - clock()) }
        freezeAt = nil; releasedFreeze = true; clockFrozen = false
    }
    private func log(_ event: String) {
        guard FilmLabExportOptions.timeLog else { return }
        let epoch = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Date.now.timeIntervalSince1970)
        FileHandle.standardError.write(Data("EXPORT-STAGE \(epoch) \(event) inflight=\(flights.filter { $0.filed && !$0.fade }.count)\n".utf8))
    }
    private func logOff() {
        guard !offLogged else { return }
        offLogged = true; log("stage-off")
    }

    func setBackground(_ value: Bool) {
        background = value
        guard value, hasRun, !ready, !curtainHidden else { return }
        // A background scene need not wake for a sheet, hover, or animation deadline.
        curtainHidden = true; clockFrozen = false; hoveredButton = nil; releaseStack(); flights = []; logOff()
        if !running { ready = true }
    }

    private func startEndRamp(_ t: Double) {
        guard endRampAt == nil else { return }
        endRampAt = t; log("end-ramp-start")
    }
    func collapse() {
        guard up, endAt == nil else { return }
        releaseFreeze()
        let t = clock()
        collapsedAt = t; startEndRamp(t); log("dim-out-start")
    }
    func dismissEnd() {
        guard up, endAt != nil else { return }
        releaseFreeze()
        exitAt = clock(); exiting = true; log("dim-out-start")
    }
    func hover(_ entered: Bool, over button: FilmLabExportAction) {
        if entered { hoveredButton = button }
        else if hoveredButton == button { hoveredButton = nil }
    }
    func clearHover() { hoveredButton = nil }

    /// At most one background request. Repeated progress callbacks never queue thumbnail work.
    private func load(_ id: Int, asTop: Bool) {
        guard loadingID != id, box.width > 1, box.height > 1 else { return }
        decoding?.cancel()
        guard let src = source?(id) else {
            loadingID = nil
            unavailable(id)
            return
        }
        loadingID = id
        let token = identity, size = box, pixelScale = scale
        decoding = Task(priority: .utility) { @MainActor [weak self] in
            let print = await FilmLabExportRaster.shared.load(id: id, source: src, box: size, scale: pixelScale)
            guard let self, !Task.isCancelled, identity == token else { return }
            decoding = nil; loadingID = nil
            guard !clockFrozen, !curtainHidden, (asTop ? topID : nextID()) == id else { return }
            if let print {
                if asTop { top = print; widen(print, at: clock()) } else { installed = nil; under = print }
            } else { unavailable(id) }
        }
    }

    private func advanceCursor() {
        while firstPending < total && (terminals.contains(firstPending) || omitted.contains(firstPending)) {
            firstPending += 1
        }
    }

    private func unavailable(_ id: Int) {
        if omitted.insert(id).inserted && !terminals.contains(id) { missingUnfinished += 1 }
        if standbySave == id { standbySave = nil }
        advanceCursor()
    }

    private func nextID() -> Int {
        if let standbySave, standbySave != topID { return standbySave }
        var id = firstPending
        while id < total && (id == topID || terminals.contains(id) || omitted.contains(id)) { id += 1 }
        return id
    }
    private func startStage() {
        began = .now; log("stage-on"); pin("start", 0.45)
    }

    /// The view's cancellable task calls this on its own clock, even when a slow producer has
    /// nothing to report. It never sleeps, decodes or drives the writer from a run callback.
    func tick() {
        guard total > 0, !ready, !clockFrozen, !curtainHidden else { return }
        if top == nil, let deadline = firstPrintDeadline, ContinuousClock.now >= deadline {
            releaseStack(); topID = total; firstPrintDeadline = nil
        }
        if top == nil && topID < total && collapsedAt == nil && endAt == nil {
            while topID < total && omitted.contains(topID) { topID += 1 }
            if standbySave == topID { standbySave = nil }
            if topID < total && !stopped { load(topID, asTop: true) }
        }
        if began == nil {
            guard top != nil || stopped || topID >= total else { return }
            startStage()
        }
        let t = clock()
        if Date.now.timeIntervalSince(lastETA) >= 1 {
            lastETA = .now; estimate.update(at: lastETA, total: total, completed: completed)
        }
        if !rampLogged && (collapsedAt ?? .infinity) >= Beat.settled && t >= Beat.settled {
            rampLogged = true; log("ramp-end")
        }
        if t >= Beat.settled && written >= max(1, total / 2) && written < total { pin("midway", t) }
        for f in flights where t >= f.start + f.duration {
            flights.removeAll { $0.id == f.id }
            if f.filed {
                filed += 1; landedAt = t
                if !f.fade && f.stillAt == nil && !calm { lastFlapLanding = t }
                log("land \(f.id + 1)")
                pin("settled", t + 0.51)
            }
        }
        if let at = endRampAt, !roomOff, t >= at + Beat.ramp {
            roomOff = true; log("end-ramp-end")
        }
        if let at = dimDownAt, !dimGone, t >= at + Beat.ramp {
            dimGone = true; log("dim-gone"); FilmLabExportTimeLog.animation("dim-gone")
        }
        if let c = collapsedAt {
            if t >= c + Beat.clear + Beat.ramp {
                curtainHidden = true; releaseStack(); flights = []; logOff()
                if !running { ready = true }
            }
        } else if endAt == nil {
            advanceStack(t)
            if !running && (top == nil || stopped) && t >= Beat.settled {
                // No top after a cold start, or an unfiled stopped stack: fade the stack in place.
                startEndRamp(t)
                if flights.isEmpty {
                    endAt = t; pin(stopped ? "stopped" : "end", t + 1.0)
                }
            }
        } else if let endAt {
            if hoveredButton != .done && hoveredButton != .reveal && exitAt == nil && t >= endAt + Beat.ramp + Beat.hold { dismissEnd() }
            if let exitAt, t >= exitAt + Beat.ramp + (calm || written == 0 ? 0 : Beat.home) {
                ready = true; releaseStack(); logOff(); FilmLabExportTimeLog.animation("show-ready")
            }
        }
        if let freezeAt, t >= freezeAt { clockFrozen = true }
    }

    private func releaseStack() {
        decoding?.cancel(); decoding = nil; loadingID = nil
        top = nil; under = nil; source = nil; firstPrintDeadline = nil
    }

    private func advanceStack(_ t: Double) {
        guard let top, !stopped else { return }
        let final = !running || completed == total
        let next = nextID()
        if !final && next < total && under?.id != next { load(next, asTop: false) }
        // The first sheet waits for the lamp (`Beat.exposed`); with motion reduced the light is constant and nothing waits.
        guard (terminals.contains(top.id) || !running), t >= (calm ? Beat.settled : Beat.exposed),
              t - lastLaunch >= Beat.spacing, flights.count < 2 else { return }
        // Never expose an empty placeholder. A mounted under-sheet has already been decoded,
        // metered and inserted behind the top. Completed backlogs only choose its hidden pixels.
        if !final && next < total && (under?.id != next || installed != next || t - mountedAt < 1.0 / 30) { return }
        // A high-index concurrent save can finish before earlier workers. Hold the last sheet
        // until those workers finish, so the centre never empties before the batch does.
        if !final && next >= total { return }
        let filed = successes.contains(top.id)
        let f = Flight(print: top, start: t, fade: calm || !filed, filed: filed)
        flights.append(f); lastLaunch = t
        if final { startEndRamp(t) }
        if filed {
            log("launch \(f.id + 1)")
            pin("lifting", t + Beat.lift / 2); pin("lamp-low", t + 0.24); pin("flight", t + Beat.lift + Beat.travel / 2)
            pin("flap-open", t + Beat.mouth - 0.012); pin("entering", t + Beat.mouth + 0.055)
        }
        self.top = final ? nil : under
        if let next = self.top { widen(next, at: t) }
        topID = self.top?.id ?? total; standbySave = nil
        under = nil; installed = nil; decoding?.cancel(); decoding = nil; loadingID = nil
    }
}
