// Check-copy measurement; no worker, timer or display link without --perf-probe.
import Darwin
import Foundation
import SwiftUI
import UIKit

private func perfClock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

/// All mutable writer state belongs to queue. Only Sendable values cross into it.
final class PerfWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.filmlab.perf.jsonl", qos: .utility)
    private var handle: FileHandle?
    private var buffer = Data()
    private var timer: DispatchSourceTimer?
    init(handle: FileHandle, flushPeriodically: Bool = false) {
        self.handle = handle
        guard flushPeriodically else { return }
        queue.async { [self] in
            let clock = DispatchSource.makeTimerSource(queue: queue)
            clock.schedule(deadline: .now() + 1, repeating: 1)
            clock.setEventHandler { [weak self] in self?.flush() }
            timer = clock; clock.resume()
        }
    }
    func record(_ ev: String, t: Double, text: [String: String], numbers: [String: Double], arrays: [String: [String]] = [:]) {
        queue.async { [self] in
            do {
                var fields: [String: Any] = numbers
                fields.merge(text) { _, new in new }
                for (key, value) in arrays { fields[key] = value }
                fields["ev"] = ev
                let json = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
                // Keep t a JSON number with exactly three decimal places, including trailing zeroes.
                buffer.append(Data(("{\"t\":" + String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), t) + ",").utf8))
                buffer.append(json.dropFirst()); buffer.append(10)
            } catch { Self.fail(error) }
        }
    }
    // Tour rows carry integer Mach ticks and structured stall rankings. Serialize and write each
    // row on this same FIFO so finish() drains the last summary before terminating the check.
    func tourLine(_ fields: [String: any Sendable]) {
        queue.async { [self] in
            do {
                var data = try JSONSerialization.data(withJSONObject: fields)
                data.append(10)
                try handle?.write(contentsOf: data)
            } catch { Self.fail(error) }
        }
    }
    private func flush() {
        do { if !buffer.isEmpty { try handle?.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) } }
        catch { Self.fail(error) }
    }
    func finish(_ code: Int32) {
        queue.async { [self] in
            timer?.cancel(); flush()
            do { try handle?.synchronize(); try handle?.close() } catch { Self.fail(error) }
            Darwin.exit(code)
        }
    }
    private static func fail(_ error: Error) -> Never {
        FileHandle.standardError.write(Data("perf-probe: \(error)\n".utf8)); Darwin.exit(2)
    }
}

