// Opt-in Catalyst check. The driver calls the same closures as the window controls.
// Times in the JSONL share Instruments' Mach absolute clock. No sampling the main thread's stack.
import Darwin
import Foundation
import ImageIO
import Observation
import SwiftUI
import UIKit
import os.signpost

private typealias TourFields = [String: any Sendable]

private enum TourClock {
    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()
    static func seconds(_ start: UInt64, _ end: UInt64) -> Double {
        Double(end - start) * secondsPerTick
    }
}

private let tourLog = OSLog(subsystem: "com.filmlab.perf", category: "tour")

// The single outstanding ping prevents one long stall producing hundreds of duplicate rows.
// A mark often RETURNS before the main queue can acknowledge the ping. Keep exclusive time in
// the innermost label across each change, including unmarked time, until that acknowledgement.
private final class TourWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var writer: PerfWriter?
    private var origin: UInt64 = 0
    private var step = 0
    private var name = "setup"
    private var label = "unmarked"
    private var pending: UInt64?
    private var segment: UInt64 = 0
    private var occupied: [String: UInt64] = [:]
    private var over50 = 0
    private var worst: [(ms: Double, fields: TourFields)] = []

    func start(writer: PerfWriter, origin: UInt64) {
        lock.withLock { self.origin = origin; self.writer = writer }
        let q = DispatchQueue(label: "com.filmlab.perf.watchdog", qos: .userInitiated)
        let source = DispatchSource.makeTimerSource(queue: q)
        source.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .microseconds(200))
        source.setEventHandler { [weak self] in self?.post() }
        timer = source
        source.resume()
    }

    private func post() {
        lock.withLock { enqueuePing() }
    }

    // Also arm immediately before each action, including a press which blocks in its own turn.
    private func enqueuePing() {
        guard writer != nil, pending == nil else { return }
        let sent = mach_absolute_time()
        pending = sent
        segment = sent
        DispatchQueue.main.async { [self] in
            lock.withLock {
                if pending == sent { acknowledge(at: mach_absolute_time()) }
            }
        }
    }

    private func accrue(_ now: UInt64) {
        guard pending != nil else { return }
        occupied[label, default: 0] += now - segment
        segment = now
    }

    func swapLabel(_ next: String) -> String {
        lock.withLock {
            accrue(mach_absolute_time())
            let previous = label
            label = next
            return previous
        }
    }

    // Caller holds lock. Step boundaries also acknowledge an outstanding ping: main is running.
    private func acknowledge(at now: UInt64) {
        guard let sent = pending else { return }
        accrue(now)
        pending = nil
        defer { occupied.removeAll(keepingCapacity: true) }
        let ms = TourClock.seconds(sent, now) * 1000
        guard ms >= 34 else { return }
        if ms > 50 { over50 += 1 }
        let activity = occupied.max { $0.value < $1.value }?.key ?? "unmarked"
        var fields: TourFields = ["step": step, "name": name, "label": activity, "ms": ms,
                                  "t_start": TourClock.seconds(origin, sent), "mach_start": sent]
        if worst.count < 20 || ms > (worst.last?.ms ?? 0) {
            worst.append((ms, fields))
            worst.sort { $0.ms > $1.ms }
            if worst.count > 20 { worst.removeLast() }
        }
        fields["ev"] = "stall"
        fields["t"] = TourClock.seconds(origin, now)
        fields["mach"] = now
        writer?.tourLine(fields)
    }

    @discardableResult func changeStep(_ next: Int, name: String) -> Int {
        lock.withLock {
            acknowledge(at: mach_absolute_time())
            let count = over50
            step = next
            self.name = name
            over50 = 0
            if next != 0 { enqueuePing() }
            return count
        }
    }

    func stop() -> [TourFields] {
        timer?.cancel()
        timer = nil
        return lock.withLock {
            acknowledge(at: mach_absolute_time())
            writer = nil
            return worst.map { $0.fields }
        }
    }
}

@MainActor final class FilmLabPerfTour {
    static let defaults = ["library", "scroll-down", "scroll-back", "open", "next", "next", "prev",
                           "cold", "jpeg", "dng", "back", "reopen", "personalize", "grade", "export",
                           "develop", "exposure", "fold-section", "unfold-section", "fold-strip"]
    nonisolated static let enabled = CommandLine.arguments.contains("--filmlab-perf-tour") && FilmLabCheckCopy.isOne
    static let samplesThumbs = enabled && FilmLabCheckArgs.value("--filmlab-perf-tour-steps")?
        .components(separatedBy: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "thumbs" } == true
    nonisolated private static let watch = enabled ? TourWatch() : nil
    private static var running: FilmLabPerfTour?

    struct Interval {
        fileprivate let previous: String
        fileprivate let id: OSSignpostID
    }

