// Opt-in instrumentation for a home Import Photos panel answer. The original main-actor
// task consumes the answer. Only the synthetic path-list decoding precedes time zero.
import Foundation
import Observation
import UIKit

/// Check arguments that act on real files (delete, import, create) work only in a throw-away check copy, whose
/// bundle identifier contains `.check.`; a shipped build ignores them.
enum FilmLabCheckCopy {
    static let isOne = Bundle.main.bundleIdentifier?.contains(".check.") == true
}

@MainActor
final class FilmLabImportProbe {
    static let shared: FilmLabImportProbe? = FilmLabCheckCopy.isOne
        && ["--filmlab-import-list", "--filmlab-stall-monitor", RawE2ECheck.flag].contains(where: CommandLine.arguments.contains) ? FilmLabImportProbe() : nil
    let hasList = CommandLine.arguments.contains("--filmlab-import-list")
    let folder: URL
    let mode: FilmLabImport.Mode?
    private var launched = false
    private var monitor: FilmLabImportHeartbeat?
    private weak var model: AppServices?

    private init() {
        let folderPath = FilmLabCheckArgs.value("--filmlab-import-destination") ?? FilmLabCheckArgs.value("-filmlab.import.folder")
        if CommandLine.arguments.contains(RawE2ECheck.flag) {
            folder = CatalogSourcesStore.root.appending(path: "RawChecks/" + UUID().uuidString)
            mode = .copy
            RawE2ECheck.arm()
            return
        }
        folder = folderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appending(path: "FilmLab-home7-" + UUID().uuidString)
        switch FilmLabCheckArgs.value("--filmlab-import-mode") {
        case "copy": mode = .copy
        case "inplace": mode = .inPlace
        default: mode = nil
        }
        if !hasList { monitor = FilmLabImportHeartbeat(count: 0, initialStage: "monitor_started") }
    }

    func start(model: AppServices, action: @escaping @MainActor () -> Void) {
        guard !launched else { return }
        launched = true
        self.model = model
        if CommandLine.arguments.contains(RawE2ECheck.flag) {
            Task { await RawE2ECheck.run(model, projectParent: folder) }
            return
        }
        guard hasList else { return }
        DispatchQueue.main.async {
            if FilmLabOpening.shared.active { FilmLabOpening.shared.leave(completion: action) }
            else { FilmLabHome.shared.welcome = false; action() }
        }
    }

