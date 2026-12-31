// Opt-in Catalyst check. The driver calls the same closures as the window controls.
// Times in the JSONL share Instruments' Mach absolute clock. No sampling the main thread's stack.
import Darwin
import Foundation
import ImageIO
import Observation
import SwiftUI
import UIKit
import os.signpost
import notify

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

    /// The shortest hold of the main thread that gets a row: 34 ms, or `--filmlab-perf-tour-stall-ms N` (a menu's
    /// frames are 8 ms each: what holds one is far under 34).
    private static let floor: Double = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--filmlab-perf-tour-stall-ms"), i + 1 < args.count, let n = Double(args[i + 1]), n > 0 else { return 34 }
        return n
    }()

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
        guard ms >= Self.floor else { return }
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
    /// Full-size pictures landed (`fullView` jobs done), the last one's moment and its seconds (`zoom:100`, `pan`).
    private var fullViews = 0
    private var fullViewAt: UInt64 = 0
    private var fullViewSeconds = 0.0
    /// Milliseconds since this process was started (the kernel's own start time): a launch's measure.
    static func sinceLaunch() -> Double {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let began = info.kp_proc.p_starttime
        var now = timeval(); gettimeofday(&now, nil)
        return Double(now.tv_sec - began.tv_sec) * 1000 + Double(now.tv_usec - began.tv_usec) / 1000
    }
    private var usedValues: [String: Set<String>] = [:]
    private var finishing = false
    private var attempts: [String: Int] = [:]
    private var summaries: [String: [[String: Double]]] = [:]
    private var jobReads: [Task<Void, Never>] = []
    /// Writes to any defaults store during the step: each re-runs the views that hold a dotted `@AppStorage` key.
    private var defaultsChanges = 0
    private var defaultsWatch: NSObjectProtocol?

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
        defaultsWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            guard Thread.isMainThread else { return }
            MainActor.assumeIsolated { self?.defaultsChanges += 1 }
        }
        link = FilmLabModeProbe.frameClock { [weak self] _ in self?.frame() }
        line("start", ["steps": names, "repeat": repeats, "pro": ProMode.shared.on, "since_launch_ms": Self.sinceLaunch(),
                       "costs_kept": model.scheduler.costsKept, "defaults_standard": model.defaults === UserDefaults.standard,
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
            case .edit, .drag, .twin, .cards, .go, .export: destination = .develop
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
        defaultsChanges = 0
        let panelMounts = StockPanelMounts.count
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
                                  "status": status, "actual_mode": mode?.rawValue ?? "pending",
                                  "defaults_changes": defaultsChanges,
                                  "stock_panel_mounts": StockPanelMounts.count - panelMounts]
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
        // `--filmlab-perf-tour-shots` (with `--capture-window DIR`): the window as each step leaves it, by the app's own
        // drawing, so two runs' pages can be held against each other (`NN-step.png`).
        if CommandLine.arguments.contains("--filmlab-perf-tour-shots") {
            await pause(1.0)
            MacWindowCapture.capture(named: String(format: "%02d-", step) + name.replacingOccurrences(of: ":", with: "_"))
        }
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

/// Counts the times `OpenFrameSession.edit` tells its readers of a change (`FilmLabPerfTour.drag`).
@MainActor private final class DragTold {
    var count = 0
    var watching = true
    func watch(_ s: OpenFrameSession) {
        withObservationTracking { _ = s.edit } onChange: { [weak self, weak s] in
            Task { @MainActor in
                guard let self, let s, self.watching else { return }
                self.count += 1
                self.watch(s)
            }
        }
    }
}

private enum SpeedStep {
    case open(String), go(String), edit(String), drag(String), cards(paper: Bool), thumbs, twin
    case zoom(String), pan, crop, filter(FilmLabRollFilter), window(String), gridFill, cardsScroll
    case export(ExportRecipe.Format, edge: Bool, hdr: Bool), batch(Int, ExportRecipe.Format)
    case menu(String)

    var exports: Bool {
        switch self { case .export, .batch: true; default: false }
    }

    init?(_ name: String) {
        let pair = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if pair.count == 1 {
            switch name {
            case "cards", "paper-cards": self = .cards(paper: name == "paper-cards")
            case "thumbs": self = .thumbs
            case "twin": self = .twin
            case "pan": self = .pan
            case "crop": self = .crop
            case "gridfill": self = .gridFill
            case "cards-scroll": self = .cardsScroll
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
        case "menu": self = .menu(arg)
        case "open", "goto":
            guard !arg.contains("/") else { return nil }
            self = pair[0] == "open" ? .open(arg) : .go(arg)
        case "edit":
            guard ["exposure", "wb", "film", "paper", "grain", "halation", "wheel"].contains(arg) else { return nil }
            self = .edit(arg)
        case "drag":
            guard FilmLabPerfTour.dragKinds.contains(arg) else { return nil }
            self = .drag(arg)
        case "zoom":
            guard ["100", "fit"].contains(arg) else { return nil }
            self = .zoom(arg)
        case "filter":
            guard let kind = FilmLabRollFilter(rawValue: arg) else { return nil }
            self = .filter(kind)
        case "window":
            guard ["resize", "move"].contains(arg) else { return nil }
            self = .window(arg)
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
            line("source", ["folder": folderSource, "catalog": source.libraryPath ?? "", "rows": store.images.count, "since_launch_ms": Self.sinceLaunch()])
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
            if record.kind == "fullView", record.outcome == "done" {
                self.fullViews += 1; self.fullViewAt = now; self.fullViewSeconds = record.measuredSeconds ?? 0
            }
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
        case .drag(let kind): await drag(kind)
        case .cards(let paper): await cards(paper: paper)
        case .twin: await twin()
        case .thumbs: await thumbs()
        case .zoom(let to): await zoom(to)
        case .pan: await pan()
        case .crop: await crop()
        case .filter(let kind): await filter(kind)
        case .window(let kind): await window(kind)
        case .gridFill: await gridFill()
        case .cardsScroll: await cardsScroll()
        case .menu(let what): await menu(what)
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

    /// `twin`: the page's picture drawn by its twin for the screen (`DisplayPicture`) and drawn itself, as 2.8.3 drew
    /// it, each on the page at rest and the window read back through the render server (`drawHierarchy`, extended
    /// range), compared a channel at a time over the picture's place: the twin must be the same picture on the screen.
    func twin() async {
        guard mode == .develop, let s = session, let frame = s.frame, !frame.isComposite else {
            miss("Expected an open single photograph"); return
        }
        let settle = CACurrentMediaTime() + 60
        while s.developed == nil || s.isCatchingUp {
            if CACurrentMediaTime() >= settle { miss("Initial develop did not settle"); return }
            await pause(0.025)
        }
        await pause(1.0)
        func canvas() -> FilmLabPerfPixels.Marker? {
            FilmLabPerfPixels.Marker.mounted.allObjects
                .filter { $0.frameID == frame.id && $0.visible && $0.picture == s.developed?.picture }
                .max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        }
        func read() -> (w: Int, h: Int, px: [UInt16], rect: CGRect)? {
            guard let marker = canvas(), let window = marker.window else { return nil }
            let format = UIGraphicsImageRendererFormat.preferred()
            format.preferredRange = .extended
            format.opaque = true
            let shot = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            guard let cg = shot.cgImage, let p3 = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
            let w = cg.width, h = cg.height
            var px = [UInt16](repeating: 0, count: w * h * 4)
            let drew: Bool = px.withUnsafeMutableBytes { buf in
                guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: p3,
                                          bitmapInfo: CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                ctx.interpolationQuality = .none
                ctx.setBlendMode(.copy)
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard drew else { return nil }
            let k = CGFloat(w) / max(window.bounds.width, 1)
            let r = marker.convert(marker.bounds, to: window)
            // A point inside its edge: the picture's own pixels, none of its neighbours'.
            let rect = CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).insetBy(dx: 4, dy: 4).integral
            return (w, h, px, rect.intersection(CGRect(x: 0, y: 0, width: w, height: h)))
        }
        guard let picture = s.developedCGImage, picture.bitsPerComponent == 16, DisplayPicture.of(picture) != nil else {
            miss("The page's picture carries no twin for the screen"); return
        }
        // The same two as a shot takes them (`MacWindowCapture`: the window drawn at the default format), 8 bits in sRGB.
        func shot() -> (w: Int, px: [UInt8])? {
            guard let window = canvas()?.window else { return nil }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            guard let cg = image.cgImage else { return nil }
            var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            px.withUnsafeMutableBytes { b in
                let c = CGContext(data: b.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                c?.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            return (cg.width, px)
        }
        let drew = DisplayPicture.draws
        defer { DisplayPicture.draws = drew; s.redrawDeveloped() }
        // The twin on the canvas, then the 16-bit picture itself.
        DisplayPicture.draws = true
        guard s.redrawDeveloped() else { miss("No picture to draw again"); return }
        await pause(1.0)
        guard let twinned = read(), twinned.rect.width > 64, twinned.rect.height > 64 else { miss("No picture on the canvas to read"); return }
        let shotTwin = shot()
        DisplayPicture.draws = false
        s.redrawDeveloped()
        await pause(1.0)
        if let a = shotTwin, let b = shot(), a.px.count == b.px.count {
            var hist = [Int](repeating: 0, count: 8)
            let r = twinned.rect
            for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) {
                let i = (y * a.w + x) * 4
                let d = max(abs(Int(a.px[i]) - Int(b.px[i])), abs(Int(a.px[i + 1]) - Int(b.px[i + 1])), abs(Int(a.px[i + 2]) - Int(b.px[i + 2])))
                hist[min(d, 7)] += 1
            } }
            speedFields["twin_shot_hist"] = hist
            speedFields["twin_shot_differing"] = hist.dropFirst().reduce(0, +)
        }
        guard let plain = read(), plain.w == twinned.w, plain.h == twinned.h, plain.rect == twinned.rect else {
            miss("The 16-bit picture did not reach the canvas"); return
        }
        var worst = 0, sum = 0, differing = 0, count = 0, lo = 65535, hi = 0
        var over1 = 0, over2 = 0, over8 = 0, worstAt = (x: 0, y: 0), worstPlain = [0, 0, 0], worstTwin = [0, 0, 0]
        let x0 = Int(plain.rect.minX), x1 = Int(plain.rect.maxX), y0 = Int(plain.rect.minY), y1 = Int(plain.rect.maxY)
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * plain.w + x) * 4
                var most = 0
                for c in 0..<3 {
                    let a = Int(plain.px[i + c]), b = Int(twinned.px[i + c])
                    let d = abs(a - b)
                    most = max(most, d); sum += d; count += 1
                    if d > 0 { differing += 1 }
                    lo = min(lo, a); hi = max(hi, a)
                }
                if most > 257 { over1 += 1 }
                if most > 514 { over2 += 1 }
                if most > 2056 { over8 += 1 }
                if most > worst {
                    worst = most; worstAt = (x - x0, y - y0)
                    worstPlain = (0..<3).map { Int(plain.px[i + $0]) / 257 }; worstTwin = (0..<3).map { Int(twinned.px[i + $0]) / 257 }
                }
            }
        }
        speedFields["twin_pixels_over_1"] = over1
        speedFields["twin_pixels_over_2"] = over2
        speedFields["twin_pixels_over_8"] = over8
        speedFields["twin_worst_at"] = [worstAt.x, worstAt.y]
        speedFields["twin_worst_plain"] = worstPlain
        speedFields["twin_worst_twin"] = worstTwin
        speedFields["file"] = frame.fileName
        speedFields["twin_px"] = [x1 - x0, y1 - y0]
        speedFields["twin_max_255"] = Double(worst) / 257
        speedFields["twin_mean_255"] = Double(sum) / Double(max(count, 1)) / 257
        speedFields["twin_differing"] = Double(differing) / Double(max(count, 1))
        speedFields["twin_range_255"] = [Double(lo) / 257, Double(hi) / 257]
    }

    /// A shortcut pressed as its key would press it (`MacShortcutRegistry.perform`): false where nothing takes it.
    private func key(_ shortcut: MacShortcut) -> Bool {
        guard let spec = shortcut.bindings.first else { return false }
        let before = MacShortcutRegistry.shared.canPerform(UIKeyCommand(title: "", action: #selector(UIResponder.selectAll(_:)), input: spec.input, modifierFlags: spec.flags))
        guard before else { return false }
        MacShortcutRegistry.shared.perform(UIKeyCommand(title: "", action: #selector(UIResponder.selectAll(_:)), input: spec.input, modifierFlags: spec.flags))
        return true
    }

    /// `zoom:100` / `zoom:fit`: the canvas to actual size (its key) and back: the spring's frames, and for 100 % how
    /// long until the full-size picture of what is on screen has landed (`fullView`).
    func zoom(_ to: String) async {
        guard mode == .develop, let s = session, s.frame != nil else { miss("Expected an open photograph"); return }
        let settle = CACurrentMediaTime() + 60
        while s.developed == nil || s.isCatchingUp {
            if CACurrentMediaTime() >= settle { miss("Initial develop did not settle"); return }
            await pause(0.025)
        }
        let start = mach_absolute_time(), jobs = fullViews
        guard key(to == "100" ? .actualSize : .fit) else { miss("The zoom key is not taken"); return }
        speedFields["action_mach"] = start
        guard to == "100" else { await pause(0.6); return }
        // A full-size picture already made for this place is shown again without a job: nothing lands then.
        let deadline = CACurrentMediaTime() + 45, kept = CACurrentMediaTime() + 4
        while fullViews == jobs, CACurrentMediaTime() < deadline {
            if CACurrentMediaTime() > kept, model.scheduler.isIdle { break }
            await pause(0.025)
        }
        if fullViews == jobs { speedFields["full_view_kept"] = true; return }
        speedFields["full_view_ms"] = elapsed(start, fullViewAt)
        speedFields["full_view_seconds"] = fullViewSeconds
        // The part on screen is drawn after the render lands; the pass that draws it is made then, once — after the
        // engine has answered for its numbers, which waits behind whatever the engine is at (a frame's cards, an
        // import's develop: 2 s and more, seen 2026-12-22). Waited for, not guessed at.
        let made = CACurrentMediaTime() + 12
        while FullDetail.madeOnMain == nil, CACurrentMediaTime() < made { await pause(0.05) }
        await pause(0.5)
        if let onMain = FullDetail.madeOnMain { speedFields["full_detail_on_main"] = onMain }
    }

    /// `gridfill`: the library's grid made again with the thumbnails' memory let go (as `thumbs` does), and how long
    /// until the pictures it shows are in memory again: the first, and the last before two seconds without another.
    func gridFill() async {
        guard mode == .library else { miss("Expected the library"); return }
        let browser = MacLibraryBrowser.shared, previous = browser.fullGrid
        defer { browser.fullGrid = previous }
        browser.fullGrid = false
        await pause(0.15)
        ThumbnailStore.shared.trim()
        browser.fullGrid = true
        let start = mach_absolute_time()
        speedFields["action_mach"] = start
        var held = 0, first: Double?, last = 0.0, quiet = CACurrentMediaTime() + 2
        let deadline = CACurrentMediaTime() + 40
        while CACurrentMediaTime() < min(deadline, quiet) {
            let now = model.macLibrary.actionRows.filter { ThumbnailStore.shared.cachedAny(.file($0.url)) != nil }.count
            if now > held {
                held = now; last = elapsed(start); quiet = CACurrentMediaTime() + 2
                if first == nil { first = last }
            }
            await pause(1.0 / 120)
        }
        speedFields["thumbs_in_memory"] = held
        speedFields["source_cells"] = model.macLibrary.actionRows.count
        if let first { speedFields["first_thumb_ms"] = first; speedFields["last_thumb_ms"] = last }
        else { miss("No thumbnail came back") }
    }

    /// `cards-scroll`: two seconds of the film grid scrolled down and back, as a wheel scrolls it (the column's first
    /// scroll view with more cards than it shows).
    func cardsScroll() async {
        guard mode == .develop, session?.frame != nil, let window = FilmLabPerfPixels.Marker.mounted.allObjects.compactMap(\.window).first else {
            miss("Expected an open photograph"); return
        }
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView {
                if scroll.contentSize.height > scroll.bounds.height + 80, scroll.bounds.height > 120 { found.append(scroll) }
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        // The one with the most under it: the film grid (every film's card), not the column that holds it.
        guard let grid = found.max(by: { $0.contentSize.height < $1.contentSize.height }) else { miss("No film grid to scroll"); return }
        speedFields["scroll_content"] = [Double(grid.contentSize.width), Double(grid.contentSize.height)]
        let top = grid.contentOffset.y, room = min(grid.contentSize.height - grid.bounds.height, 900)
        speedFields["scroll_room"] = Double(room)
        speedFields["scroll_views"] = found.count
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 2 {
            let t = CACurrentMediaTime() - start
            let k = t < 1 ? t : 2 - t
            grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: top + room * CGFloat(k)), animated: false)
            await pause(1.0 / 120)
        }
        grid.setContentOffset(CGPoint(x: grid.contentOffset.x, y: top), animated: false)
    }

    /// `menu:…`: one press in 个性化's or 导出's column, by the closure or the binding the control's own tap runs, so
    /// the step's display frames after `menu_action_ms` are the menu opening as a hand feels it (the owner, 2026-12-26:
    /// 「加片边怎么没有丝滑的动画了」「开关也都变得有点卡卡的不跟手」).
    ///   menu:sw:film-edge:on|off (also date-back, watermark)   个性化's section switches
    ///   menu:fold:edge.all · menu:filter:NAME                  画幅's 全部 / 收起 by its button's own act; its filter
    ///   menu:frames:TAG                                        画幅's 全部 / 收起, drawn as it moves
    ///   menu:format:RAW · menu:view · menu:all                 a film format's card; 整条 / 细边; 画幅's 全部 / 收起
    ///   menu:fold:export.frame (export.creditMark, export.cameraCaption, …)   a section header's own tap
    ///   menu:x:border|mark|caption:on|off · menu:x:layout:NAME · menu:x:place:NAME   导出's switches and choices
    ///   menu:hand:hover|click|hold:X:Y                         a posted pointer at a point of the window (debug builds)
    ///   menu:x:purpose:KIND · menu:x:preset:N                 用在哪儿's rows: 普通版's places, 专业版's saved recipes
    ///   menu:scroll                                            two seconds of the column scrolled down and back
    func menu(_ what: String) async {
        let parts = what.components(separatedBy: ":")
        guard let mode, mode != .library, let s = session, let frame = s.frame else { miss("Expected an open photograph"); return }
        let reduce = FilmLabMotionFlight.current?.reduce ?? UIAccessibility.isReduceMotionEnabled
        let defaults = UserDefaults.standard
        var act: (() -> Void)?
        switch parts[0] {
        case "scroll": await columnScroll(); return
        case "scrollto":
            // The column left at this offset (in its own points), for a shot of what is under the first screen.
            guard parts.count == 2, let y = Double(parts[1]), let column = pageColumn() else { miss("No column to scroll"); return }
            let foot = max(0, column.contentSize.height - column.bounds.height)
            column.setContentOffset(CGPoint(x: column.contentOffset.x, y: min(CGFloat(y), foot)), animated: false)
            speedFields["scroll_content"] = [Double(column.contentSize.width), Double(column.contentSize.height)]
            return
        #if targetEnvironment(macCatalyst) && DEBUG
        case "hand":
            // A pointer's own events in the app's own queue (`MacHIDPost`: nothing comes to the front), at a point of the
            // window: `hover`, `click`, or `hold` — pressed for a second and a half, the window captured under it.
            guard parts.count == 4, let x = Double(parts[2]), let y = Double(parts[3]) else { miss("Expected menu:hand:WHAT:X:Y"); return }
            let at = CGPoint(x: x, y: y)
            let reached: Bool
            switch parts[1] {
            case "hover": reached = await MacHIDPost.hover(at)
            case "click": reached = await MacHIDPost.press(at, moves: 6)
            case "hold":
                async let held = MacHIDPost.press(at, moves: 6, hold: 1500)
                await pause(0.9)
                MacWindowCapture.capture(named: "held-\(Int(x))-\(Int(y))")
                reached = await held
            default: miss("Unknown hand"); return
            }
            if !reached { miss("The pointer reached nothing") }
            return
        #endif
        case "sw":
            guard parts.count == 3, let binding = FilmLabTourHooks.switches[parts[1]] else { miss("No such switch mounted"); return }
            let on = parts[2] == "on"
            guard binding.wrappedValue != on else { skip("Switch already there"); return }
            act = { binding.wrappedValue = on }
        case "format":
            guard parts.count == 2, let format = FilmEdgeFormat(rawValue: parts[1]), format != s.edit.filmEdge.format else {
                skip("No such format, or already chosen"); return
            }
            let a = frame.originalSize.aspect
            let aspect = s.edit.geometry.quarterTurns % 2 == 0 ? a : 1 / max(a, 0.0001)
            act = { FilmLabEdgeSection.pick(format, session: s, pictureAspect: aspect) }
        case "all":
            // 画幅's 全部 / 收起: the kept choice its button toggles.
            let key = "filmlab.personalize.edge.allFormats"
            act = { defaults.set(!defaults.bool(forKey: key), forKey: key) }
        case "filter":
            // 画幅's filter, as its segments set it (`FilmEdgeFormat.Filter`: all, 135, 120, wide, cine).
            guard parts.count == 2, let next = FilmEdgeFormat.Filter(rawValue: parts[1]) else { miss("No such filter"); return }
            act = { DevelopPanelPrefs.shared.filmEdgeFilter = next }
        case "frames":
            // `menu:frames:TAG`: 画幅's 全部 / 收起 pressed and the window drawn sixteen times as it moves (with
            // `--capture-window DIR` and `--filmlab-mode-slow N`), `TAG-NN.png`: the unfolding, to be looked at.
            guard parts.count == 2 else { miss("Expected menu:frames:TAG"); return }
            let key = "filmlab.personalize.edge.allFormats", began = CACurrentMediaTime()
            MacWindowCapture.capture(named: parts[1] + "-00")
            defaults.set(!defaults.bool(forKey: key), forKey: key)
            for n in 1...16 {
                await pause(0.02)
                MacWindowCapture.capture(named: String(format: "%@-%02d", parts[1], n))
            }
            speedFields["frames_seconds"] = CACurrentMediaTime() - began
            return
        case "view":
            let next: FilmEdgeView = s.edit.filmEdge.view == .strip ? .filed : .strip
            act = { s.change { $0.filmEdge.mode = next } }
        case "fold":
            guard parts.count == 2, let hook = FilmLabTourHooks.folds[parts[1]] else { miss("No such section mounted"); return }
            act = { withAnimation(FilmLabSectionMotion.animation(reduce), hook.toggle) }
        case "x":
            guard parts.count == 3 else { miss("Expected menu:x:WHAT:VALUE"); return }
            let on = parts[2] == "on"
            switch parts[1] {
            case "border":
                guard FilmLabFrameBorderSettings.shared.choice.enabled != on else { skip("Already there"); return }
                act = { FilmLabFrameBorderSettings.shared.choice.enabled = on; if on { defaults.set(false, forKey: "filmlab.export.fold.frame") } }
            case "mark":
                guard FilmLabCreditMarkSettings.shared.enabled != on else { skip("Already there"); return }
                act = { FilmLabCreditMarkSettings.shared.enabled = on; if on { defaults.set(false, forKey: "filmlab.export.fold.creditMark") } }
            case "place":
                guard let place = ExportCreditMark.Placement(rawValue: parts[2]), place != FilmLabCreditMarkSettings.shared.placement else {
                    skip("No such place, or already chosen"); return
                }
                act = { FilmLabCreditMarkSettings.shared.placement = place }
            case "caption":
                guard FilmLabCameraCaptionSettings.shared.enabled != on else { skip("Already there"); return }
                act = { FilmLabCameraCaptionSettings.shared.enabled = on; if on { defaults.set(false, forKey: "filmlab.export.fold.cameraCaption") } }
            case "layout":
                guard let layout = ExportCameraCaption.Layout(rawValue: parts[2]), layout != FilmLabCameraCaptionSettings.shared.layout else {
                    skip("No such layout, or already chosen"); return
                }
                act = { FilmLabCameraCaptionSettings.shared.layout = layout }
            case "purpose":
                // 普通版's 用在哪儿: another place's row.
                guard let kind = FilmLabExportPurpose.Kind(rawValue: parts[2]), kind != FilmLabExportPurposeUI.shared.kind else {
                    skip("No such place, or already chosen"); return
                }
                act = { FilmLabExportPurposeCards.choose(kind) }
            case "preset":
                // 专业版's: the saved recipe at this place in the list, as its row takes it.
                let kept = model.recipes.recipes
                guard let i = Int(parts[2]), kept.indices.contains(i) else { skip("No such preset"); return }
                let recipe = FilmLabExportRecipe.binding(model.settings, model.recipes)
                guard recipe.wrappedValue.id != kept[i].id else { skip("Already chosen"); return }
                act = { withAnimation(.easeOut(duration: 0.15)) { recipe.wrappedValue = ExportRecipe.opening(kept[i]) } }
            default: miss("Unknown export control"); return
            }
        default: miss("Unknown menu step"); return
        }
        guard let act else { return }
        // A frame of rest first, so the press is not charged for whatever the step's start left.
        await pause(0.3)
        let now = mach_absolute_time()
        speedFields["menu_action_ms"] = elapsed(began, now)
        speedFields["action_mach"] = now
        let developedBefore = s.developed?.stamp
        act()
        speedFields["menu_act_ms"] = elapsed(now)
        // The picture the press asks for (a film edge is the engine's): when it is the page's. And when the library is
        // told of the tap (`OpenFrameSession.writeEditAtRest`) — with `--filmlab-perf-tour-input S`, a hand kept at
        // work in the window for S seconds after the press (`MacInputClock`), which that write waits out.
        let working = FilmLabCheckArgs.value("--filmlab-perf-tour-input").flatMap(Double.init) ?? 0
        let awaited = s.editAwaitsLibrary
        let pressed = CACurrentMediaTime()
        let until = pressed + max(1.5, working > 0 ? working + 1.5 : 0)
        while CACurrentMediaTime() < until {
            if speedFields["menu_developed_ms"] == nil, s.developed?.stamp != developedBefore { speedFields["menu_developed_ms"] = elapsed(now) }
            if awaited, speedFields["menu_library_ms"] == nil, !s.editAwaitsLibrary { speedFields["menu_library_ms"] = elapsed(now) }
            if CACurrentMediaTime() - pressed < working { MacInputClock.shared.noteInput() }
            await pause(1.0 / 120)
        }
        if awaited, speedFields["menu_library_ms"] == nil { speedFields["menu_library_waits"] = s.editAwaitsLibrary }
    }

    /// `menu:scroll`: two seconds of the page's left column scrolled down and back at every display frame, as a wheel
    /// scrolls it: the widest-content scroll view standing at the window's left edge.
    /// The page's column of controls: the leftmost scroll view on show with more under it than it shows.
    func pageColumn() -> UIScrollView? {
        guard let window = FilmLabPerfPixels.Marker.mounted.allObjects.compactMap(\.window).first
                ?? UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first else { return nil }
        var found: [UIScrollView] = []
        func shown(_ view: UIView) -> Bool {
            var v: UIView? = view
            while let at = v { if at.isHidden || at.alpha < 0.01 { return false }; v = at.superview }
            return true
        }
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 80, scroll.bounds.height > 200, shown(scroll) {
                let r = scroll.convert(scroll.bounds, to: window)
                if r.width < 620, r.intersects(window.bounds) { found.append(scroll) }
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        speedFields["scroll_views"] = found.count
        return found.min(by: { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX })
    }

    func columnScroll() async {
        guard let column = pageColumn(), let window = column.window else { miss("No column to scroll"); return }
        let at = column.convert(column.bounds, to: window)
        speedFields["scroll_rect"] = [Double(at.minX), Double(at.minY), Double(at.width), Double(at.height)]
        speedFields["scroll_content"] = [Double(column.contentSize.width), Double(column.contentSize.height)]
        speedFields["scroll_bounds"] = [Double(column.bounds.width), Double(column.bounds.height)]
        let top = column.contentOffset.y, room = min(column.contentSize.height - column.bounds.height, 900)
        speedFields["scroll_room"] = Double(room)
        await pause(0.3)
        let began0 = mach_absolute_time()
        speedFields["menu_action_ms"] = elapsed(began, began0)
        let start = CACurrentMediaTime()
        var moves = 0
        while CACurrentMediaTime() - start < 2 {
            let t = CACurrentMediaTime() - start
            let k = t < 1 ? t : 2 - t
            column.setContentOffset(CGPoint(x: column.contentOffset.x, y: top + room * CGFloat(k)), animated: false)
            moves += 1
            await pause(1.0 / 120)
        }
        column.setContentOffset(CGPoint(x: column.contentOffset.x, y: top), animated: false)
        speedFields["scroll_moves"] = moves
        speedFields["menu_scroll_ms"] = elapsed(began0)
    }

    /// `pan`: two seconds of a hand moving the picture at the zoom it is at (the transitions check's own move, at every
    /// display frame: across and back), then what it asks for is waited out.
    func pan() async {
        guard mode == .develop, session?.frame != nil else { miss("Expected an open photograph"); return }
        let jobs = fullViews, start = CACurrentMediaTime()
        var moves = 0
        while CACurrentMediaTime() - start < 2 {
            let t = CACurrentMediaTime() - start
            let by: CGFloat = t < 1 ? -6 : 6
            NotificationCenter.default.post(name: DevelopCanvas.checkPan, object: CGSize(width: by, height: by * 0.5))
            moves += 1
            await pause(1.0 / 120)
        }
        speedFields["pan_moves"] = moves
        await pause(1.5)
        speedFields["full_views_asked"] = fullViews - jobs
    }

    /// `crop`: the crop page opened by its key, a second on it, and left as Cancel leaves it.
    func crop() async {
        guard mode == .develop, session?.frame != nil else { miss("Expected an open photograph"); return }
        let start = mach_absolute_time()
        guard key(.crop) else { miss("The crop key is not taken"); return }
        speedFields["action_mach"] = start
        let deadline = CACurrentMediaTime() + 5
        while model.router.inlineCrop == nil, CACurrentMediaTime() < deadline { await pause(0.01) }
        guard model.router.inlineCrop != nil else { miss("The crop page did not open"); return }
        speedFields["crop_open_ms"] = elapsed(start)
        await pause(1.2)
        model.router.inlineCrop = nil
        await pause(0.8)
    }

    /// `filter:<kind>`: the library narrowed to a kind of picture (and `filter:all` back).
    func filter(_ kind: FilmLabRollFilter) async {
        guard mode == .library else { miss("Expected the library"); return }
        let before = FilmLabRollFilterState.shared.apply(store.images, library: model.library).count
        speedFields["action_mach"] = mach_absolute_time()
        FilmLabRollFilterState.shared.current = kind
        await pause(0.8)
        speedFields["rows_before"] = before
        speedFields["rows_after"] = FilmLabRollFilterState.shared.apply(store.images, library: model.library).count
    }

    /// `window:resize` / `window:move`: the window's own sweep (`FilmLabResizeProbe`: four seconds of a new size, or a
    /// new place, at every display frame), on whichever page is in front; the step's frames are the measure.
    func window(_ kind: String) async {
        speedFields["action_mach"] = mach_absolute_time()
        notify_post("com.filmlab.check.window-probe." + kind)
        await pause(5.5)
    }

    /// `drag:<kind>`: two seconds of a hand on one control, a write at every display frame through the control's own
    /// binding (out and back, as `exposure`), and how the picture kept up: the pictures that landed while it moved
    /// and the time from the lift to the picture of the last value. Film-side (`exposure`, `grain`), the decode's
    /// (`wb`: a RAW's temperature, as `ScenePanel` writes it), print-side (`print`), Edit's layer (`light`).
    nonisolated static let dragKinds = ["exposure", "grain", "wb", "print", "light"]
    func drag(_ kind: String) async {
        guard mode == .develop, let s = session, let frame = s.frame, !frame.isComposite else {
            miss("Expected an open single photograph"); return
        }
        guard kind == "light" || s.edit.appliesFilm, kind != "wb" || frame.isRAW,
              kind != "print" || !StockCatalog.shared.isSlide(s.edit.params.filmStock) else { skip("Control inactive for this photo"); return }
        let settle = CACurrentMediaTime() + 60
        while s.developed == nil || s.isCatchingUp {
            if CACurrentMediaTime() >= settle { miss("Initial develop did not settle"); return }
            await pause(0.025)
        }
        // `--filmlab-perf-tour-hdr`: the drags with the photograph's Enable HDR on (the page then draws its rendition,
        // `HDRImage`), switched before the measured hand and left on.
        if CommandLine.arguments.contains("--filmlab-perf-tour-hdr"), s.edit.appliesFilm, !s.edit.hdr {
            s.switchHDR(true)
            let until = CACurrentMediaTime() + 20
            await pause(0.3)
            while s.isCatchingUp, CACurrentMediaTime() < until { await pause(0.025) }
            await pause(2.0)
        }
        speedFields["hdr"] = s.edit.hdr
        speedFields["headroom_shown"] = HDRScreen.shared.shown
        guard requireIsolatedLibrary(), self.session === s, uncovered else { miss("Open frame changed during setup"); return }
        let seconds = 2.0, rate = 60.0, steps = Int(seconds * rate)
        let write: (Double) -> Void, lift: () -> Void
        let shown: () -> AnyHashable?
        switch kind {
        case "light":
            let saved = s.edit.adjustments.exposure
            s.beganEdit()
            write = { f in s.moveEdit { $0.exposure = saved + (saved > 2 ? -1 : 1) * f } }
            lift = { s.endedEdit() }
            let live = s.layer2
            shown = { live.shown.map { AnyHashable(ObjectIdentifier($0)) } }
        case "wb":
            let saved = s.edit.decode, kelvin = saved.temperature
            s.began(.shoot)
            write = { f in s.change(underControl: true) { $0.decode.setTemperature(kelvin + (kelvin > 8000 ? -600 : 600) * f) } }
            // Back as it was kept (As Shot stays As Shot), then the lift.
            lift = { s.change(underControl: true) { $0.decode = saved }; s.ended() }
            shown = { s.developed.map { AnyHashable($0.stamp) } }
        default:
            let path: WritableKeyPath<FrameEdit, Double>, layer: ParamLayer, span: Double
            switch kind {
            case "exposure": (path, layer, span) = (\.params.exposureCompensationEV, .shoot, 1)
            case "grain": (path, layer, span) = (\.params.effects.grain, .shoot, 0.5)
            default: (path, layer, span) = (\.params.printBrightnessStops, .print, 1)
            }
            let binding = s.binding(path), editing = s.editing(layer)
            let saved = binding.wrappedValue
            let sign: Double = kind == "grain" ? (saved > 0.5 ? -1 : 1) : (saved > 2 ? -1 : 1)
            editing(true)
            write = { f in binding.wrappedValue = saved + sign * span * f }
            lift = { editing(false) }
            shown = { s.developed.map { AnyHashable($0.stamp) } }
        }
        // How often the page was told the edit had changed while the hand moved (`OpenFrameSession.edit`): each time
        // is a pass over every view that reads it.
        let told = DragTold()
        told.watch(s)
        let stampBefore = s.developed?.stamp
        let start = CACurrentMediaTime()
        var sample = 0, writes = 0, pictures = 0, last = shown(), landed: [Double] = []
        func look() {
            let now = shown()
            if now != last { last = now; pictures += 1; landed.append((CACurrentMediaTime() - start) * 1000) }
        }
        while sample < steps {
            let delay = start + Double(sample + 1) / rate - CACurrentMediaTime()
            if delay > 0 { await pause(delay) }
            look()
            // A stalled UI coalesces drag events. Never burst missed writes into one main turn.
            sample = min(steps, max(sample + 1, Int((CACurrentMediaTime() - start) * rate)))
            // Out and back, never the same value twice in a row but at the turn.
            write(Double(min(sample, steps - sample)) / Double(steps / 2))
            writes += 1
        }
        let during = pictures, moved = CACurrentMediaTime()
        let twinDuring = s.developedCGImage.flatMap(DisplayPicture.of) != nil
        told.watching = false
        let toldDuring = told.count
        lift()
        // The picture of the value the hand left: the last one to land once nothing is owed.
        var caughtUp = moved
        let deadline = moved + 10
        while CACurrentMediaTime() < deadline {
            await pause(0.004)
            let before = pictures
            look()
            if pictures != before { caughtUp = CACurrentMediaTime() }
            if !s.isCatchingUp, CACurrentMediaTime() - max(caughtUp, moved) > 0.6 { break }
        }
        let gaps = zip(landed.dropFirst(), landed).map { $0 - $1 }.sorted()
        speedFields["file"] = frame.fileName
        speedFields["drag_writes"] = writes
        speedFields["drag_seconds"] = moved - start
        speedFields["pictures_during"] = during
        speedFields["pictures_per_second"] = Double(during) / max(moved - start, 0.001)
        speedFields["first_picture_ms"] = landed.first ?? -1
        speedFields["picture_gap_p50_ms"] = gaps.isEmpty ? -1 : gaps[gaps.count / 2]
        speedFields["picture_gap_max_ms"] = gaps.last ?? -1
        speedFields["after_lift_ms"] = pictures > during ? (caughtUp - moved) * 1000 : 0
        speedFields["pictures_after"] = pictures - during
        speedFields["edit_told_during"] = toldDuring
        // The picture the page is left with is the one of the edit it is left with (the hand comes back to where it
        // began, so it is also the picture from before the drag).
        let wanted = s.shownEdit
        speedFields["stamp_wanted"] = model.darkroom.stamp(frame, edit: wanted, longEdge: frame.previewDevelopLongEdge(wanted)) ?? ""
        speedFields["stamp_after"] = s.developed?.stamp ?? ""
        speedFields["stamp_before"] = stampBefore ?? ""
        speedFields["edit_is_shown_edit"] = s.edit == wanted
        // The canvas draws the picture's twin for the screen (`DisplayPicture`), under the hand and after it; the picture
        // itself stays the 16-bit one.
        speedFields["twin_during"] = twinDuring
        speedFields["twin_after"] = s.developedCGImage.flatMap(DisplayPicture.of) != nil
        speedFields["bits_after"] = s.developedCGImage?.bitsPerComponent ?? 0
        speedFields["caught_up"] = !s.isCatchingUp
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