    nonisolated static func begin(_ label: String) -> Interval? {
        guard let watch, Thread.isMainThread else { return nil }
        let previous = watch.swapLabel(label)
        let id = OSSignpostID(log: tourLog)
        os_signpost(.begin, log: tourLog, name: "Activity", signpostID: id, "%{public}@", label)
        return Interval(previous: previous, id: id)
    }
    nonisolated static func end(_ interval: Interval?) {
        guard let interval else { return }
        os_signpost(.end, log: tourLog, name: "Activity", signpostID: interval.id)
        _ = watch?.swapLabel(interval.previous)
    }
    nonisolated static func mark<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        guard let interval = begin(label) else { return try body() }
        defer { end(interval) }
        return try body()
    }

    /// The window and the tour can each be the first to call store.start(). Check the very
    /// registry it will restore before AppServices hands either of them a store.
    static func checkStartupRegistry() {
        guard enabled else { return }
        func refuse() -> Never {
            FileHandle.standardError.write(Data("perf-tour: refused an unreadable or unisolated startup registry\n".utf8))
            Darwin.exit(2)
        }
        var entry = stat()
        // First launch: there can be no saved source in an absent check container.
        if lstat(ImportService.root.path, &entry) != 0, errno == ENOENT { return }
        let url = CatalogSourcesStore.registryURL
        guard let root = FilmLabCheckOutput.container,
              previewDirectoryIsInside(url.deletingLastPathComponent(), root: root),
              previewDirectoryIsInside(CatalogSourcesStore.ownLibraries, root: root),
              previewDirectoryIsInside(ImportService.previews, root: root) else { refuse() }
        if lstat(url.path, &entry) != 0 {
            if errno == ENOENT { return }
            refuse()
        }
        guard let resolved = FilmLabCheckOutput.resolvedPath(url.path), FilmLabCheckOutput.contains(resolved, in: root),
              let data = try? Data(contentsOf: url), let registry = try? CatalogSourcesStore.readRegistry(data) else { refuse() }
        // A missing selection falls back to the most recently opened source. Check every write destination.
        for source in registry.sources {
            if let path = source.libraryPath {
                guard path.hasPrefix("/"), previewDirectoryIsInside(URL(fileURLWithPath: path), root: root) else { refuse() }
            }
            guard source.kind != .appLibrary else { continue }
            guard let home = source.previewHome, previewDirectoryIsInside(home.root, root: root),
                  previewDirectoryIsInside(home.folder, root: root) else { refuse() }
            if source.kind == .catalog || source.kind == .session {
                guard let path = source.path, path.hasPrefix("/"),
                      previewDirectoryIsInside(URL(fileURLWithPath: path), root: root) else { refuse() }
            }
        }
    }

    static func startIfAsked(model: AppServices) {
        guard enabled, running == nil else { return }
        let path = FilmLabCheckArgs.value("--filmlab-perf-tour") ?? ""
        guard let handle = FilmLabCheckOutput.create(path, extensions: ["jsonl"]) else { Darwin.exit(2) }
        let tour = FilmLabPerfTour(model, PerfWriter(handle: handle))
        running = tour
        Task { await tour.run() }
    }

    private let model: AppServices
    private let writer: PerfWriter
    private let origin = mach_absolute_time()
    private var link: CADisplayLink?
    private var step = 0
    private var stepName = "setup"
    private var began: UInt64 = 0
    private var routeStart: UInt64?
    private var previous: UInt64 = 0
    private var gaps: [Double] = []
    private var target: MacImage?
    private var scrollOrigin: CGFloat?
    private var missedFlight = false
    private var firstID: MacImage.ID?
    private var visited: Set<MacImage.ID> = []
    private var seenDevelop = Set<MacImage.ID>()
    private var stages: [String: Double] = [:]
    // A warm return can already be drawing the correct kept develop. Confirm its stamp against
    // the live delivery later, without re-serializing a wire on main to time the cache hit.
    private var keptFit: (stamp: String, tick: UInt64)?
    private var expectedMode: WorkspaceMode?
    private var status = "ok", reason = ""
    private var incomplete = 0, skipped = 0
    private var checkedLibrary: (MacSource.ID, String, PreviewHome)?

    private var folderSource: String?
    private var folderID: MacSource.ID?
    private var exportFolder: String?
    private var sampleSpeed: ((UInt64) -> Void)?
    private var speedFields: TourFields = [:]
    private var usedValues: [String: Set<String>] = [:]
    private var finishing = false
    private var attempts: [String: Int] = [:]
    private var summaries: [String: [[String: Double]]] = [:]
    private var jobReads: [Task<Void, Never>] = []

    private init(_ model: AppServices, _ writer: PerfWriter) {
        self.model = model
        self.writer = writer
    }
    private var store: any MacLibraryData { MacLibraryUI.store(model) }
    private var rows: [MacImage] {
        FilmLabRollFilterState.shared.visibleRows(model.macLibrary, library: model.library).rows
    }
    private var mode: WorkspaceMode? {
        MacShellPath.develop(model.router.path) == nil ? .library : MacShellBar.shared.develop?.surface
    }
    private var uncovered: Bool {
        model.router.cover == nil && model.router.sheets.isEmpty && !FilmLabHome.shared.shown &&
            !FilmLabHome.shared.welcome && MacShellPath.split(model.router.path).stacked.isEmpty &&
            MacShellBar.shared.develop?.inCrop != true && !model.exporter.isExporting
    }
    private func line(_ event: String, _ fields: TourFields = [:], at now: UInt64 = mach_absolute_time()) {
        var row = fields
        row["ev"] = event
        row["mach"] = now
        row["t"] = TourClock.seconds(origin, now)
        row["step"] = event == "setup" ? 0 : step
        row["name"] = event == "setup" ? "setup" : stepName
        if event == "step_summary" { row["name"] = fields["step_name"]; row["step"] = 0 }
        writer.tourLine(row)
    }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func requireIsolatedLibrary(_ phase: String = #function) -> Bool {
        if let source = store.selectedSource, let path = source.path, let home = source.previewHome {
            let library = (source.id, path, home)
            // Only the explicitly opened Finder folder can have originals outside the check copy.
            let folderMatches = folderSource.map {
                source.id == folderID && source.kind == .folder && FilmLabCheckOutput.matchesDirectory(path, canonical: $0)
            } ?? true
            let catalogPath = folderSource == nil ? path : source.libraryPath
            if folderMatches, let checkedLibrary, checkedLibrary == library { return true }
            if let root = FilmLabCheckOutput.container,
               folderMatches, let catalogPath,
               let sourceRoot = FilmLabCheckOutput.resolvedDirectory(catalogPath),
               let previewRoot = FilmLabCheckOutput.resolvedDirectory(home.root.path),
               FilmLabCheckOutput.contains(sourceRoot, in: root),
               FilmLabCheckOutput.contains(previewRoot, in: root),
               Self.previewDirectoryIsInside(home.folder, root: root),
               Self.previewDirectoryIsInside(ImportService.previews, root: root) {
                checkedLibrary = library
                return true
            }
        }
        let s = store.selectedSource
        let error = "library outside the check copy (\(phase): selected \(s?.kind.rawValue ?? "none") path=\(s?.path ?? "-") library=\(s?.libraryPath ?? "-") "
            + "previews=\(s?.previewHome?.root.path ?? "-") folder=\(folderSource ?? "-") container=\(FilmLabCheckOutput.container ?? "-"))"
        FileHandle.standardError.write(Data("perf-tour: \(error)\n".utf8))
        finish(error: error)
        return false
    }

    private static func previewDirectoryIsInside(_ destination: URL, root: String) -> Bool {
        guard !destination.pathComponents.contains("..") else { return false }
        var directory = destination
        // LibraryPreviews prepares missing folders on first write. Resolve the nearest existing
        // ancestor. lstat makes a dangling symlink an existing entry that fails resolution.
        while directory.path != "/" {
            let path = directory.path
            var entry = stat()
            if lstat(path, &entry) == 0 {
                guard let resolved = FilmLabCheckOutput.resolvedDirectory(path) else { return false }
                return FilmLabCheckOutput.contains(resolved, in: root)
            }
            guard errno == ENOENT else { return false }
            directory = directory.deletingLastPathComponent()
        }
        return false
    }

    private func run() async {
        let names = FilmLabCheckArgs.value("--filmlab-perf-tour-steps")?.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? Self.defaults
        let repeats = Int(FilmLabCheckArgs.value("--filmlab-perf-tour-repeat") ?? "1") ?? 0
        Self.watch?.start(writer: writer, origin: origin)
        link = FilmLabModeProbe.frameClock { [weak self] _ in self?.frame() }
        line("start", ["steps": names, "repeat": repeats, "pro": ProMode.shared.on,
                       "mach_seconds_per_tick": TourClock.secondsPerTick, "quiet_s": 2.5])
        guard repeats > 0, names.allSatisfy({ Self.defaults.contains($0) || SpeedStep($0) != nil }) else {
            finish(error: "Unknown step or invalid repeat count"); return
        }
        let thumbsFirst = names.first == "thumbs"
        guard !names.dropFirst().contains("thumbs"), !thumbsFirst || CommandLine.arguments.contains("--filmlab-perf-tour-source") else {
            finish(error: "thumbs must be the first step with an explicit folder source"); return
        }
        if names.contains(where: { SpeedStep($0)?.exports == true }) || CommandLine.arguments.contains("--filmlab-perf-tour-export-folder") {
            guard let path = FilmLabCheckArgs.value("--filmlab-perf-tour-export-folder"),
                  let dir = FilmLabCheckOutput.scratchDirectory(path) else {
                finish(error: "An existing absolute export folder inside check scratch is required"); return
            }
            exportFolder = dir
        }
        chainRecords()
        if CommandLine.arguments.contains("--filmlab-perf-tour-source") {
            guard await prepareSource() else { return }
            if !thumbsFirst {
                guard await openSource(), await readyListing() else { return }
            }
        } else {
            guard await readyListing() else { return }
        }
        let browser = MacLibraryBrowser.shared
        let stripWasShown = browser.viewerShown, filmWasFolded = DevelopPanelPrefs.shared.filmRowCollapsed
        let paperWasFolded = DevelopPanelPrefs.shared.paperRowCollapsed
        for round in 1...repeats {
            scrollOrigin = nil
            // Reset the fold fixtures between repeats, outside the measured windows.
            if names.contains("fold-strip") || names.contains(where: { ["cold", "jpeg", "dng"].contains($0) }) {
                browser.viewerShown = true
            }
            if let firstFold = names.first(where: { $0 == "fold-section" || $0 == "unfold-section" }) {
                DevelopPanelPrefs.shared.filmRowCollapsed = firstFold == "unfold-section"
            }
            if !thumbsFirst { await pause(2.5) }
            for name in names {
                if name == "thumbs" {
                    model.router.toLibrary()
                    MacLibraryBrowser.shared.selectNone()
                    await measure(name, round: round, selected: nil, stripRows: [])
                    if finishing { return }
                    guard folderID != nil else { finish(error: "Thumbnail step could not open the source"); return }
                    continue
                }
                guard requireIsolatedLibrary() else { return }
                if FilmLabCheckArgs.value("--filmlab-perf-tour-steps") != nil {
                    await positionForSubset(name)
                }
                if name == "scroll-down", mode == .library, let grid = MacPerfProbe.gridView, grid.window != nil {
                    let top = -grid.adjustedContentInset.top
                    if abs(top - grid.contentOffset.y) > 1 {
                        grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: top), animated: false)
                        await pause(0.35)
                    }
                }
                guard requireIsolatedLibrary() else { return }
                let sourceID = store.selectedSourceID
                var row: MacImage?
                var stripRows: [MacImage] = []
                if ["cold", "jpeg", "dng"].contains(name) {
                    stripRows = FilmLabRollFilterState.shared.apply(store.images, library: model.library)
                    row = stripTarget(name, in: stripRows)
                }
                if (name == "open" || name == "reopen" || name.hasPrefix("open:")), mode == .library, uncovered {
                    let visible = rows
                    row = name == "reopen" ? visible.first { $0.id == firstID } : nil
                    if case .open(let file)? = SpeedStep(name) { row = named(file, in: visible) }
                    else if row == nil {
                        row = visible.first { !$0.isOffline && $0.url.pathExtension.lowercased() == "3fr" }
                            ?? visible.first { !$0.isOffline && ($0.kind == .raw || $0.kind == .raster) }
                    }
                    if let row {
                        browser.click(row.id, command: false, shift: false, in: visible)
                        browser.scrollTarget = row.id
                        // The first click selects the row and gives its real bitmap/geometry time to register.
                        await pause(0.35)
                        let deadline = CACurrentMediaTime() + 2
                        while let flight = FilmLabMotionFlight.current, !flight.calm, !FilmLabFlightOptions.off,
                              !flight.hasSourceCell(row.id), CACurrentMediaTime() < deadline { await pause(0.05) }
                    }
                }
                guard requireIsolatedLibrary() else { return }
                if store.selectedSourceID != sourceID {
                    row = nil
                    stripRows = []
                }
                await measure(name, round: round, selected: row, stripRows: stripRows)
                if finishing { return }
            }
        }
        guard requireIsolatedLibrary() else { return }
        if browser.viewerShown != stripWasShown { browser.viewerShown = stripWasShown }
        if DevelopPanelPrefs.shared.filmRowCollapsed != filmWasFolded { DevelopPanelPrefs.shared.filmRowCollapsed = filmWasFolded }
        if names.contains("paper-cards") { DevelopPanelPrefs.shared.paperRowCollapsed = paperWasFolded }
        finish()
    }

    // Subsets can begin midway through the tour. Put the necessary page in front outside
    // the measured step (including when a repeat starts on the preceding run's last page).
    private func positionForSubset(_ name: String) async {
        guard uncovered else { return }
        let destination: WorkspaceMode
        switch name {
        case "open", "reopen", "scroll-down", "scroll-back": destination = .library
        case "exposure", "next", "prev", "cold", "jpeg", "dng", "fold-section", "unfold-section", "fold-strip":
            destination = .develop
        case "grade" where !ProMode.shared.on: return
        case "back", "personalize", "grade", "export":
            guard mode == .library else { return }
            destination = .develop
        default:
            switch SpeedStep(name) {
            case .open: destination = .library
            case .edit, .cards, .go, .export: destination = .develop
            default: return
            }
        }
        // A repeated goto still measures a switch, even when the previous round left
        // its target open. Stage a different source row before the timed call.
        if case .go(let file)? = SpeedStep(name), mode == .develop, let dev = MacShellBar.shared.develop,
           let goal = named(file, in: store.images), goal.develop?.frameID == dev.frameID,
           let other = store.images.first(where: { $0.id != goal.id && !$0.isOffline && ($0.kind == .raw || $0.kind == .raster) }) {
            line("setup", ["for_step": name, "from_file": other.fileName])
            MacDevelopOpening.open(other, store: store, into: dev.open)
            let deadline = CACurrentMediaTime() + 60
            while (session?.frameID == dev.frameID || session?.developed == nil), CACurrentMediaTime() < deadline { await pause(0.05) }
        }
        guard mode != destination else { return }
        line("setup", ["for_step": name, "destination": destination.rawValue])
        if destination == .develop, mode == .library {
            let visible = rows
            let row: MacImage?
            if case .go(let file)? = SpeedStep(name) {
                row = visible.first { $0.fileName != file && !$0.isOffline && ($0.kind == .raw || $0.kind == .raster) }
            } else { row = name == "prev" ? visible.dropFirst().first : visible.first }
            if let row { MacLibraryBrowser.shared.click(row.id, command: false, shift: false, in: visible) }
        }
        FilmLabModeProbe.go(destination, model: model)
        let deadline = CACurrentMediaTime() + 30
        while mode != destination || FilmLabMotionFlight.current?.active == true {
            if CACurrentMediaTime() >= deadline { return }
            await pause(0.05)
        }
        await pause(2.5)
    }

    private func measure(_ name: String, round: Int, selected: MacImage?, stripRows: [MacImage]) async {
        step += 1
        stepName = name
        status = "ok"; reason = ""; expectedMode = nil; target = nil; missedFlight = false
        keptFit = nil
        speedFields = [:]
        routeStart = nil
        stages.removeAll(keepingCapacity: true)
        gaps.removeAll(keepingCapacity: true)
        Self.watch?.changeStep(step, name: name)
        let id = OSSignpostID(log: tourLog)
        os_signpost(.begin, log: tourLog, name: "Step", signpostID: id, "%{public}d %{public}@", step, name)
        began = mach_absolute_time()
        previous = began
        line("begin", ["round": round], at: began)
        if let speed = SpeedStep(name) { await perform(speed, selected: selected) }
        else { await perform(name, selected: selected, stripRows: stripRows) }
        if finishing { return }
        await pause(2.5)
        // Slow RAWs retain their own samples beyond the quiet window. A missing delivery stays missing.
        let deadline = CACurrentMediaTime() + 27.5
        while status == "ok", (target != nil && stages["full"] == nil) || !modeSettled {
            if CACurrentMediaTime() >= deadline { status = "incomplete"; reason = "settle timeout"; break }
            await pause(0.05)
        }
        if status == "ok", gaps.isEmpty { miss("No display callbacks during step") }
        if status == "ok", missedFlight { miss("Cell flight fell back to a page transition") }
        let now = mach_absolute_time()
        let tail = TourClock.seconds(previous, now) * 1000
        let stalls = Self.watch?.changeStep(0, name: "setup") ?? 0
        os_signpost(.end, log: tourLog, name: "Step", signpostID: id)
        var result: TourFields = ["round": round, "ms_total": TourClock.seconds(began, now) * 1000,
                                  "frame_gaps_ms": gaps, "tail_ms": tail,
                                  "max_gap_ms": max(tail, gaps.max() ?? 0),
                                  "frames_over_34": gaps.filter { $0 > 34 }.count + (tail > 34 ? 1 : 0),
                                  "frames_over_50": gaps.filter { $0 > 50 }.count + (tail > 50 ? 1 : 0), "stalls_over_50": stalls,
                                  "status": status, "actual_mode": mode?.rawValue ?? "pending"]
        if let target {
            result["file"] = target.fileName
            if let full = stages["full"] { result["settle_ms"] = full }
            if let first = stages.values.min() { result["first_pixels_ms"] = first }
        }
        if let routeStart { result["action_mach"] = routeStart }
        result.merge(speedFields) { _, speed in speed }
        if !reason.isEmpty { result["reason"] = reason }
        if status == "incomplete" { incomplete += 1 }
        if status == "skipped" { skipped += 1 }
        began = 0
        for read in jobReads { await read.value }
        jobReads.removeAll(keepingCapacity: true)
        line("step", result, at: now)
        let metrics = ["ms_total", "first_pixels_ms", "settle_ms", "first_file_ms", "last_file_ms",
                       "files_per_second", "first_viewport_ms", "all_cells_ms", "cards_ms"]
        attempts[name, default: 0] += 1
        if summaries[name] == nil { summaries[name] = [] }
        if status == "ok" {
            summaries[name, default: []].append(result.filter { metrics.contains($0.key) }.compactMapValues { $0 as? Double })
        }
    }

    private var modeSettled: Bool {
        guard let expectedMode else { return true }
        return mode == expectedMode && FilmLabMotionFlight.current?.active != true
    }
    private func skip(_ why: String) { status = "skipped"; reason = why }
    private func miss(_ why: String) { status = "incomplete"; reason = why }

    private func perform(_ name: String, selected: MacImage?, stripRows: [MacImage]) async {
        guard uncovered else { miss("Page covered, cropping or exporting"); return }
        switch name {
        case "library", "back": press(.library)
        case "develop": press(.develop)
        case "personalize": press(.personalize)
        case "grade":
            if ProMode.shared.on { press(.edit) } else { skip("Grading requires Pro") }
        case "export": press(.export)
        case "scroll-down", "scroll-back": await scroll(down: name == "scroll-down")
        case "open", "reopen":
            guard mode == .library, let row = selected else { miss("No selected library cell"); return }
            if name == "open" { firstID = row.id }
            expect(row)
            MacLibraryGo.open(row, model: model)
            let flight = FilmLabMotionFlight.current
            missedFlight = flight?.phase != .flyingIn && flight?.calm != true && !FilmLabFlightOptions.off
            line("route", ["flight": flight.map { String(describing: $0.phase) } ?? "unavailable",
                           "reduce_motion": flight?.calm == true])
        case "next", "prev":
            let live = store.images
            guard mode == .develop, let dev = MacShellBar.shared.develop,
                  let i = live.firstIndex(where: { $0.develop?.frameID == dev.frameID }),
                  live.indices.contains(i + (name == "next" ? 1 : -1)) else { miss("Arrow unavailable"); return }
            let row = live[i + (name == "next" ? 1 : -1)]
            expect(row)
            MacDevelopOpening.open(row, store: store, into: dev.open)
        case "cold", "jpeg", "dng":
            guard mode == .develop, ShellFilmStrip.shown, MacShellBar.shared.develop != nil else {
                miss("Develop strip unavailable"); return
            }
            guard let row = selected else { skip("No eligible different " + name + " row"); return }
            expect(row)
            MacLibraryBrowser.shared.click(row.id, command: false, shift: false, in: stripRows)
        case "exposure": await exposure()
        case "fold-section", "unfold-section":
            guard mode == .develop, MacShellBar.shared.develop?.columnShown == true else { miss("Develop column unavailable"); return }
            let prefs = DevelopPanelPrefs.shared
            guard prefs.filmRowCollapsed != (name == "fold-section") else { skip("Section already in requested state"); return }
            let reduce = FilmLabMotionFlight.current?.reduce ?? UIAccessibility.isReduceMotionEnabled
            withAnimation(FilmLabSectionMotion.animation(reduce)) { prefs.filmRowCollapsed.toggle() }
        case "fold-strip":
            guard mode == .develop, ShellFilmStrip.shown else { miss("Film strip unavailable"); return }
            MacLibraryBrowser.shared.viewerShown.toggle()
        default: miss("Unknown step")
        }
    }

    // Finding a file by type/cache is driver setup, outside the simulated strip click.
    private func stripTarget(_ name: String, in visible: [MacImage]) -> MacImage? {
        guard let dev = MacShellBar.shared.develop else { return nil }
        let others = visible.filter { !$0.isOffline && $0.develop?.frameID != dev.frameID }
        let row: MacImage?
        switch name {
        case "jpeg": row = others.first { $0.kind == .raster && ["jpg", "jpeg"].contains($0.url.pathExtension.lowercased()) }
        case "dng": row = others.first { $0.url.pathExtension.lowercased() == "dng" }
        default:
            let fresh = others.filter { !visited.contains($0.id) && ($0.kind == .raw || $0.kind == .raster) }
            let twentieth = visible.indices.contains(19) ? visible[19].id : nil
            // Source thumbnails for visible cells can already be warm. Prefer a distant RAW
            // without a developed frame, then one whose kept preview is absent. No disk probes.
            let ordinary = fresh.filter { $0.kind == .raw && $0.url.pathExtension.lowercased() != "dng" }
            let candidates = ordinary.isEmpty ? fresh : ordinary
            let unadopted = candidates.filter { $0.develop == nil }
            let noPreview = candidates.first { item in
                guard let id = item.develop?.frameID else { return false }
                return model.library.frame(id)?.shownDevelop == nil
            }
            let uncached = unadopted.filter { ThumbnailStore.shared.cachedAny(.file($0.url)) == nil }
            let preferred = uncached.first { $0.id == twentieth } ?? uncached.first
            let next = unadopted.first { $0.id == twentieth } ?? unadopted.first
            row = preferred ?? next ?? noPreview ?? fresh.first { $0.id == twentieth } ?? candidates.first
        }
        return row
    }

    private func press(_ destination: WorkspaceMode) {
        expectedMode = destination
        FilmLabModeProbe.go(destination, model: model)
    }

    private func expect(_ row: MacImage, named: Bool = false) {
        target = row
        expectedMode = .develop
        var id = row.develop?.frameID
        if named, id == nil {
            model.macLibrary.refreshFrameIndex()
            id = model.macLibrary.frameID(path: row.url.path, variant: row.variant, primary: row.isPrimaryVariant)
        }
        let frame = id.flatMap { model.library.frame($0) }
        line("target", ["file": row.fileName, "row": row.id.image, "kind": row.kind.rawValue,
                        "had_frame": frame != nil, "had_develop": seenDevelop.contains(row.id) || row.develop?.state == .developed || frame?.developed != nil, "had_kept_preview": frame?.shownDevelop != nil,
                        "source_thumbnail_cached": ThumbnailStore.shared.cachedAny(.file(row.url)) != nil,
                        "visited": visited.contains(row.id)])
        visited.insert(row.id)
    }

    private func scroll(down: Bool) async {
        guard mode == .library, let grid = MacPerfProbe.gridView, grid.window != nil else { miss("Library grid unavailable"); return }
        let top = -grid.adjustedContentInset.top
        let bottom = max(top, grid.contentSize.height - grid.bounds.height + grid.adjustedContentInset.bottom)
        let from = grid.contentOffset.y
        if down { scrollOrigin = from }
        let to = down ? min(bottom, from + 2500) : min(bottom, max(top, scrollOrigin ?? top))
        guard abs(to - from) >= 1 else { skip("Grid at limit"); return }
        let start = CACurrentMediaTime()
        while true {
            guard grid.window != nil, grid === MacPerfProbe.gridView else { miss("Grid unmounted during scroll"); return }
            let progress = min(1, CACurrentMediaTime() - start)
            grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: from + (to - from) * CGFloat(progress)), animated: false)
            if progress == 1 { break }
            await pause(1.0 / 60)
        }
        line("offset", ["from_y": Double(from), "to_y": Double(grid.contentOffset.y)])
    }
    private func exposure() async {
        guard mode == .develop, let dev = MacShellBar.shared.develop, dev.columnShown,
              let session = model.openSession(dev.frameID) else { miss("No live Develop controls"); return }
        let binding = session.binding(\.params.exposureCompensationEV)
        let editing = session.editing(.shoot)
        let saved = binding.wrappedValue
        let delta = saved > 7 ? -1.0 : 1.0
        editing(true)
        defer { editing(false) }
        let start = CACurrentMediaTime()
        var sample = 0, writes = 0
        while sample < 60 {
            let delay = start + Double(sample + 1) / 60 - CACurrentMediaTime()
            if delay > 0 { await pause(delay) }
            // A stalled UI coalesces drag events. Never burst missed writes into one main turn.
            sample = min(60, max(sample + 1, Int((CACurrentMediaTime() - start) * 60)))
            binding.wrappedValue = saved + delta * Double(min(sample, 60 - sample)) / 30
            writes += 1
        }
        line("gesture", ["writes": writes, "restored_ev": binding.wrappedValue])
    }

    private func frame() {
        guard began != 0 else { return }
        let now = mach_absolute_time()
        gaps.append(TourClock.seconds(previous, now) * 1000)
        previous = now
        sampleSpeed?(now)
        guard let target, stages["full"] == nil else { return }
        if let flight = FilmLabMotionFlight.current, flight.inward, flight.active, flight.rowID == target.id,
           flight.surface?.hasPlate == true {
            stage("tile", signal: "flight plate", at: now)
        }
        guard mode == .develop, let dev = MacShellBar.shared.develop, let frame = model.library.frame(dev.frameID),
              FilmLabMotionFlight.current?.active != true else { return }
        if let known = target.develop?.frameID {
            guard known == dev.frameID else { return }
        } else {
            guard target.url == frame.picture.fileURL,
                  frame.variant == target.variant || (target.isPrimaryVariant && frame.variant == nil) else { return }
        }
        let live = model.openSession(frame.id)?.developed
        if let keptFit, live?.stamp == keptFit.stamp {
            stage("full", signal: "kept fit bitmap confirmed by live stamp", at: keptFit.tick, confirmed: now)
            return
        }
        for receipt in FilmLabPerfPixels.Marker.mounted.allObjects where receipt.frameID == frame.id && receipt.visible {
            if let window = FilmLabMotionFlight.current?.surface?.window, receipt.window !== window { continue }
            guard let ref = receipt.picture, let shown = receipt.image else { continue }
            let cache = ThumbnailStore.shared
            let exact = receipt.pixels.flatMap { cache.cached(ref, maxPixel: $0) } === shown
            guard exact || cache.cachedAny(ref) === shown else { continue } // FramePicture may still hold the previous image.
            if live?.picture == ref {
                stage("full", signal: "live fit render in mounted FramePicture", at: now)
            } else {
                let edge = max(shown.size.width, shown.size.height) * shown.scale
                let fits = exact || receipt.pixels.map { edge >= CGFloat($0) } == true
                if fits, let saved = frame.shownDevelop, ref == saved.picture, keptFit?.stamp != saved.stamp {
                    keptFit = (saved.stamp, now)
                }
                stage(fits ? "preview" : "tile", signal: "mounted canvas bitmap", at: now)
            }
        }
    }

    private func stage(_ value: String, signal: String, at now: UInt64, confirmed: UInt64? = nil) {
        guard stages[value] == nil else { return }
        let ms = TourClock.seconds(routeStart ?? began, now) * 1000
        stages[value] = ms
        if value == "full", let target { seenDevelop.insert(target.id) }
        var fields: TourFields = ["stage": value, "ms": ms, "signal": signal, "file": target?.fileName ?? ""]
        if let confirmed { fields["confirmed_mach"] = confirmed }
        line("stage", fields, at: now)
    }
    private func finish(error: String? = nil) {
        guard !finishing else { return }
        finishing = true
        link?.invalidate()
        link = nil
        let ranked = Self.watch?.stop() ?? []
        var fields: TourFields = ["worst_stalls": ranked, "steps_run": step, "incomplete": incomplete, "skipped": skipped]
        if let error { fields["error"] = error }
        for (name, samples) in summaries.sorted(by: { $0.key < $1.key }) {
            var stats: [String: [String: Double]] = [:]
            for key in Set(samples.flatMap { $0.keys }) {
                let xs = samples.compactMap { $0[key] }.sorted()
                let mid = xs.count / 2
                stats[key] = ["n": Double(xs.count), "median": (xs[mid] + xs[(xs.count - 1) / 2]) / 2,
                              "min": xs[0], "max": xs[xs.count - 1]]
            }
            line("step_summary", ["step_name": name, "attempts": attempts[name] ?? 0, "n": samples.count, "metrics": stats])
        }
        line("summary", fields)
        writer.finish(error == nil ? 0 : 2)
    }
}