    func panelAnswer() -> [URL]? {
        do {
            guard let file = FilmLabCheckArgs.value("--filmlab-import-list"), file.hasPrefix("/") else {
                throw CocoaError(.fileReadInvalidFileName)
            }
            for flag in ["--filmlab-import-destination", "-filmlab.import.folder"] where CommandLine.arguments.contains(flag) {
                guard FilmLabCheckArgs.value(flag)?.hasPrefix("/") == true else { throw CocoaError(.fileWriteInvalidFileName) }
            }
            guard !CommandLine.arguments.contains("--filmlab-import-mode") || mode != nil else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            let contents = try String(contentsOfFile: file, encoding: .utf8)
            let lines = contents.split(whereSeparator: \.isNewline)
            guard !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix("/") }) else { throw CocoaError(.fileReadInvalidFileName) }
            let urls = lines.map { URL(filePath: String($0), directoryHint: .inferFromPath) }
            monitor = FilmLabImportHeartbeat(count: urls.count)
            return urls
        } catch {
            FilmLabImportHeartbeat.write("ERROR stage=list reason=\(error.localizedDescription)")
            FilmLabImportHeartbeat.write("DONE status=error imported=0")
            return nil
        }
    }

    func mark(_ stage: String, count: Int = 0) { monitor?.mark(stage, count: count) }

    func presented(_ id: MacImportRequest.ID, session: MacImportSession) {
        guard monitor != nil else { return }
        session.newCatalogFolder = folder
        // Keep the normal duplicate-index workload when reopening a scratch catalog.
        // A registry that mentions an external catalog must not direct a check's writes there.
        if let existing = session.destinationSource?.url {
            let root = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if !existing.resolvingSymlinksInPath().standardizedFileURL.pathComponents.starts(with: root) {
                session.destination = .newCatalog
            }
        }
        mark("flow_shown")
    }

    func confirmWhenReady(_ session: MacImportSession, confirm: () async -> Void) async {
        guard monitor != nil, CommandLine.arguments.contains("--filmlab-import-go") else { return }
        // The page has accepted its Finder picks, so both tasks (if any) are installed.
        await session.scanFinished()
        await session.existingRead()
        if let delay = FilmLabCheckArgs.value("--filmlab-import-go").flatMap(Double.init), delay.isFinite, delay > 0 {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        guard !session.closed else { return }
        guard session.canImport else { fail(session.problem ?? session.notReady ?? "No eligible pictures"); return }
        await confirm()
    }

    private var titleCalls = 0, titleSeconds = 0.0
    private var rowBuilds = 0, rowSeconds = 0.0
    func measuredTitle(since start: TimeInterval) {
        titleSeconds += ProcessInfo.processInfo.systemUptime - start
        titleCalls += 1
    }
    func measuredRows(since start: TimeInterval) {
        rowSeconds += ProcessInfo.processInfo.systemUptime - start
        rowBuilds += 1
    }
    func reportUI() {
        monitor?.ui(titleCalls: titleCalls, titleMS: Int(titleSeconds * 1000),
                    rowBuilds: rowBuilds, rowMS: Int(rowSeconds * 1000))
    }

    func fail(_ reason: String) {
        monitor?.end(status: "error", imported: added, reason: reason)
        monitor = nil
    }

    func emptyCancellation() {
        monitor?.end(status: "partial", imported: 0)
        monitor = nil
    }

    private var added = 0
    private var imageIDs = Set<String>()
    private var sawRows = false

    func chunkAdded(_ chunk: MacImportChunk) {
        added += chunk.added
        imageIDs.formUnion(chunk.images.values)
    }

    private func containsImport(_ rows: [MacImage], source: MacSource.ID) -> Bool {
        rows.contains { $0.id.source == source && (imageIDs.isEmpty || imageIDs.contains($0.id.image)) }
    }

    // reload() publishes rows before awaiting facets. Observe that first readable publication
    // separately from showImport returning and the cover disappearing.
    func watchPublication(in source: MacSource.ID) {
        guard let store = model?.macLibrary, monitor != nil, !sawRows, added > 0 else { return }
        let visible = withObservationTracking {
            store.selectedSourceID == source && containsImport(store.images, source: source)
        } onChange: {
            DispatchQueue.main.async { self.watchPublication(in: source) }
        }
        if visible { rowsPublished(store.images.count) }
    }

    private func rowsPublished(_ count: Int) {
        guard !sawRows else { return }
        sawRows = true
        mark("library_published", count: count)
    }

    /// The library attaches this UIKit view to its grid in both window layouts.
    /// Its current rows verify the actual grid without depending on a captured rectangle.
    private func visibleGrid(source: MacSource.ID, empty: Bool) -> Int? {
        func visit(_ view: UIView) -> Int? {
            guard !view.isHidden, view.alpha > 0, let window = view.window else { return nil }
            if let port = view as? FilmLabChromeDrawing.Port, !port.bounds.isEmpty,
               window.bounds.intersects(port.convert(port.bounds, to: window)),
               containsImport(port.gridRows, source: source) { return port.gridRows.count }
            for child in view.subviews {
                if let count = visit(child) { return count }
            }
            return nil
        }
        if empty { return 0 }
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                if let count = visit(window) { return count }
            }
        }
        return nil
    }

    private(set) var openedProjectID: MacSource.ID?

    func published(source: MacSource.ID, imported: Int, partial: Bool = false) {
        if CommandLine.arguments.contains(RawE2ECheck.flag) { openedProjectID = source }
        guard let monitor else { return }
        added = imported
        guard let model else { fail("Main window did not attach to import monitor"); return }
        let store = model.macLibrary
        if store.selectedSourceID == source, imported == 0 || containsImport(store.images, source: source) {
            rowsPublished(store.images.count)
        }
        // A released UIKit presenter is reported as "not noted". The SwiftUI
        // cover's onDisappear clears importShown. Both are valid after dismissal.
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        func checkGrid() {
            guard self.monitor === monitor else { return }
            let browser = MacLibraryBrowser.shared
            if !FilmLabHome.shared.shown, !FilmLabHome.shared.welcome,
               MacShellPath.develop(model.router.path) == nil,
               !browser.importAsked, browser.importShown == nil,
               store.selectedSourceID == source,
               let count = self.visibleGrid(source: source, empty: imported == 0 && store.images.isEmpty) {
                self.rowsPublished(store.images.count)
                self.mark("grid_showing", count: count)
                self.reportUI()
                monitor.end(status: partial ? "partial" : "ok", imported: imported)
                self.monitor = nil
            } else if ProcessInfo.processInfo.systemUptime >= deadline, !browser.importAsked, browser.importShown == nil,
                      store.selectedSourceID == source, imported == 0 || self.containsImport(store.images, source: source) {
                // The rows are published and the cover is gone; the grid view itself was not found.
                self.mark("grid_unverified", count: store.images.count)
                self.reportUI()
                monitor.end(status: partial ? "partial" : "ok", imported: imported)
                self.monitor = nil
            } else if ProcessInfo.processInfo.systemUptime >= deadline {
                self.fail(store.activity.problem ?? "Destination published but library did not become visible after dismissal")
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { checkGrid() }
            }
        }
        DispatchQueue.main.async { checkGrid() }
    }
}