/// Ticks keep arriving even when main is blocked. UI counts are the last main-actor sample (age is explicit).
private final class PerfPings: @unchecked Sendable {
    private let lock = NSLock()
    private var delays: [Double] = []
    private var pending: Set<Double> = []
    private var frames = 0, h25 = 0, h50 = 0, h100 = 0
    private var maxFrame = 0.0, sampled = perfClock()
    private var fields: [String: Double] = [:]
    private var phase = "startup"
    private let queue = DispatchQueue(label: "com.filmlab.perf.pings", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private let writer: PerfWriter
    private let started: Double
    private var lastTick = perfClock(), lastCPU = MacPerfProbe.cpuSeconds()
    init(writer: PerfWriter, started: Double, refresh: @escaping @MainActor @Sendable () -> Void) {
        self.writer = writer; self.started = started; timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let sent = perfClock()
            self.lock.lock(); self.pending.insert(sent); self.lock.unlock()
            DispatchQueue.main.async { [self] in self.arrived(sent) }
            if sent - self.lastTick >= 1 {
                self.report(sent)
                DispatchQueue.main.async { refresh() }
            }
        }
        timer.resume()
    }
    private func arrived(_ sent: Double) {
        lock.lock(); delays.append((perfClock() - sent) * 1000)
        pending.remove(sent); lock.unlock()
    }
    func frame(_ ms: Double) {
        lock.lock(); frames += 1; maxFrame = max(maxFrame, ms)
        h25 += ms > 25 ? 1 : 0; h50 += ms > 50 ? 1 : 0; h100 += ms > 100 ? 1 : 0; lock.unlock()
    }
    func context(_ phase: String, _ fields: [String: Double]) {
        lock.lock(); self.phase = phase; self.fields = fields; sampled = perfClock(); lock.unlock()
    }
    private func report(_ now: Double) {
        let elapsed = max(now - lastTick, 0.001), cpu = MacPerfProbe.cpuSeconds()
        lock.lock()
        let sorted = delays.sorted(), text = phase
        var n = fields
        let p95: Double = sorted.isEmpty ? 0 : sorted[max(0, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
        let oldest: Double = pending.min() ?? now
        let cpuPct: Double = max(0, cpu - lastCPU) / elapsed * 100
        n["fps"] = Double(frames); n["fpsHz"] = Double(frames) / elapsed; n["windowSeconds"] = elapsed
        n["hitch25"] = Double(h25); n["hitch50"] = Double(h50); n["hitch100"] = Double(h100); n["maxFrameMs"] = maxFrame
        n["mainMaxMs"] = sorted.last ?? 0; n["mainP95Ms"] = p95
        n["mainPendingMs"] = (now - oldest) * 1000; n["uiSampleAgeMs"] = (now - sampled) * 1000
        n["cpu"] = cpuPct
        frames = 0; h25 = 0; h50 = 0; h100 = 0; maxFrame = 0; delays.removeAll(keepingCapacity: true)
        lock.unlock(); lastTick = now; lastCPU = cpu
        writer.record("tick", t: now - started, text: ["phase": text], numbers: n)
    }
    func stop(_ code: Int32) {
        queue.async { [self] in timer.cancel(); report(perfClock()); writer.finish(code) }
    }
}

@MainActor
final class MacPerfProbe: NSObject {
    static let enabled = FilmLabCheckCopy.isOne && CommandLine.arguments.contains("--perf-probe")
    private(set) static var shared: MacPerfProbe?
    fileprivate(set) static weak var gridView: UIScrollView?
    private var grid: UIScrollView? { Self.gridView }
    private let model: AppServices
    private let writer: PerfWriter
    private let pasteSource: URL?
    private let started = perfClock()
    private var store: any MacLibraryData { MacLibraryUI.store(model) }
    private var phase = "startup"
    private var link: CADisplayLink?
    private var pings: PerfPings?
    private var lastFrame = 0.0
    private var scrollEnd: CheckedContinuation<Void, any Error>?
    private var legs = 0, downward = true
    private var exportBegan = 0.0, placing = 0, written = 0, placementErrors = 0
    private var failedExports: Set<Int> = []
    private struct PreviewTiming {
        var began: Date?
        var fields: [String: Double]?
        var text: [String: String] = [:]
        var waits: [String] = []
        var write: (Double, String)?
    }
    private var previewTimings: [UUID: PreviewTiming] = [:]
    private var endedPreviews: Set<UUID> = []
    private struct DevelopStep {
        var index: Int, rowIndex: Int, direction: String, row: MacImage
        var began = perfClock(), requested = Date()
        var frame: UUID?, job: UUID?, candidate: UUID?, picture: PictureRef?
        var firstPixels: Double?, canvasAt: Double?, frameReady: Double?, deliveryAt: Double?
        var outcome: String?
    }
    private var developStep: DevelopStep?
    private var lastStepOutcome: String?
    private var canvasJobs: [UUID: RenderJob] = [:]
    private var canvasTimings: [UUID: PreviewTiming] = [:]
    private var measuresDevelop: Bool { Self.argument("--perf-scenario") == "develop" }
    private func measured(_ job: RenderJob) -> Bool {
        (job.kind == .importDevelop && job.tier == .preview) || job.kind.isCanvas || job.kind == .stockPreview
    }

    static func argument(_ key: String) -> String? {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: key), i + 1 < a.count else { return nil }; return a[i + 1]
    }
    static func startIfAsked(model: AppServices) {
        guard enabled, shared == nil else { return }
        var pasteSource: URL?
        if argument("--perf-scenario") == "paste" {
            guard let source = isolatedPasteSource() else {
                FileHandle.standardError.write(Data("perf-probe: paste requires --perf-source to resolve inside this check copy's Application Support directory\n".utf8))
                Darwin.exit(2)
            }
            pasteSource = source
        }
        guard let handle = FilmLabCheckOutput.create(argument("--perf-probe") ?? "", extensions: ["jsonl"]) else {
            Darwin.exit(2)
        }
        let probe = MacPerfProbe(model: model, handle: handle, pasteSource: pasteSource); shared = probe
        probe.begin()
    }
    private static func isolatedPasteSource() -> URL? {
        let root = ImportService.root
        guard let path = argument("--perf-source"), path.hasPrefix("/"),
              let resolved = FilmLabCheckOutput.resolvedPath(path),
              let support = FilmLabCheckOutput.resolvedPath(root.deletingLastPathComponent().path) else { return nil }
        let source = MacLibraryDocuments.sourceURL(URL(fileURLWithPath: resolved))
        guard source.path.hasPrefix(support + "/" + root.lastPathComponent + "/") else { return nil }
        return source
    }
    private init(model: AppServices, handle: FileHandle, pasteSource: URL?) {
        self.model = model
        self.pasteSource = pasteSource
        writer = PerfWriter(handle: handle, flushPeriodically: true)
        super.init()
    }
    private func mark(_ name: String, _ numbers: [String: Double] = [:], text: [String: String] = [:]) {
        var fields = text; fields["name"] = name
        writer.record("mark", t: perfClock() - started, text: fields, numbers: numbers)
    }
    func gridLifecycle(_ name: String) { mark(name, ["rows": Double(store.images.count)]) }
    func pasteProgressEvent(_ name: String, batch: FilmLabPasteBatch?, reason: String = "") {
        mark(name, ["targets": Double(batch?.total ?? 0), "applied": Double(batch?.applied ?? 0),
                    "finished": Double(batch?.finished ?? 0), "owed": Double(batch?.previewsPending ?? 0)],
             text: ["batch": batch?.id.uuidString ?? "", "reason": reason])
    }
    func prefetched(frame: UUID?, source: URL, seconds: Double, startedAt: Double, outcome: String, transient: Bool,
                    decoder: String, message: String, claimed: Bool) {
        writer.record("job", t: perfClock() - started,
                      text: ["kind": "prefetch", "frame": frame?.uuidString ?? "", "source": source.path,
                             "file": source.lastPathComponent, "outcome": outcome, "decoder": decoder, "phase": phase, "message": message],
                      numbers: ["seconds": seconds, "startedT": startedAt - started, "transient": transient ? 1 : 0,
                                "claimed": claimed ? 1 : 0], arrays: ["waitReasons": []])
    }
    func previewStarted(_ job: RenderJob, at: Date) {
        guard measured(job) else { return }
        previewTimings[job.id, default: PreviewTiming()].began = at
        if measuresDevelop, job.kind.isCanvas {
            canvasJobs[job.id] = job
            if matchesStep(job.frameID), let step = developStep, job.submitted >= step.requested {
                developStep?.frame = job.frameID; developStep?.candidate = job.id; developStep?.outcome = nil
            }
        }
    }
    func renderedPreview(_ job: RenderJob, started: Date, result: RenderResult, waitReasons: [String] = []) {
        guard measured(job) else { return }
        var timing = previewTimings[job.id] ?? PreviewTiming()
        timing.waits = waitReasons
        timing.fields = ["waitBeforeStartS": max(0, started.timeIntervalSince(job.submitted)), "timingsAvailable": 0]
        // decodeS is the full decode, including work overlapped ahead. decodeWaitS is its
        // remaining foreground wait; deliverS includes output conversion, not asynchronous ImageIO.
        if let m = result.measured {
            timing.fields = ["decodeS": m.decodeAheadSeconds ?? m.decodeSeconds,
                         "decodeWaitS": m.decodeAheadWaitSeconds ?? m.decodeSeconds,
                         "decodeAhead": m.decodeAheadSeconds == nil ? 0 : 1,
                         "openS": m.openSeconds, "renderS": m.renderSeconds, "deliverS": m.deliverSeconds,
                         "waitBeforeStartS": max(0, started.timeIntervalSince(job.submitted)),
                         "renderCompleteT": perfClock() - self.started, "timingsAvailable": 1]
            if m.decodedBy?.contains("[half ") == true { timing.fields?["halfSize"] = 1 }
            else if m.decodedBy?.contains("[full ") == true { timing.fields?["halfSize"] = 0 }
        }
        timing.text = ["job": job.id.uuidString, "frame": job.frameID.uuidString, "kind": job.kind.rawValue,
                       "decoder": result.measured?.decodedBy ?? "", "phase": phase]
        // Canvas/cards have no file encode; their output conversion is already timed in deliverS.
        if job.kind.isCanvas || job.kind == .stockPreview { timing.write = (0, "finished") }
        if measuresDevelop, job.kind.isCanvas { canvasTimings[job.id] = timing }
        previewTimings[job.id] = timing
        emitPreview(job.id)
        emitDevelopStep()
    }
    func previewWritten(_ job: UUID, seconds: Double, outcome: String) {
        guard !endedPreviews.contains(job) else { return }
        previewTimings[job, default: PreviewTiming()].write = (seconds, outcome)
        emitPreview(job)
    }
    private func emitPreview(_ job: UUID) {
        guard let timing = previewTimings[job], var numbers = timing.fields, let (seconds, outcome) = timing.write else { return }
        numbers["encodeWriteS"] = seconds
        var text = timing.text; text["outcome"] = outcome
        writer.record("job", t: perfClock() - started, text: text, numbers: numbers, arrays: ["waitReasons": timing.waits])
        previewTimings[job] = nil; endedPreviews.insert(job)
    }
    func previewEnded(_ job: RenderJob, outcome: String, waitReasons: [String] = []) {
        guard measured(job), !endedPreviews.contains(job.id) else { return }
        var timing = previewTimings.removeValue(forKey: job.id) ?? PreviewTiming()
        let wait = (timing.began ?? Date()).timeIntervalSince(job.submitted)
        timing.fields = ["waitBeforeStartS": max(0, wait), "timingsAvailable": 0]
        timing.text = ["job": job.id.uuidString, "frame": job.frameID.uuidString, "kind": job.kind.rawValue, "outcome": outcome, "phase": phase]
        writer.record("job", t: perfClock() - started, text: timing.text, numbers: timing.fields ?? [:], arrays: ["waitReasons": waitReasons])
        endedPreviews.insert(job.id)
        if measuresDevelop, job.kind.isCanvas { canvasTimings[job.id] = timing }
        if job.kind.isCanvas, matchesStep(job.frameID), let step = developStep, job.submitted >= step.requested {
            developStep?.candidate = job.id; developStep?.outcome = outcome
        }
    }
    private func matchesStep(_ frame: UUID) -> Bool {
        guard let step = developStep else { return false }
        if let target = step.frame { return target == frame }
        guard let f = model.library.frame(frame), let url = f.picture.fileURL else { return false }
        return LibraryFileVariant(url: url, variant: f.variant) ==
            LibraryFileVariant(url: step.row.url, variant: step.row.isPrimaryVariant ? nil : step.row.variant)
    }
    /// Called AFTER EngineRouter's existing onCanvas consumer publishes OpenFrameSession.developed.
    /// Retain the exact job/picture identity: a later reprint must not borrow an earlier job's timing.
    func canvasDelivered(_ job: UUID, frame: UUID, stamp: String) {
        guard measuresDevelop, matchesStep(frame), let step = developStep, step.canvasAt == nil,
              let request = canvasJobs[job], request.submitted >= step.requested,
              let made = model.openSession(frame)?.developed, made.stamp == stamp else { return }
        developStep?.frame = frame; developStep?.job = job; developStep?.picture = made.picture
        developStep?.deliveryAt = perfClock()
    }
    private func sampleDevelop() {
        guard var step = developStep, let live = MacShellBar.shared.develop,
              MacShellPath.develop(model.router.path) != nil, matchesStep(live.frameID),
              let session = model.openSession(live.frameID), let frame = model.library.frame(live.frameID) else { return }
        let now = perfClock()
        // Cache reads only: never decode/load ahead for a measurement. The first live-page display
        // tick with pixels is an application-level shown signal, not a Metal presentation fence.
        let visible = session.developed?.picture ?? frame.shownDevelop?.picture ?? frame.picture
        if step.firstPixels == nil, ThumbnailStore.shared.cachedAny(visible) != nil { step.firstPixels = now }
        if step.canvasAt == nil, let picture = step.picture, session.developed?.picture == picture,
           ThumbnailStore.shared.cachedAny(picture) != nil { step.canvasAt = now }
        developStep = step; emitDevelopStep()
    }
    private func emitDevelopStep() {
        guard let step = developStep, step.canvasAt != nil, let job = step.job, canvasTimings[job] != nil else { return }
        endDevelopStep("shown")
    }
    private func endDevelopStep(_ outcome: String, reason: String? = nil) {
        guard let step = developStep else { return }
        let job = step.job ?? step.candidate
        let timing = job.flatMap { canvasTimings[$0] }
        var n = timing?.fields ?? ["timingsAvailable": 0]
        n["index"] = Double(step.index); n["rowIndex"] = Double(step.rowIndex + 1)
        n["sinceCallS"] = perfClock() - step.began
        // The arrow adopts a frameless row before calling switchFrame. Keep that cost separate
        // from switch -> canvas so RAW/engine time is not confused with metadata/frame creation.
        let origin = step.frameReady ?? step.began
        n["actionCallT"] = step.began - started
        if let at = step.canvasAt { n["toCanvasS"] = at - origin; n["actionToCanvasS"] = at - step.began }
        if let at = step.firstPixels, at < (step.canvasAt ?? .infinity) { n["firstPixelsS"] = at - origin }
        if let at = step.frameReady { n["frameReadyS"] = at - step.began }
        if let at = step.frameReady { n["switchCallT"] = at - started }
        if let at = step.deliveryAt { n["toDeliveryS"] = at - origin }
        // No canvas file encoding; retain deliverS separately for conversion and main handoff diagnosis.
        if timing != nil { n["encodeWriteS"] = 0 }
        var text = timing?.text ?? [:]
        text["direction"] = step.direction; text["outcome"] = outcome; text["file"] = step.row.fileName
        text["signal"] = "session.landed + live-page display-link"
        if step.firstPixels != nil { text["firstPixelsSignal"] = "live-page cached picture at display-link" }
        text["origin"] = step.frameReady == nil ? "open-action" : "switchFrame"
        if let job { text["job"] = job.uuidString }
        if let frame = step.frame { text["frame"] = frame.uuidString }
        if let reason { text["reason"] = reason }
        writer.record("step", t: perfClock() - started, text: text, numbers: n)
        lastStepOutcome = outcome; developStep = nil
    }
    private func setPhase(_ value: String) { phase = value; publishContext(); mark("phase", text: ["phase": value]) }
    private func begin() {
        pings = PerfPings(writer: writer, started: started) { [weak self] in self?.publishContext() }
        publishContext()
        let display = CADisplayLink(target: self, selector: #selector(frame(_:)))
        link = display; display.add(to: .main, forMode: .common)
        Task {
            do { try await run(); finish(0) }
            catch {
                mark("error", text: ["message": error.localizedDescription]); model.exporter.stop()
                reportExportFailures(); finish(2)
            }
        }
    }
    private func finish(_ code: Int32) {
        link?.invalidate(); publishContext(); pings?.stop(code)
    }
    private var gridLostAt: CFTimeInterval?
    @objc private func frame(_ display: CADisplayLink) {
        let dt = lastFrame == 0 ? 0 : display.timestamp - lastFrame; lastFrame = display.timestamp
        pings?.frame(dt * 1000)
        sampleDevelop()
        guard scrollEnd != nil else { return }
        // The grid's scroll view can leave the window (SwiftUI rebuilt it): record that, wait for the new one.
        guard let grid, grid.window != nil else {
            if gridLostAt == nil { gridLostAt = display.timestamp; mark("gridLost") }
            if display.timestamp - (gridLostAt ?? display.timestamp) > 5 { endScroll(failure("Grid disappeared")) }
            return
        }
        if let lost = gridLostAt { mark("gridBack", ["afterMs": (display.timestamp - lost) * 1000, "offsetY": Double(grid.contentOffset.y)]); gridLostAt = nil }
        let top = -grid.adjustedContentInset.top
        let bottom = max(top, grid.contentSize.height - grid.bounds.height + grid.adjustedContentInset.bottom)
        let y = grid.contentOffset.y + (downward ? 1 : -1) * CGFloat(dt) * 2500
        grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: min(bottom, max(top, y))), animated: false)
        if downward ? y >= bottom : y <= top {
            legs -= 1; downward.toggle()
            if legs == 0 { endScroll(nil) }
        }
    }
    private func publishContext() {
        let jobs = model.scheduler.snapshots
        let memory = jobs.filter { $0.state == .waiting(.memory) }.count
        let background = jobs.filter { $0.state == .waiting(.background) }.count
        let batch = MacLibraryActions.shared.pasteProgress
        var values: [String: Double] = [:]
        values["rows"] = Double(store.images.count)
        values["pending"] = Double(jobs.count)
        values["previewsLeft"] = Double(max(batch?.remaining ?? 0, model.library.developingCount))
        values["pasteCardPresent"] = batch == nil ? 0 : 1
        values["pasteOwed"] = Double(batch?.previewsPending ?? 0)
        values["pendingMemory"] = Double(memory)
        values["pendingBackground"] = Double(background)
        values["sceneActive"] = model.scheduler.frontend.scene == .active ? 1 : 0
        values["undeveloped"] = Double(model.macLibrary.undevelopedCount)
        pings?.context(phase, values)
    }
    // TASK_THREAD_TIMES_INFO covers live threads; MACH_TASK_BASIC_INFO adds terminated threads.
    nonisolated fileprivate static func cpuSeconds() -> Double {
        func read<T>(_ value: inout T, _ flavor: Int32) -> Bool {
            let capacity = MemoryLayout<T>.size / MemoryLayout<integer_t>.size
            var count = mach_msg_type_number_t(capacity)
            return withUnsafeMutablePointer(to: &value) { p in
                p.withMemoryRebound(to: integer_t.self, capacity: capacity) { task_info(mach_task_self_, task_flavor_t(flavor), $0, &count) }
            } == KERN_SUCCESS
        }
        func seconds(_ t: time_value_t) -> Double { Double(t.seconds) + Double(t.microseconds) / 1e6 }
        var live = task_thread_times_info_data_t(), dead = mach_task_basic_info_data_t()
        guard read(&live, TASK_THREAD_TIMES_INFO), read(&dead, MACH_TASK_BASIC_INFO) else { return 0 }
        return seconds(live.user_time) + seconds(live.system_time) + seconds(dead.user_time) + seconds(dead.system_time)
    }
    private func failure(_ text: String) -> NSError { NSError(domain: "MacPerfProbe", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
    private func until(_ seconds: Double = 120, _ ready: () -> Bool) async throws {
        let deadline = perfClock() + seconds
        while !ready() { if perfClock() > deadline { throw failure("Timed out in \(phase)") }; try await pause(0.1) }
    }
    private func scroll(_ passes: Int) async throws {
        try await until { grid?.window != nil && (grid?.bounds.height ?? 0) > 0 }
        guard let grid else { throw failure("No grid scroll view") }
        grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: -grid.adjustedContentInset.top), animated: false)
        mark("scrollBegin", ["passes": Double(passes), "height": Double(grid.contentSize.height), "speed": 2500])
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            downward = true; legs = passes * 2; scrollEnd = c
        }
        mark("scrollEnd")
    }
    private func endScroll(_ error: Error?) {
        let c = scrollEnd; scrollEnd = nil
        if let error { c?.resume(throwing: error) } else { c?.resume() }
    }
    private func run() async throws {
        guard let scenario = Self.argument("--perf-scenario"), ["scroll", "paste", "export", "develop"].contains(scenario) else {
            throw failure("--perf-scenario must be scroll, paste, export or develop")
        }
        mark("start", text: ["scenario": scenario])
        try await until { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.contains { $0.windows.contains { !$0.isHidden } } }
        model.router.toLibrary(); FilmLabHome.shared.shown = false; FilmLabHome.shared.welcome = false
        MacLibraryBrowser.shared.fullGrid = false; MacLibraryBrowser.shared.selectNone()
        FilmLabRollFilterState.shared.current = .all; FilmLabRollFilterState.shared.label = nil
        await store.start()
        try await until(300) { store.sources.isEmpty || (store.selectedSource != nil && store.activity.working == nil) }
        model.macLibrary.move.notNow()
        var openedPasteSource: MacSource.ID?
        if let pasteSource {
            openedPasteSource = try await store.open(pasteSource).id
        } else if let path = Self.argument("--perf-source") {
            guard (path as NSString).isAbsolutePath else { throw failure("--perf-source must be absolute") }
            _ = try await store.open(URL(fileURLWithPath: path, isDirectory: true))
        }
        try await until(300) { store.selectedSource != nil && store.activity.working == nil && !store.images.isEmpty }
        // Require a quiet listing, then page explicitly: selecting all otherwise stops at the first 1,000.
        var stable = 0, previous = -1
        while stable < 3 {
            try await pause(1)
            if perfClock() - started > 300 { throw failure("Listing/paging did not settle") }
            if let why = store.activity.problem { throw failure(why) }
            if store.activity.working != nil { stable = 0; continue }
            if store.hasMore { await store.loadMore() }
            let count = store.images.count
            stable = count == previous && !store.hasMore ? stable + 1 : 0; previous = count
        }
        guard !store.query.isFiltered else { throw failure("Clear library query filters before measuring") }
        if scenario == "paste", openedPasteSource != store.selectedSourceID {
            throw failure("The isolated paste source is no longer selected")
        }
        let rows = store.images
        mark("rowsLoaded", ["rows": Double(rows.count), "total": Double(store.total)])
        if scenario == "develop" { try await develop(rows); return }
        setPhase("idle"); try await pause(scenario == "export" ? 3 : 5)
        switch scenario {
        case "scroll": setPhase("scroll"); try await scroll(2)
        case "paste":
            guard let openedPasteSource else { throw failure("No isolated paste source") }
            try await paste(rows, source: openedPasteSource)
        default: try await export(rows); return
        }
        setPhase("idle2"); try await pause(5); mark("done")
    }
    private func develop(_ rows: [MacImage]) async throws {
        guard rows.count >= 13, model.darkroom.makesPictures else { throw failure("Develop needs at least 13 rows and the real engine") }
        setPhase("developOpen")
        let browser = MacLibraryBrowser.shared
        browser.selection = [rows[0].id]; browser.focus = rows[0].id
        developStep = DevelopStep(index: 0, rowIndex: 0, direction: "open", row: rows[0])
        // Exactly the mode bar/double-click route, including adoption of this previously frameless row.
        MacLibraryGo.choose(.develop, rows: rows, model: model)
        do { try await until(180) { developStep == nil || developStep?.outcome == "failed" } }
        catch { endDevelopStep(developStep?.outcome ?? "timeout", reason: "Initial canvas did not land"); throw error }
        if developStep != nil { endDevelopStep("failed") }
        guard lastStepOutcome == "shown" else { throw failure("Initial canvas failed") }
        setPhase("idle"); try await pause(3)
        setPhase("develop")
        for index in 1...16 {
            // Do not wait for a render: slow opens are superseded by the next normal arrow action.
            if let step = developStep { endDevelopStep(step.outcome ?? "superseded", reason: "Next arrow before canvas shown") }
            let delta = index <= 12 ? 1 : -1
            let expected = index <= 12 ? index : 24 - index
            developStep = DevelopStep(index: index, rowIndex: expected, direction: delta > 0 ? "next" : "prev", row: rows[expected])
            let called = perfClock()
            if let dev = MacShellBar.shared.develop, !dev.inCrop, MacShellPath.develop(model.router.path) != nil,
               model.router.cover == nil, model.router.sheets.isEmpty {
                // Same live frame-ID/order lookup as PadDevelopPage.browserNeighbour and the motion probe.
                let live = store.images
                if let i = live.firstIndex(where: { $0.develop?.frameID == dev.frameID }), live.indices.contains(i + delta) {
                    let j = i + delta, row = live[j]
                    developStep?.rowIndex = j; developStep?.row = row
                    mark("stepCalled", ["index": Double(index), "rowIndex": Double(j + 1)], text: ["direction": delta > 0 ? "next" : "prev", "file": row.fileName])
                    MacDevelopOpening.open(row, store: store) { [self] id in
                        if developStep?.index == index { developStep?.frame = id; developStep?.frameReady = perfClock() }
                        dev.open(id) // The live bar closure calls switchFrame(to:).
                    }
                } else { endDevelopStep("skipped", reason: "Live row absent or arrow boundary") }
            } else { endDevelopStep("skipped", reason: "No live uncovered develop page") }
            try await pause(max(0, 2.5 - (perfClock() - called)))
        }
        do { try await until(120) { developStep == nil || developStep?.outcome == "failed" } }
        catch { endDevelopStep(developStep?.outcome ?? "timeout", reason: "Final canvas did not land") }
        if let step = developStep { endDevelopStep(step.outcome ?? "skipped") }
        mark("done", ["steps": 16])
    }
    private func frames(for rows: [MacImage]) async throws -> [LibraryFrame.ID] {
        var ids: [LibraryFrame.ID] = []
        for start in stride(from: 0, to: rows.count, by: CatalogSourcesStore.carryLimit) {
            let chunk = Array(rows[start..<min(start + CatalogSourcesStore.carryLimit, rows.count)])
            let made = try await store.frames(for: chunk.map(\.id), focus: nil).frames
            guard made.count == chunk.count else { throw failure("Some target photos could not become frames") }
            ids += chunk.compactMap { made[$0.id] }
        }
        return ids
    }
    private func paste(_ rows: [MacImage], source: MacSource.ID) async throws {
        setPhase("paste")
        guard store.selectedSourceID == source else { throw failure("The isolated paste source is no longer selected") }
        guard let first = rows.first, let id = try await frames(for: [first]).first else { throw failure("Empty source") }
        guard store.selectedSourceID == source else { throw failure("The isolated paste source is no longer selected") }
        model.copySettings(of: id, groups: ClipboardGroup.defaultSelection)
        guard var clip = model.library.clipboard else { throw failure("Copy failed") }
        let used = Set(model.library.frames.map { $0.edit.params.filmStock }).union([FrameEdit.default.params.filmStock])
        guard let film = StockCatalog.shared.films.first(where: { $0.type == "negative" && $0.use == "still" && $0.monochrome != true && !used.contains($0.id) }) else {
            throw failure("No unused negative film to force every preview stale")
        }
        clip.settings.params.filmStock = film.id; clip.groups.insert(.filmAndPaper); model.library.clipboard = clip
        MacLibraryBrowser.shared.selectAll(rows)
        let began = perfClock(); mark("pasteCalled", ["targets": Double(rows.count)], text: ["film": film.id, "groups": clip.groups.map(\.rawValue).sorted().joined(separator: ",")])
        MacLibraryActions.shared.pasteSettings(onto: rows, store: store, model: model)
        mark("pasteReturned", ["seconds": perfClock() - began])
        await MacLibraryActions.shared.perfPasteLanded()
        let index = Dictionary(model.library.frames.compactMap { f in f.picture.fileURL.map { (LibraryFileVariant(url: $0, variant: f.variant), f) } }, uniquingKeysWith: { a, _ in a })
        let matched = rows.filter { index[LibraryFileVariant(url: $0.url, variant: $0.isPrimaryVariant ? nil : $0.variant)]?.edit.params.filmStock == film.id }.count
        mark("pasteFramesDone", ["seconds": perfClock() - began, "matched": Double(matched)])
        guard matched == rows.count else { throw failure("Not every target has the pasted film") }
        setPhase("developing"); let developing = perfClock()
        var ended = false
        let monitor = Task { @MainActor in
            while (MacLibraryActions.shared.perfPastePending || model.library.developingCount > 0) && perfClock() - developing < 1200 { try? await pause(0.1) }
            mark("previewsDone", ["seconds": perfClock() - developing, "sincePaste": perfClock() - began,
                                  "remaining": Double(max(MacLibraryActions.shared.pasteProgress?.remaining ?? 0, model.library.developingCount)), "timedOut": perfClock() - developing >= 1200 ? 1 : 0])
            ended = true
        }
        var checkpoints = [30.0, 90.0]
        while !ended {
            if let at = checkpoints.first, perfClock() - developing >= at {
                checkpoints.removeFirst(); setPhase("scrollWhileDeveloping"); mark("developingScroll", ["at": at])
                try await scroll(1); setPhase("developing")
            } else { try await pause(0.1) }
        }
        await monitor.value
        setPhase("scrollAfter"); try await scroll(1)
    }
    private func export(_ rows: [MacImage]) async throws {
        setPhase("export")
        guard let path = Self.argument("--perf-export-folder"), (path as NSString).isAbsolutePath else { throw failure("Absolute --perf-export-folder required") }
        let count = Int(Self.argument("--perf-export-count") ?? "30") ?? 0
        guard count > 0, count <= rows.count, !model.exporter.isExporting else { throw failure("Invalid export count or exporter busy") }
        let chosen = Array(rows.prefix(count)); MacLibraryBrowser.shared.selectAll(chosen)
        let ids = try await frames(for: chosen)
        var recipe = ExportRecipe(); recipe.format = .jpeg; recipe.size = .full; recipe.colour = .sRGB; recipe.destination = .files
        exportBegan = perfClock(); mark("exportStart", ["count": Double(ids.count)], text: ["folder": path])
        model.exporter.start(ids, recipe: recipe)
        try await until(2400) { model.exporter.batch?.finished == true && placing == 0 }
        reportExportFailures()
        mark("exportDone", ["seconds": perfClock() - exportBegan, "files": Double(written), "failed": Double(ids.count - written)])
        guard written == ids.count, placementErrors == 0 else { throw failure("Some exports failed") }
        mark("done")
    }
    private func reportExportFailures() {
        guard phase == "export" else { return }
        for (index, item) in (model.exporter.batch?.items ?? []).enumerated() {
            let file = model.library.frame(item.id)?.fileName ?? item.fileName
            switch item.state {
            case .failed(let why), .notSaved(let why): exportFailed(index, file: file, message: why)
            case .stopped: exportFailed(index, file: file, message: "Stopped")
            default: break
            }
        }
    }
    func exportFailed(_ index: Int, file: String, message: String) {
        guard phase == "export", failedExports.insert(index).inserted else { return }
        mark("exportFailed", ["index": Double(index + 1), "seconds": perfClock() - exportBegan], text: ["file": file, "message": message])
    }
    func exported(_ index: Int, file: URL) {
        guard phase == "export", let path = Self.argument("--perf-export-folder") else { return }
        placing += 1; let encoded = perfClock() - exportBegan
        Task {
            do {
                let (target, finished) = try await Task.detached(priority: .utility) {
                    let target = try MacExportRun.place(file, named: file.lastPathComponent, in: URL(fileURLWithPath: path, isDirectory: true))
                    return (target, perfClock())
                }.value
                written += 1; mark("exportItem", ["index": Double(index + 1), "seconds": finished - exportBegan, "encodedSeconds": encoded], text: ["file": target.path])
            } catch {
                placementErrors += 1
                let items = model.exporter.batch?.items ?? []
                let item = items.indices.contains(index) ? items[index] : nil
                let name = item.flatMap { model.library.frame($0.id)?.fileName } ?? file.lastPathComponent
                exportFailed(index, file: name, message: "Placement: " + error.localizedDescription)
                mark("exportItemFailed", ["index": Double(index + 1)], text: ["message": error.localizedDescription])
            }
            placing -= 1
        }
    }
}

/// Installed inside the grid's scroll content only when requested; never searches unrelated scroll views.
@MainActor struct MacPerfGridAnchor: UIViewRepresentable {
    final class Anchor: UIView {
        override func didMoveToWindow() { super.didMoveToWindow(); capture() }
        func capture() {
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { MacPerfProbe.gridView = scroll; return }
                ancestor = view.superview
            }
        }
    }
    func makeUIView(context: Context) -> Anchor { let view = Anchor(); view.isUserInteractionEnabled = false; return view }
    func updateUIView(_ view: Anchor, context: Context) { view.capture() }
}