// Only descendants of the measured Develop canvas get this ID. An old page, a stock card or
// the library drawing the same photo cannot satisfy a step's presentation receipt.
private struct FilmLabPerfFrameKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}
extension EnvironmentValues {
    var filmLabPerfFrame: UUID? {
        get { self[FilmLabPerfFrameKey.self] }
        set { self[FilmLabPerfFrameKey.self] = newValue }
    }
}

struct FilmLabPerfBitmap: View {
    @Environment(\.filmLabPerfFrame) private var frame
    let picture: PictureRef?
    let image: UIImage?
    let pixels: Int?
    var body: some View {
        if frame == nil, FilmLabPerfTour.samplesThumbs, let image {
            FilmLabPerfDrawn(image: image.cgImage)
                .allowsHitTesting(false).accessibilityHidden(true)
        } else if let frame, let picture, let image {
            FilmLabPerfPixels(frame: frame, picture: picture, image: image, pixels: pixels)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct FilmLabPerfPixels: UIViewRepresentable {
    let frame: UUID
    let picture: PictureRef
    let image: UIImage
    let pixels: Int?
    final class Marker: UIView {
        static let mounted = NSHashTable<Marker>.weakObjects()
        var frameID: UUID?, picture: PictureRef?, pixels: Int?
        weak var image: UIImage?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { Self.mounted.add(self) } else { Self.mounted.remove(self) }
        }
        var visible: Bool {
            guard let window, !bounds.isEmpty, convert(bounds, to: window).intersects(window.bounds) else { return false }
            var ancestor: CALayer? = layer
            while let current = ancestor {
                let displayed = current.presentation() ?? current
                if displayed.isHidden || displayed.opacity < 0.01 { return false }
                ancestor = current.superlayer
            }
            return true
        }
    }
    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Marker, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    func updateUIView(_ view: Marker, context: Context) {
        view.frameID = frame; view.picture = picture; view.image = image; view.pixels = pixels
    }
}

private extension FilmLabPerfTour {
    func readyListing() async -> Bool {
        let deadline = CACurrentMediaTime() + 60
        var lastRevision: MacLibraryRowsRevision?, stable = 0
        while true {
            if store.selectedSource != nil {
                guard requireIsolatedLibrary() else { return false }
                if let problem = store.activity.problem, folderSource != nil { finish(error: problem); return false }
                if let first = store.images.first, store.activity.working == nil,
                   folderSource == nil || first.id.source == folderID {
                    if folderSource == nil { break }
                    let revision = model.macLibrary.rowsRevision
                    stable = lastRevision == revision ? stable + 1 : 0
                    lastRevision = revision
                    if stable >= 3 { break }
                } else { stable = 0 }
            }
            if CACurrentMediaTime() >= deadline { finish(error: store.activity.problem ?? "Catalog did not become ready"); return false }
            await pause(0.1)
        }
        FilmLabHome.shared.shown = false
        FilmLabHome.shared.welcome = false
        while store.hasMore {
            let before = store.images.count
            await store.loadMore()
            guard requireIsolatedLibrary() else { return false }
            guard store.images.count > before else { finish(error: "Catalog paging made no progress"); return false }
        }
        return true
    }
}

private enum SpeedStep {
    case open(String), go(String), edit(String), cards(paper: Bool), thumbs
    case export(ExportRecipe.Format, edge: Bool, hdr: Bool), batch(Int, ExportRecipe.Format)

    var exports: Bool {
        switch self { case .export, .batch: true; default: false }
    }

    init?(_ name: String) {
        let pair = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if pair.count == 1 {
            switch name {
            case "cards", "paper-cards": self = .cards(paper: name == "paper-cards")
            case "thumbs": self = .thumbs
            default: return nil
            }
            return
        }
        guard pair.count == 2, !pair[1].isEmpty else { return nil }
        let arg = String(pair[1])
        func format(_ value: String) -> ExportRecipe.Format? {
            guard ["jpeg", "heif", "tiff"].contains(value) else { return nil }
            return ExportRecipe.Format(rawValue: value.uppercased())
        }
        switch pair[0] {
        case "open", "goto":
            guard !arg.contains("/") else { return nil }
            self = pair[0] == "open" ? .open(arg) : .go(arg)
        case "edit":
            guard ["exposure", "wb", "film", "paper", "grain", "halation", "wheel"].contains(arg) else { return nil }
            self = .edit(arg)
        case "export":
            let parts = arg.components(separatedBy: "+"), flags = Set(parts.dropFirst())
            guard let fmt = format(parts[0]), flags.isSubset(of: ["edge", "hdr"]), flags.count == parts.count - 1 else { return nil }
            self = .export(fmt, edge: flags.contains("edge"), hdr: flags.contains("hdr"))
        case "export-batch":
            let parts = arg.components(separatedBy: ":")
            guard parts.count <= 2, let n = Int(parts[0]), n > 0,
                  let fmt = format(parts.count == 2 ? parts[1] : "jpeg") else { return nil }
            self = .batch(n, fmt)
        default: return nil
        }
    }
}

private extension FilmLabPerfTour {
    func prepareSource() async -> Bool {
        guard let path = FilmLabCheckArgs.value("--filmlab-perf-tour-source"), path.hasPrefix("/"),
              let directory = FilmLabCheckOutput.resolvedDirectory(path), let root = FilmLabCheckOutput.container,
              Self.previewDirectoryIsInside(CatalogSourcesStore.ownLibraries, root: root),
              Self.previewDirectoryIsInside(ImportService.previews, root: root) else {
            finish(error: "Expected an absolute source directory and an isolated check-copy library store"); return false
        }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        guard MacLibraryDocuments.kind(of: url) == nil, CaptureOneSource.kind(of: url) == nil else {
            finish(error: "Source must be a folder of pictures"); return false
        }
        await store.start()
        let deadline = CACurrentMediaTime() + 60
        // The window may already be starting the store. Its second start() returns immediately,
        // and activity is still idle while the first call checks source availability. That call
        // restores its saved selection after sourceStatus.start() completes.
        while !model.macLibrary.sourceStatus.ready || store.activity.working != nil {
            guard CACurrentMediaTime() < deadline else { finish(error: "Initial source still busy"); return false }
            await pause(0.05)
        }
        // Reopening a known path selects its saved catalog. Check it BEFORE store.open can use it.
        for known in store.sources {
            guard let path = known.path, CatalogSourcesStore.key(path) == CatalogSourcesStore.key(directory)
                || FilmLabCheckOutput.matchesDirectory(path, canonical: directory) else { continue }
            guard known.kind == .folder, let home = known.previewHome,
                  Self.previewDirectoryIsInside(home.root, root: root), Self.previewDirectoryIsInside(home.folder, root: root) else {
                finish(error: "Registered folder catalog outside the check copy"); return false
            }
        }
        folderSource = directory
        model.router.toLibrary()
        FilmLabHome.shared.shown = false
        FilmLabHome.shared.welcome = false
        model.macLibrary.move.notNow()
        FilmLabRollFilterState.shared.current = .all
        FilmLabRollFilterState.shared.label = nil
        return true
    }

    func openSource() async -> Bool {
        guard let folderSource else { return false }
        folderID = nil
        do {
            let source = try await store.open(URL(fileURLWithPath: folderSource, isDirectory: true))
            folderID = source.id
            // open() awaits selection. A different source here means selection was superseded.
            guard requireIsolatedLibrary() else { return false }
            line("source", ["folder": folderSource, "catalog": source.libraryPath ?? "", "rows": store.images.count])
            return true
        } catch {
            finish(error: error.localizedDescription)
            return false
        }
    }

    func named(_ name: String, in rows: [MacImage]) -> MacImage? {
        let found = rows.filter { $0.fileName == name && !$0.isOffline }
        return found.count == 1 ? found[0] : nil
    }

    func chainRecords() {
        let previous = model.scheduler.onRecord
        model.scheduler.onRecord = { [weak self] record in
            previous?(record)
            guard let self, self.began != 0 else { return }
            let now = mach_absolute_time()
            var fields: TourFields = ["job_id": record.jobID.uuidString, "kind": record.kind, "tier": record.tier,
                                      "megapixels": record.megapixels, "outcome": record.outcome, "waits": record.waits]
            fields["ran"] = record.ran
            fields["measuredSeconds"] = record.measuredSeconds
            if let job = self.model.scheduler.snapshot(jobID: record.jobID)?.job {
                fields["frame_id"] = job.frameID.uuidString
                fields["slot"] = job.slot
            }
            if let m = record.measurement {
                fields["decoder"] = m.decodedBy
                fields["decodeSeconds"] = m.decodeSeconds
                fields["openSeconds"] = m.openSeconds
                fields["renderSeconds"] = m.renderSeconds
                fields["deliverSeconds"] = m.deliverSeconds
                fields["nodeMilliseconds"] = m.nodeMilliseconds
                if let size = m.opened { fields["opened_size"] = [size.width, size.height] }
            }
            // record() precedes finish() in the same scheduler turn. The retained outcome has
            // the exact dimensions, including sizes rounded to within two pixels of the plan.
            if record.outcome == "done" {
                self.jobReads.append(Task { @MainActor in
                    if case .finished(let r) = await self.model.scheduler.outcome(of: record.jobID) {
                        fields["rendered_size"] = [r.size.width, r.size.height]
                    }
                    self.line("job", fields, at: now)
                })
            } else { self.line("job", fields, at: now) }
        }
    }

    var session: OpenFrameSession? {
        guard let dev = MacShellBar.shared.develop, MacShellPath.develop(model.router.path) != nil else { return nil }
        return model.openSession(dev.frameID)
    }

    func perform(_ step: SpeedStep, selected: MacImage?) async {
        guard uncovered else { miss("Page covered, cropping or exporting"); return }
        switch step {
        case .open:
            guard mode == .library, let selected, MacLibraryBrowser.shared.focus == selected.id else {
                miss("Named library row missing, ambiguous or unavailable"); return
            }
            if firstID == nil { firstID = selected.id }
            expect(selected, named: true)
            routeStart = mach_absolute_time()
            MacLibraryGo.choose(.develop, rows: rows, model: model)
        case .go(let file):
            guard mode == .develop, let dev = MacShellBar.shared.develop, let row = named(file, in: store.images) else {
                miss("Named Develop row missing, ambiguous or unavailable"); return
            }
            guard row.develop?.frameID != dev.frameID else { skip("Already on that row"); return }
            expect(row, named: true)
            routeStart = mach_absolute_time()
            MacDevelopOpening.open(row, store: store, into: dev.open)
        case .edit(let kind): await timedEdit(kind)
        case .cards(let paper): await cards(paper: paper)
        case .thumbs: await thumbs()
        case .export(let format, let edge, let hdr): await export(format, edge: edge, hdr: hdr, count: nil)
        case .batch(let count, let format): await export(format, edge: false, hdr: false, count: count)
        }
    }

    func elapsed(_ start: UInt64, _ end: UInt64 = mach_absolute_time()) -> Double {
        TourClock.seconds(start, end) * 1000
    }
}

// Only the selected edit is changed. The initial value is reserved as well as every
// subsequent value, including across photos. A finite shelf/ruler can run out.
private extension FilmLabPerfTour {
    func nextValue(_ kind: String, current: Double, increment: Double, range: ClosedRange<Double>) -> Double? {
        func key(_ n: Double) -> String { String(Int((n * 10000).rounded())) }
        usedValues[kind, default: []].insert(key(current))
        let count = Int((range.upperBound - range.lowerBound) / increment) + 1
        for sign in [1.0, -1.0] {
            for i in 1...count {
                let n = (10000 * (current + sign * increment * Double(i))).rounded() / 10000
                if !range.contains(n) { break }
                if usedValues[kind, default: []].insert(key(n)).inserted { return n }
            }
        }
        return nil
    }

    func editAction(_ kind: String, _ s: OpenFrameSession) -> (() -> Void)? {
        let p = s.edit.params
        if kind == "film" || kind == "paper" {
            let catalog = StockCatalog.shared
            if kind == "paper", catalog.isSlide(p.filmStock) { return nil }
            let stocks = kind == "film" ? catalog.films.filter { StockShelf.negative.holds($0) }
                : catalog.papers.filter { catalog.canPrint(film: p.filmStock, on: $0.id) }
            let current = kind == "film" ? p.filmStock : p.printStock
            usedValues[kind, default: []].insert(current)
            let start = stocks.firstIndex { $0.id == current }.map { $0 + 1 } ?? 0
            for i in stocks.indices {
                let id = stocks[(i + start) % stocks.count].id
                guard usedValues[kind, default: []].insert(id).inserted else { continue }
                speedFields["value"] = id
                return { s.change { if kind == "film" { $0.params.load(film: id) } else { $0.params.print(on: id) } } }
            }
            return nil
        }
        let current: Double, increment: Double, range: ClosedRange<Double>
        switch kind {
        case "exposure": (current, increment, range) = (p.exposureCompensationEV, 0.07, -8...8)
        case "wb": (current, increment, range) = (s.edit.decode.temperature, 150, 2000...10000)
        case "grain": (current, increment, range) = (p.effects.grain, 0.05, EffectStrengths.grainRange)
        case "halation": (current, increment, range) = (p.effects.halation, 0.05, EffectStrengths.halationRange)
        case "wheel": (current, increment, range) = (s.edit.adjustments.colorBalance.midtones.hue, 3, 0...359.99)
        default: return nil
        }
        guard let n = nextValue(kind, current: current, increment: increment, range: range) else { return nil }
        speedFields["value"] = n
        if kind == "wheel" {
            return {
                s.beganEdit()
                s.moveEdit {
                    $0.colorBalance.midtones.hue = n
                    $0.colorBalance.midtones.saturation = max(0.08, $0.colorBalance.midtones.saturation)
                }
                s.endedEdit()
            }
        }
        return {
            s.began(.shoot)
            s.change {
                switch kind {
                case "exposure": $0.params.exposureCompensationEV = n
                case "wb": $0.decode.setTemperature(n)
                case "grain": $0.params.effects.grain = n; $0.params.grainActive = true
                default: $0.params.effects.halation = n
                }
            }
            s.ended()
        }
    }

    func timedEdit(_ kind: String) async {
        guard mode == .develop, let s = session, let frame = s.frame, !frame.isComposite else {
            miss("Expected an open single photograph"); return
        }
        guard kind == "wheel" || s.edit.appliesFilm || kind == "wb", kind != "wb" || frame.isRAW,
              kind != "paper" || !StockCatalog.shared.isSlide(s.edit.params.filmStock),
              kind != "halation" || s.edit.params.halationActive,
              kind != "wheel" || s.edit.adjustments.enabled else { skip("Control inactive for this photo"); return }
        let settle = CACurrentMediaTime() + 60
        while s.developed == nil || s.isCatchingUp {
            if CACurrentMediaTime() >= settle { miss("Initial develop did not settle"); return }
            await pause(0.025)
        }
        guard let before = s.developed, let action = editAction(kind, s) else { skip("No unused eligible value"); return }
        let live = s.layer2, beforeLayer = live.shown
        let beforePixels = Set(FilmLabPerfPixels.Marker.mounted.allObjects.compactMap { marker in
            marker.frameID == frame.id && marker.visible ? marker.image.map(ObjectIdentifier.init) : nil
        })
        let receipt = LayerReceipt()
        let hdrReceipt = HDRReceipt()
        if live.isActive || kind == "wheel" { receipt.watch(live) }
        defer { receipt.active = false }
        guard requireIsolatedLibrary(), self.session === s, uncovered else { miss("Open frame changed during setup"); return }
        let start = mach_absolute_time()
        action()
        let wanted = s.shownEdit
        guard let stamp = model.darkroom.stamp(frame, edit: wanted, longEdge: frame.previewDevelopLongEdge(wanted)),
              kind == "wheel" || stamp != before.stamp else { miss("Edit did not produce a distinct render stamp"); return }
        speedFields["file"] = frame.fileName
        speedFields["expected_stamp"] = stamp
        speedFields["action_mach"] = start
        sampleSpeed = { [self] tick in
            guard session === s, uncovered, let developed = s.developed else { return }
            let markers = FilmLabPerfPixels.Marker.mounted.allObjects.filter {
                $0.frameID == frame.id && $0.visible && $0.image != nil &&
                    $0.picture.flatMap { ThumbnailStore.shared.cachedAny($0) } === $0.image
            }
            guard let canvas = markers.first else { return }
            let base = markers.first { $0.picture == developed.picture }
            var fresh = markers.contains { marker in
                marker.image.map { !beforePixels.contains(ObjectIdentifier($0)) } == true
            }
            var exact = base != nil && developed.stamp == stamp && s.shownAdjustments == wanted.adjustments
            var presentedAt = tick
            if live.isActive, let image = live.shown {
                exact = exact && receipt.picture == developed.picture && receipt.image === image && live.shownAdjustments == wanted.adjustments
                let shown = presentation(image, in: canvas, look: HDRLook.of(wanted, s.hdr), receipt: hdrReceipt, verify: exact, tick: &presentedAt)
                fresh = image !== beforeLayer && shown != .absent
                exact = exact && shown == .finished
            } else if live.isActive {
                exact = false
            } else if wanted.hdr, let cg = base?.image?.cgImage {
                let shown = presentation(cg, in: canvas, look: HDRLook.of(wanted, s.hdr), receipt: hdrReceipt, verify: exact, tick: &presentedAt)
                fresh = fresh && shown != .absent
                exact = exact && shown == .finished
            }
            if hdrReceipt.flattened {
                skip("Canvas presentation is flattened; no HDR bitmap is available to verify")
                sampleSpeed = nil
                return
            }
            if fresh, speedFields["first_pixels_ms"] == nil { speedFields["first_pixels_ms"] = elapsed(start, presentedAt) }
            if fresh && exact {
                speedFields["settle_ms"] = elapsed(start, presentedAt)
                sampleSpeed = nil
            }
        }
        let deadline = CACurrentMediaTime() + 60
        while sampleSpeed != nil, CACurrentMediaTime() < deadline { await pause(0.025) }
        if sampleSpeed != nil { miss("No visible canvas receipt matching the committed edit"); sampleSpeed = nil }
    }

    // Layer2Live publishes shown only when its worker's input equals live.picture. Read
    // the input at that publication: after a source switch the old composite can still
    // cover the new base and checking the current input alone would accept it.
    @MainActor final class LayerReceipt {
        var active = true
        private(set) var picture: PictureRef?
        private(set) weak var image: CGImage?

        func watch(_ live: Layer2Live) {
            withObservationTracking { _ = live.shown } onChange: { [weak self, weak live] in
                MainActor.assumeIsolated {
                    guard let self, self.active, let live else { return }
                    let input = live.picture
                    Task { @MainActor in
                        guard self.active else { return }
                        if live.picture == input { self.picture = input; self.image = live.shown }
                        self.watch(live)
                    }
                }
            }
        }
    }

    enum Presentation { case absent, first, finished }

    /// Release has no HDRImageProbe. The HDR layer contains the PQ rendition, whose identity differs
    /// from its SDR source. Verify the presented bytes off-main and credit the tick we saw them on.
    @MainActor final class HDRReceipt {
        private var source: CGImage?
        private var look: HDRLook?
        private var weight = 0.0
        private var expected: CGImage?
        private let tested = NSHashTable<CGImage>(options: [.weakMemory, .objectPointerPersonality])
        private var matched: CGImage?
        private var work: Task<Void, Never>?
        private(set) var verifiedAt: UInt64?
        private var unobservableSince: UInt64?
        private(set) var flattened = false

        func check(_ image: CGImage, look: HDRLook, weight: Double, drawn: [CGImage], sdrVisible: Bool, tick: UInt64) -> Bool {
            if source !== image || self.look != look || self.look?.tables != look.tables || self.weight != weight {
                work?.cancel(); work = nil
                source = image; self.look = look; self.weight = weight
                expected = nil; tested.removeAllObjects(); matched = nil; verifiedAt = nil; unobservableSince = nil
            }
            // A flattened SwiftUI subtree exposes neither the source nor its rendition. Leave the
            // measurement ungraded after the tour's quiet interval instead of reporting a settle time.
            let sameSize = drawn.filter { $0.width == image.width && $0.height == image.height }
            if sdrVisible || !sameSize.isEmpty { unobservableSince = nil }
            else {
                let since = unobservableSince ?? tick
                unobservableSince = since
                flattened = TourClock.seconds(since, tick) >= 2.5
            }
            if let matched, drawn.contains(where: { $0 === matched }) { return true }
            let candidates = sameSize.filter { !tested.contains($0) }
            guard work == nil, !candidates.isEmpty else { return false }
            let kept = expected
            work = Task {
                let (reference, match) = await Task.detached(priority: .utility) {
                    let reference = kept ?? (try? HDRRendition.show(HDRRendition.prepare(image, look: look), weight: weight))
                    guard let reference, let bytes = reference.dataProvider?.data else { return (reference, nil as CGImage?) }
                    let match = candidates.first { candidate in
                        if #available(macCatalyst 18, *), candidate.contentHeadroom != reference.contentHeadroom { return false }
                        return candidate.colorSpace == reference.colorSpace && candidate.bitmapInfo == reference.bitmapInfo &&
                            candidate.bytesPerRow == reference.bytesPerRow &&
                            candidate.dataProvider?.data.map { CFEqual($0, bytes) } == true
                    }
                    return (reference, match)
                }.value
                guard !Task.isCancelled else { return }
                expected = reference
                for candidate in candidates { tested.add(candidate) }
                work = nil
                if let match { matched = match; verifiedAt = tick }
            }
            return false
        }
    }

    func presentation(_ image: CGImage, in base: UIView, look: HDRLook?, receipt: HDRReceipt, verify: Bool, tick: inout UInt64) -> Presentation {
        #if DEBUG
        if let entry = HDRImageProbe.drawn.values.filter({ $0.given === image }).max(by: { $0.at < $1.at }) {
            if entry.hdr { return entry.renditionOf === image ? .finished : .absent }
            return entry.weight <= 0.001 ? .finished : .first
        }
        #endif
        guard let window = base.window else { return .absent }
        let box = base.convert(base.bounds, to: window)
        let drawn = FilmLabPerfDrawn.visible(in: window, clip: box, readsHDR: look != nil)
        let sdr = drawn.pixels[ObjectIdentifier(image)] != nil
        if let look, case let weight = look.weight(headroom: HDRScreen.shared.shown), weight > 0.001 {
            if verify, receipt.check(image, look: look, weight: weight, drawn: drawn.renditions, sdrVisible: sdr, tick: tick) {
                tick = receipt.verifiedAt ?? tick
                return .finished
            }
            return sdr ? .first : .absent
        }
        return sdr ? .finished : .absent
    }
}

private extension FilmLabPerfTour {
    func export(_ format: ExportRecipe.Format, edge: Bool, hdr: Bool, count: Int?) async {
        guard let folderPath = exportFolder, FilmLabCheckOutput.scratchDirectory(folderPath) == folderPath,
              !MacExportRun.shared.isRunning else { miss("Export folder unavailable or exporter busy"); return }
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        let ids: [UUID]
        if let count {
            let chosen = Array(store.images.prefix(count))
            guard chosen.count == count, chosen.allSatisfy({ !$0.isOffline }) else { miss("Batch rows unavailable"); return }
            do {
                let made = try await store.frames(for: chosen.map(\.id), focus: nil)
                ids = chosen.compactMap { made.frames[$0.id] }
            } catch { miss(error.localizedDescription); return }
            guard ids.count == count else { miss("Batch adoption incomplete"); return }
        } else {
            guard let s = session, let frame = s.frame, frame.original.isAvailable else { miss("No open original"); return }
            var desired = s.edit
            // These are frame edits, not recipe switches. Keep existing choices for unrequested flags.
            if edge { desired.filmEdge.active = true }
            if hdr { desired.hdr = true }
            if hdr {
                let support = HDRGain.export(for: desired, format: format)
                guard support.map else { skip(support.why ?? "HDR unavailable"); return }
            }
            guard !edge || desired.filmEdge.effective else { skip("Film edge unavailable"); return }
            let changed = s.edit.filmEdge.active != desired.filmEdge.active || s.edit.hdr != desired.hdr
            speedFields["edge_before"] = s.edit.filmEdge.active
            speedFields["hdr_before"] = s.edit.hdr
            if changed {
                s.change { if edge { $0.filmEdge.active = true }; if hdr { $0.hdr = true } }
            }
            speedFields["frame_changed"] = changed
            speedFields["frame_edge"] = desired.filmEdge.effective
            speedFields["frame_hdr"] = desired.hdr
            guard s.frame?.edit.filmEdge.effective == desired.filmEdge.effective, s.frame?.edit.hdr == desired.hdr else {
                miss("Frame did not accept export switches"); return
            }
            ids = [frame.id]
        }
        guard requireIsolatedLibrary(), ids.allSatisfy({ model.library.frame($0)?.original.isAvailable == true }) else {
            miss("Full-size originals unavailable"); return
        }
        let run = MacExportRun.shared
        var recipe = ExportRecipe()
        recipe.format = format; recipe.size = .full; recipe.colour = .sRGB; recipe.destination = .files
        let log = FilmLabPerfWriterPhases()
        let start = mach_absolute_time()
        guard run.start(ids, recipe: recipe, folder: folder, exporter: model.exporter) else { miss("Exporter refused run"); return }
        speedFields["action_mach"] = start
        speedFields["format"] = format.rawValue
        let capped = model.exporter.batch?.items.filter { $0.cappedFrom != nil }.map(\.fileName) ?? []
        var seen = Set<Int>(), saved: [URL] = []
        let deadline = CACurrentMediaTime() + 2400
        while true {
            let now = mach_absolute_time()
            for item in run.lines where !seen.contains(item.id) {
                guard case .saved(let url) = item.state else { continue }
                seen.insert(item.id)
                guard url.deletingLastPathComponent().standardizedFileURL.path == folder.path,
                      FileManager.default.fileExists(atPath: url.path) else { miss("Placed file missing"); continue }
                saved.append(url)
                let ms = elapsed(start, now)
                line("file_saved", ["index": item.id, "frame_id": item.frameID?.uuidString ?? "",
                                    "file": url.path, "ms": ms], at: now)
                if saved.count == 1 { speedFields["first_file_ms"] = ms }
                speedFields["last_file_ms"] = ms
            }
            if !run.isRunning { break }
            if CACurrentMediaTime() >= deadline {
                if !run.stopping { run.stop(); miss("Export timed out") }
                if CACurrentMediaTime() >= deadline + 30 { finish(error: "Exporter did not stop after timeout"); return }
            }
            await pause(0.01)
        }
        speedFields["files"] = saved.count
        speedFields["writer_phases_seconds"] = await log.read()
        if !capped.isEmpty { speedFields["capped_files"] = capped; miss("Exporter capped full size") }
        if saved.count != ids.count { miss("Placed \(saved.count) of \(ids.count): " + run.problems.compactMap(\.problem).joined(separator: ", ")) }
        if let ms = speedFields["last_file_ms"] as? Double, ms > 0 {
            speedFields["files_per_second"] = Double(saved.count) * 1000 / ms
        }
        if hdr, let url = saved.first {
            let hasMap = await Task.detached {
                CGImageSourceCreateWithURL(url as CFURL, nil).map { HDRGainMap.present(in: $0) } ?? false
            }.value
            speedFields["saved_hdr_map"] = hasMap
            if !hasMap { miss("Placed file lacks requested HDR gain map") }
        }
    }
}

// SwiftUI can put a CGImage directly in the presentation layer tree. When it flattens
// a subtree there is no bitmap identity to read there. A check-only background at the
// image branch can supply the same receipt (including MacFileThumb's camera-cropped copy).
struct FilmLabPerfDrawn: UIViewRepresentable {
    var image: CGImage?
    var file: URL? = nil
    final class Marker: UIView {
        static let mounted = NSHashTable<Marker>.weakObjects()
        weak var bitmap: CGImage?
        var file: URL?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { Self.mounted.add(self) } else { Self.mounted.remove(self) }
        }
    }
    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }
    func updateUIView(_ marker: Marker, context: Context) { marker.bitmap = image; marker.file = file }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Marker, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    struct Visible {
        var pixels: [ObjectIdentifier: [CGRect]] = [:]
        var files: [URL: [CGRect]] = [:]
        var renditions: [CGImage] = []
    }