// One outstanding ping. A two-second freeze counts once, including in the live
// snapshot, and never leaves 200 obsolete callbacks for the main queue to drain.
private final class FilmLabImportHeartbeat: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FilmLab.home7", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private let start = ProcessInfo.processInfo.systemUptime
    private var stage = "list_received"
    private var pending: TimeInterval?
    private var lastReport: TimeInterval = 0
    private var longest = 0.0, stalled = 0.0
    private var over100 = 0, over250 = 0
    private var finished = false

    init(count: Int, initialStage: String = "list_received") {
        stage = initialStage
        timer = DispatchSource.makeTimerSource(queue: queue)
        Self.write("STAGE name=\(initialStage) ms=0 count=\(count)")
        timer.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        lastReport = start
        // Queue the first marker before handing the caller its URLs, including an immediate stall.
        queue.sync { tick() }
        timer.resume()
    }

    static func write(_ message: String) {
        let line = message.components(separatedBy: .newlines).joined(separator: " ")
        FileHandle.standardError.write(Data("HOME7 \(line)\n".utf8))
    }

    private func tick() {
        guard !finished else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if pending == nil {
            pending = now
            DispatchQueue.main.async { [self] in
                let delay = (ProcessInfo.processInfo.systemUptime - now) * 1000
                queue.async { [self] in
                    longest = max(longest, delay)
                    if delay > 100 { over100 += 1; stalled += delay }
                    if delay > 250 { over250 += 1 }
                    pending = nil
                }
            }
        }
        if now - lastReport >= 1 {
            lastReport = now
            Self.write("PROGRESS stage=\(stage) " + stats(now))
        }
    }

    private func stats(_ now: TimeInterval) -> String {
        let live = pending.map { max(0, (now - $0) * 1000) } ?? 0
        return "ms=\(Int((now - start) * 1000)) pending_ms=\(Int(live)) max_ms=\(Int(max(live, longest)))"
            + " over100=\(over100 + (live > 100 ? 1 : 0)) over250=\(over250 + (live > 250 ? 1 : 0))"
            + " stalled_ms=\(Int(stalled + (live > 100 ? live : 0)))"
    }

    func mark(_ name: String, count: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            stage = name
            Self.write("STAGE name=\(name) ms=\(Int((now - start) * 1000)) count=\(count)")
        }
    }

    func ui(titleCalls: Int, titleMS: Int, rowBuilds: Int, rowMS: Int) {
        queue.async {
            Self.write("UI title_calls=\(titleCalls) title_ms=\(titleMS) row_builds=\(rowBuilds) row_ms=\(rowMS)")
        }
    }

    func end(status: String, imported: Int, reason: String? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.sync {
            finished = true
            timer.cancel()
            if let reason { Self.write("ERROR stage=\(stage) reason=\(reason)") }
            Self.write("DONE status=\(status) imported=\(imported) " + stats(now))
        }
    }
}

/// Check-only: `--filmlab-window-corner` parks every visible app window in the screen's bottom-right corner and
/// gives the keyboard back, so a check run never covers the owner's work. Size comes from the argument "W,H".
@MainActor
enum FilmLabCheckCorner {
    private static var started = false
    static func startIfAsked() {
        guard !started, CommandLine.arguments.contains("--filmlab-window-corner") else { return }
        started = true
        let parts = (FilmLabCheckArgs.value("--filmlab-window-corner") ?? "").split(separator: ",").compactMap { Double($0) }
        let size = parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : CGSize(width: 1000, height: 700)
        for delay in [0.0, 0.3, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { park(size) }
        }
    }
    private static func park(_ size: CGSize) {
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject],
              let screen = (NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "mainScreen") as? NSObject,
              let area = (screen.value(forKey: "visibleFrame") as? NSValue)?.cgRectValue else { return }
        let sel = NSSelectorFromString("setFrame:display:")
        typealias Fn = @convention(c) (NSObject, Selector, CGRect, Bool) -> Void
        for window in windows where (window.value(forKey: "isVisible") as? Bool) == true {
            guard let frame = (window.value(forKey: "frame") as? NSValue)?.cgRectValue, frame.height > 200 else { continue }
            let fn = unsafeBitCast(window.method(for: sel), to: Fn.self)
            fn(window, sel, CGRect(x: area.maxX - size.width, y: area.minY, width: size.width, height: size.height), true)
        }
        app.perform(NSSelectorFromString("deactivate"))
    }
}
