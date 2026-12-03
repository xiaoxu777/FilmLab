// Opt-in Catalyst check. The driver calls the same closures as the window controls.
// Times in the JSONL share Instruments' Mach absolute clock. No sampling the main thread's stack.
import Darwin
import Foundation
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
    private var previous: UInt64 = 0
    private var gaps: [Double] = []
    private var target: MacImage?
    private var scrollOrigin: CGFloat?
    private var missedFlight = false
    private var firstID: MacImage.ID?
    private var visited: Set<MacImage.ID> = []
    private var stages: [String: Double] = [:]
    // A warm return can already be drawing the correct kept develop. Confirm its stamp against
    // the live delivery later, without re-serializing a wire on main to time the cache hit.
    private var keptFit: (stamp: String, tick: UInt64)?
    private var expectedMode: WorkspaceMode?
    private var status = "ok", reason = ""
    private var incomplete = 0, skipped = 0
    private var checkedLibrary: (MacSource.ID, String, PreviewHome)?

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
        writer.tourLine(row)
    }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    private func requireIsolatedLibrary() -> Bool {
        if let source = store.selectedSource, let path = source.path, let home = source.previewHome {
            let library = (source.id, path, home)
            if let checkedLibrary, checkedLibrary == library { return true }
            if let root = FilmLabCheckOutput.container,
               let sourceRoot = FilmLabCheckOutput.resolvedDirectory(path),
               let previewRoot = FilmLabCheckOutput.resolvedDirectory(home.root.path),
               FilmLabCheckOutput.contains(sourceRoot, in: root),
               FilmLabCheckOutput.contains(previewRoot, in: root),
               previewDirectoryIsInside(home.folder, root: root),
               previewDirectoryIsInside(ImportService.previews, root: root) {
                checkedLibrary = library
                return true
            }
        }
        let error = "library outside the check copy"
        FileHandle.standardError.write(Data("perf-tour: \(error)\n".utf8))
        finish(error: error)
        return false
    }

    private func previewDirectoryIsInside(_ destination: URL, root: String) -> Bool {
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
        guard repeats > 0, names.allSatisfy(Self.defaults.contains) else {
            finish(error: "Unknown step or invalid repeat count"); return
        }
        let deadline = CACurrentMediaTime() + 60
        while true {
            if store.selectedSource != nil {
                guard requireIsolatedLibrary() else { return }
                if !store.images.isEmpty, store.activity.working == nil { break }
            }
            if CACurrentMediaTime() >= deadline { finish(error: "Catalog did not become ready"); return }
            await pause(0.1)
        }
        FilmLabHome.shared.shown = false
        FilmLabHome.shared.welcome = false
        while store.hasMore {
            let before = store.images.count
            await store.loadMore()
            guard requireIsolatedLibrary() else { return }
            guard store.images.count > before else { finish(error: "Catalog paging made no progress"); return }
        }
        let browser = MacLibraryBrowser.shared
        let stripWasShown = browser.viewerShown, filmWasFolded = DevelopPanelPrefs.shared.filmRowCollapsed
        for round in 1...repeats {
            scrollOrigin = nil
            // Reset the fold fixtures between repeats, outside the measured windows.
            if names.contains("fold-strip") || names.contains(where: { ["cold", "jpeg", "dng"].contains($0) }) {
                browser.viewerShown = true
            }
            if let firstFold = names.first(where: { $0 == "fold-section" || $0 == "unfold-section" }) {
                DevelopPanelPrefs.shared.filmRowCollapsed = firstFold == "unfold-section"
            }
            await pause(2.5)
            for name in names {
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
                if (name == "open" || name == "reopen"), mode == .library, uncovered {
                    let visible = rows
                    row = name == "reopen" ? visible.first { $0.id == firstID } : nil
                    if row == nil {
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
            }
        }
        guard requireIsolatedLibrary() else { return }
        if browser.viewerShown != stripWasShown { browser.viewerShown = stripWasShown }
        if DevelopPanelPrefs.shared.filmRowCollapsed != filmWasFolded { DevelopPanelPrefs.shared.filmRowCollapsed = filmWasFolded }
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
        default: return
        }
        guard mode != destination else { return }
        line("setup", ["for_step": name, "destination": destination.rawValue])
        if destination == .develop, mode == .library {
            let visible = rows
            let row = name == "prev" ? visible.dropFirst().first : visible.first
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
        stages.removeAll(keepingCapacity: true)
        gaps.removeAll(keepingCapacity: true)
        Self.watch?.changeStep(step, name: name)
        let id = OSSignpostID(log: tourLog)
        os_signpost(.begin, log: tourLog, name: "Step", signpostID: id, "%{public}d %{public}@", step, name)
        began = mach_absolute_time()
        previous = began
        line("begin", ["round": round], at: began)
        await perform(name, selected: selected, stripRows: stripRows)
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
        if !reason.isEmpty { result["reason"] = reason }
        if status == "incomplete" { incomplete += 1 }
        if status == "skipped" { skipped += 1 }
        line("step", result, at: now)
        began = 0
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

    private func expect(_ row: MacImage) {
        target = row
        expectedMode = .develop
        let frame = row.develop.flatMap { model.library.frame($0.frameID) }
        line("target", ["file": row.fileName, "row": row.id.image, "kind": row.kind.rawValue,
                        "had_frame": row.develop != nil, "had_kept_preview": frame?.shownDevelop != nil,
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
        let ms = TourClock.seconds(began, now) * 1000
        stages[value] = ms
        var fields: TourFields = ["stage": value, "ms": ms, "signal": signal, "file": target?.fileName ?? ""]
        if let confirmed { fields["confirmed_mach"] = confirmed }
        line("stage", fields, at: now)
    }
    private func finish(error: String? = nil) {
        link?.invalidate()
        link = nil
        let ranked = Self.watch?.stop() ?? []
        var fields: TourFields = ["worst_stalls": ranked, "steps_run": step, "incomplete": incomplete, "skipped": skipped]
        if let error { fields["error"] = error }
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
        if let frame, let picture, let image {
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