    @MainActor static func visible(in view: UIView, clip: CGRect, readsHDR: Bool = false) -> Visible {
        var visible = Visible()
        guard let window = view.window else { return visible }
        let root = window.layer.presentation() ?? window.layer
        func walk(_ node: CALayer, _ clip: CGRect) {
            guard !node.isHidden, node.opacity > 0.01 else { return }
            let box = node.convert(node.bounds, to: root).intersection(clip)
            if !box.isEmpty, let contents = node.contents {
                visible.pixels[ObjectIdentifier(contents as AnyObject), default: []].append(box)
                if readsHDR, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
                    let cg = contents as! CGImage
                    if cg.bitsPerPixel == 64, cg.bitsPerComponent == 16 { visible.renditions.append(cg) }
                }
            }
            let childClip = node.masksToBounds ? box : clip
            if !childClip.isEmpty { for child in node.sublayers ?? [] { walk(child, childClip) } }
        }
        // Limit the scan to the measured view, including clipping/opacity inherited above it.
        var area = clip.intersection(window.bounds)
        var ancestor: UIView? = view
        while let v = ancestor {
            let layer = v.layer.presentation() ?? v.layer
            if layer.isHidden || layer.opacity < 0.01 { return visible }
            if v.clipsToBounds { area = area.intersection(v.convert(v.bounds, to: window)) }
            ancestor = v.superview
        }
        if !area.isEmpty { walk(view.layer.presentation() ?? view.layer, area) }
        for m in Marker.mounted.allObjects where m.isDescendant(of: view) {
            guard let cg = m.bitmap else { continue }
            var box = m.convert(m.bounds, to: window).intersection(area)
            var parent: UIView? = m
            while let p = parent, !box.isEmpty {
                let layer = p.layer.presentation() ?? p.layer
                if layer.isHidden || layer.opacity <= 0.01 { box = .null; break }
                if p.clipsToBounds { box = box.intersection(p.convert(p.bounds, to: window)) }
                parent = p.superview
            }
            if !box.isEmpty {
                visible.pixels[ObjectIdentifier(cg), default: []].append(box)
                if let file = m.file { visible.files[file, default: []].append(box) }
            }
        }
        return visible
    }
}

private extension FilmLabPerfTour {
    func cards(paper: Bool) async {
        guard mode == .develop, let s = session, let dev = MacShellBar.shared.develop, s.edit.appliesFilm else {
            skip("No stock panel for this frame"); return
        }
        let prefs = DevelopPanelPrefs.shared
        speedFields["was_folded"] = paper ? prefs.paperRowCollapsed : prefs.filmRowCollapsed
        let start = mach_absolute_time()
        if !dev.columnShown { dev.toggleColumn() }
        s.pageNavigation.select(DevelopStep.filmAndPaper)
        if paper { prefs.paperRowCollapsed = false } else { prefs.filmRowCollapsed = false }
        let strip = model.stockPreviews.strip(for: s.frameID)
        var times: [String: Double] = [:], readyTimes: [String: Double] = [:]
        var last = Set<String>(), stable = 0
        var complete: Double?
        sampleSpeed = { [self] now in
            guard mode == .develop, session === s, uncovered, let window = FilmLabMotionFlight.current?.surface?.window else { return }
            let cards = strip.shown.filter { $0.strip == (paper ? .paper : .film) }
            guard !cards.isEmpty else { return }
            let ids = Set(cards.map(\.id))
            if ids != last {
                times = times.filter { ids.contains($0.key) }
                readyTimes = readyTimes.filter { ids.contains($0.key) }
                stable = 0
                last = ids
            }
            let drawn = FilmLabPerfDrawn.visible(in: window, clip: window.bounds)
            var all = true
            for card in cards {
                guard case .ready(let bitmap) = strip.state(card), let cg = bitmap.cgImage else {
                    all = false; times[card.id] = nil; continue
                }
                if readyTimes[card.id] == nil { readyTimes[card.id] = elapsed(start, now) }
                guard drawn.pixels[ObjectIdentifier(cg)] != nil else { all = false; times[card.id] = nil; continue }
                if times[card.id] == nil { times[card.id] = elapsed(start, now) }
            }
            stable = all ? stable + 1 : 0
            if stable >= 2 {
                complete = ids.compactMap { times[$0] }.max()
                sampleSpeed = nil
            }
        }
        let deadline = CACurrentMediaTime() + 60
        while sampleSpeed != nil && CACurrentMediaTime() < deadline { await pause(0.05) }
        sampleSpeed = nil
        speedFields["action_mach"] = start
        speedFields["card_count"] = last.count
        speedFields["per_card_ms"] = times.filter { last.contains($0.key) }
        speedFields["card_ready_ms"] = readyTimes.filter { last.contains($0.key) }
        if let complete { speedFields["cards_ms"] = complete }
        else if last.isEmpty { skip("Panel has no visible renderable cards of this kind") }
        else { miss("Visible card renders did not all have a drawn bitmap receipt") }
    }

    func thumbs() async {
        let browser = MacLibraryBrowser.shared
        let previousGrid = browser.fullGrid
        defer { sampleSpeed = nil; browser.fullGrid = previousGrid }
        // Force fresh SwiftUI cells, including on a repeated open of the same source:
        // a mounted MacFileThumb holds its own image even after the decoded cache is trimmed.
        browser.fullGrid = false
        await pause(0.15)
        let oldGrid = MacPerfProbe.gridView
        ThumbnailStore.shared.trim()
        browser.fullGrid = true
        let start = mach_absolute_time()
        speedFields["action_mach"] = start
        speedFields["cold_cache"] = "ThumbnailStore memory; remounted grid"
        var seen = Set<MacImage.ID>()
        var first: Double?, all: Double?, bottomCount = 0
        var firstCount = 0, listingSettled = false
        var lastPageY: CGFloat?
        var lastVisible = Set<MacImage.ID>()
        var matchedFolder: (MacSource.ID, String)?
        sampleSpeed = { [self] tick in
            guard mode == .library, uncovered, let source = store.selectedSource, source.kind == .folder,
                  let path = source.path, let folderSource, let grid = MacPerfProbe.gridView, grid !== oldGrid,
                  let window = grid.window, grid.bounds.width > 1, grid.bounds.height > 1 else { return }
            if matchedFolder?.0 != source.id || matchedFolder?.1 != path {
                guard FilmLabCheckOutput.matchesDirectory(path, canonical: folderSource) else { return }
                matchedFolder = (source.id, path)
            }
            let listed = model.macLibrary.actionRows
            guard !listed.isEmpty, listed.first?.id.source == source.id else { return }
            let layout = MacRowLayout(width: grid.bounds.width, cell: browser.cell, count: listed.count) { i in
                MacRowLayout.aspect(of: listed[i], library: self.model.library, model: self.model)
            }
            let top = -grid.adjustedContentInset.top
            if first == nil && abs(grid.contentOffset.y - top) > 1 {
                grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: top), animated: false); return
            }
            // Only walk rows meeting this viewport; MacRowLayout.cells(in:) walks the whole catalog.
            let stride = layout.cellHeight + layout.spacing
            let lo = max(0, Int(floor((grid.bounds.minY - layout.edge) / stride)))
            let hi = min(layout.rowCount - 1, Int(floor((grid.bounds.maxY - layout.edge) / stride)))
            guard hi >= lo else { return }
            let drawn = FilmLabPerfDrawn.visible(in: grid, clip: grid.convert(grid.bounds, to: window))
            var visible = Set<MacImage.ID>(), ready = true
            for r in lo...hi {
                for i in layout.indices(ofRow: r) {
                    let cell = layout.picture(i).intersection(grid.bounds)
                    guard !cell.isEmpty else { continue }
                    let row = listed[i], rect = grid.convert(cell, to: window)
                    visible.insert(row.id)
                    var boxes = drawn.files[row.url] ?? []
                    let frame = row.develop.flatMap { model.library.frame($0.frameID) }
                    let ref = frame.flatMap { Layer2Copies.shared.served($0) ?? $0.shownDevelop?.picture }
                    for key in [ref, PictureRef.file(row.url)].compactMap({ $0 }) {
                        if let cg = ThumbnailStore.shared.cachedAny(key)?.cgImage {
                            boxes += drawn.pixels[ObjectIdentifier(cg)] ?? []
                        }
                    }
                    if boxes.contains(where: { $0.intersects(rect) }) { seen.insert(row.id) } else { ready = false }
                }
            }
            lastVisible = visible
            guard !visible.isEmpty && ready else { return }
            if first == nil { first = elapsed(start, tick); firstCount = visible.count }

            let bottom = max(top, grid.contentSize.height - grid.bounds.height + grid.adjustedContentInset.bottom)
            if grid.contentOffset.y >= bottom - 1 {
                if !store.hasMore && seen.count == listed.count {
                    if all == nil || bottomCount != listed.count { all = elapsed(start, tick); bottomCount = listed.count }
                    if listingSettled { sampleSpeed = nil }
                }
            } else if lastPageY != grid.contentOffset.y {
                all = nil
                lastPageY = grid.contentOffset.y
                let next = min(bottom, grid.contentOffset.y + max(1, grid.bounds.height * 0.8))
                grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: next), animated: false)
            }
        }
        guard await openSource(), await readyListing() else { return }
        listingSettled = true
        let deadline = CACurrentMediaTime() + max(60, Double(store.images.count))
        var progress = seen.count, idle = CACurrentMediaTime() + 30
        while sampleSpeed != nil, CACurrentMediaTime() < min(deadline, idle) {
            if seen.count > progress { progress = seen.count; idle = CACurrentMediaTime() + 30 }
            await pause(0.05)
        }
        speedFields["first_viewport_ms"] = first
        speedFields["first_viewport_count"] = firstCount
        speedFields["cells_drawn"] = seen.count
        speedFields["source_cells"] = model.macLibrary.actionRows.count
        speedFields["last_viewport_count"] = lastVisible.count
        if let all, sampleSpeed == nil { speedFields["all_cells_ms"] = all }
        else { miss("Missing drawn thumbnail receipts or incomplete scroll coverage") }
    }
}
