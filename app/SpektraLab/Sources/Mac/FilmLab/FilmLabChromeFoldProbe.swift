import SwiftUI
import UIKit

/// Launched on a check copy only. Both pages may appear; there is one clock for the front window.
@MainActor enum FilmLabChromeFoldProbe {
    nonisolated static let enabled = ProcessInfo.processInfo.arguments.contains("--filmlab-fold-probe")
    nonisolated static let fractions = Fractions()
    private static var started = false
    private static weak var previewPort: FilmLabChromeDrawing.Port?
    private static var requests: [String: Int] = [:]
    private static var pressTime: TimeInterval?
    private static var marks: [String: Double] = [:]

    static func mark(_ name: String) {
        guard let pressTime, marks[name] == nil else { return }
        marks[name] = (CACurrentMediaTime() - pressTime) * 1000
    }

    final class Fractions: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: CGFloat] = [:]
        func editing(_ col: CGFloat, _ strip: CGFloat) {
            lock.withLock { values["col"] = col; values["strip"] = strip }
        }
        func library(_ sidebar: CGFloat, _ preview: CGFloat) {
            lock.withLock { values["sidebar"] = sidebar; values["preview"] = preview }
        }
        func read(_ name: String) -> CGFloat? { lock.withLock { values[name] } }
    }

    static func preview(_ port: FilmLabChromeDrawing.Port) { previewPort = port }
    static func request(_ kind: String) {
        requests[kind, default: 0] += 1
        mark(kind)
    }

    static func startIfAsked(_ model: AppServices) {
        guard enabled, !started else { return }
        started = true
        Task { await run(model) }
    }

    private static func wait(_ predicate: () -> Bool) async -> Bool {
        let deadline = CACurrentMediaTime() + 30
        while !predicate(), CACurrentMediaTime() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        return predicate()
    }

    private static func run(_ model: AppServices) async {
        let names = FilmLabChromeOptions.value("--filmlab-fold-probe")?.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        let path = FilmLabChromeOptions.value("--filmlab-fold-log") ?? NSTemporaryDirectory() + "FilmLab-fold.jsonl"
        let url = URL(fileURLWithPath: path)
        let browser = MacLibraryBrowser.shared, layout = FilmLabLibraryLayout.shared
        do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
        catch { NSLog("[filmlab-fold] %@: %@", path, error.localizedDescription); return }
        var output = Data()
        func line(_ row: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: row) { output.append(data); output.append(10) }
        }
        func flush() {
            do { try output.write(to: url, options: .atomic) }
            catch { NSLog("[filmlab-fold] %@: %@", path, error.localizedDescription) }
        }
        func editing() -> Bool { MacShellPath.develop(model.router.path) != nil }
        func mode() -> WorkspaceMode { editing() ? MacShellBar.shared.develop?.surface ?? .develop : .library }
        func visible(_ name: String) -> Bool {
            switch name {
            case "col": return MacShellBar.shared.develop?.columnShown == true
            case "strip": return ShellFilmStrip.shown
            case "sidebar": return browser.sidebarShown
            default: return layout.previewShown
            }
        }
        func toggle(_ name: String) {
            switch name {
            case "col": MacShellBar.shared.develop?.toggleColumn()
            case "strip": browser.viewerShown.toggle()
            case "sidebar": browser.sidebarShown.toggle()
            default: layout.previewShown.toggle()
            }
        }
        func rect(_ r: CGRect?) -> Any {
            guard let r, !r.isNull, r.width > 0, r.height > 0 else { return NSNull() }
            return [r.minX, r.minY, r.width, r.height]
        }
        func geometry() -> (viewer: CGRect?, picture: CGRect?, ready: Bool) {
            if !editing() {
                guard let port = previewPort, port.window?.isKeyWindow == true, let rowID = port.row,
                      let row = model.macLibrary.actionRows.first(where: { $0.id == rowID }) else { return (nil, nil, false) }
                let kept = row.develop.flatMap { model.library.frame($0.frameID) }.map { MacShownFrame.of($0, model: model) }
                let ref: PictureRef = kept.flatMap { Layer2Copies.shared.served($0) ?? $0.shownDevelop?.picture }
                    ?? kept?.picture ?? .file(row.url)
                let a = MacRowLayout.aspect(of: row, library: model.library, model: model)
                let regions = port.probeFrames(aspect: a)
                return (regions.0, port.hasPictureSlot ? regions.1 : nil, port.hasPictureSlot && ThumbnailStore.shared.cachedAny(ref) != nil)
            }
            let frame = MacShellBar.shared.develop?.frameID
            let marks = FilmLabStressMark.Marker.mounted.allObjects.filter {
                $0.window?.isKeyWindow == true && $0.sample?.frame == frame
            }
            let viewer = marks.first { $0.sample?.kind == .viewer }?.rect
            let picture = marks.first { $0.sample?.kind == .picture }
            let ready = picture?.sample?.image.flatMap { ThumbnailStore.shared.cachedAny($0) } != nil
            return (viewer, picture?.rect, ready)
        }

        line(["type": "start", "folds": names, "slow": FilmLabChromeOptions.slow,
              "units": "window points and monotonic milliseconds", "renderRequests": "distinct canvas/full-view scheduler job IDs since press"])
        flush()
        var errors: [String] = []
        var unexpectedBlankFrames = 0
        defer {
            line(["type": "summary", "result": errors.isEmpty ? "completed" : "incomplete", "errors": errors,
                  "unexpectedBlankFrames": unexpectedBlankFrames])
            flush()
        }
        guard !names.isEmpty, names.allSatisfy({ ["col", "strip", "sidebar", "preview"].contains($0) }) else {
            errors.append("invalid fold list")
            return
        }
        let direct = ProcessInfo.processInfo.arguments.contains("--develop")
        guard await wait({ !FilmLabHome.shared.shown && !FilmLabHome.shared.welcome &&
            (direct ? editing() && MacShellBar.shared.develop != nil : !model.macLibrary.actionRows.isEmpty) }) else {
            errors.append("workspace not ready")
            return
        }
        var sample: ((TimeInterval) -> Void)?
        var warmed = false
        let link = FilmLabModeProbe.frameClock { now in warmed = true; sample?(now) }
        defer { link.invalidate(); pressTime = nil }
        guard await wait({ warmed }) else { errors.append("display unavailable"); return }
        let editingMode = mode() == .library ? WorkspaceMode.develop : mode()
        for name in names {
            let wantsLibrary = name == "sidebar" || name == "preview"
            if wantsLibrary && editing() { FilmLabModeProbe.go(.library, model: model) }
            if !wantsLibrary && !editing() { FilmLabModeProbe.go(editingMode, model: model) }
            guard await wait({ wantsLibrary ? !editing() : editing() && mode() == editingMode && MacShellBar.shared.develop != nil }) else {
                errors.append("\(name): destination unavailable")
                continue
            }
            if wantsLibrary {
                let visibleRows = FilmLabRollFilterState.shared.visibleRows(model.macLibrary, library: model.library).rows
                if browser.primary(visibleRows) == nil, let row = visibleRows.first {
                    browser.click(row.id, command: false, shift: false, in: visibleRows)
                }
            }
            guard await wait({ FilmLabMotionFlight.current?.active != true && fractions.read(name) != nil &&
                ((wantsLibrary && !layout.previewShown) || geometry().ready) }) else {
                errors.append("\(name): picture or layout not ready")
                continue
            }

            let initial = visible(name)
            for leg in ["toggle", "restore"] {
                var frames: [[String: Any]] = []
                var start = 0.0, last = 0.0
                requests = ["canvasProxy": 0, "layer2Display": 0, "detail": 0, "libraryPreview": 0]
                func jobIDs() -> Set<UUID> {
                    let kinds: Set<String> = [JobKind.canvasDevelop.rawValue, JobKind.canvasReprint.rawValue, JobKind.fullView.rawValue]
                    let scheduled = model.scheduler.snapshots.filter { kinds.contains($0.job.kind.rawValue) }.map(\.id)
                    return Set(scheduled + model.scheduler.records.filter { kinds.contains($0.kind) }.map(\.jobID))
                }
                let prior = jobIDs()
                var seen: Set<UUID> = []
                line(["type": "press", "fold": name, "leg": leg, "wasOpen": visible(name), "mode": mode().rawValue, "pro": ProMode.shared.on])
                sample = { now in
                    let g = geometry()
                    seen.formUnion(jobIDs().subtracting(prior))
                    let fraction = fractions.read(name)
                    let blank = !g.ready || g.picture == nil
                    let hidden = wantsLibrary && (fractions.read("preview") ?? 0) == 0
                    if blank && !hidden { unexpectedBlankFrames += 1 }
                    frames.append(["type": "frame", "fold": name, "leg": leg, "elapsedMs": (now - start) * 1000,
                          "frameGapMs": (now - last) * 1000, "fraction": fraction.map { $0 as Any } ?? NSNull(),
                          "pictureFrame": rect(g.picture), "viewerFrame": rect(g.viewer),
                          "blank": blank, "previewHidden": hidden,
                          "renderRequests": seen.count, "sizeRequests": requests, "gridColumns": browser.columns])
                    last = now
                }
                marks.removeAll(keepingCapacity: true)
                start = CACurrentMediaTime()
                last = start
                pressTime = start
                toggle(name)
                mark("toggleReturned")
                let seconds = leg == "toggle" ? 1.5 : max(1.5, FilmLabChromeOptions.slow * 1.5)
                try? await Task.sleep(for: .seconds(seconds))
                sample = nil
                pressTime = nil
                for frame in frames { line(frame) }
                line(["type": "timing", "fold": name, "leg": leg, "millisecondsSincePress": marks])
                flush()
            }
            let endpoint: CGFloat = initial ? 1 : 0
            if visible(name) != initial || abs((fractions.read(name) ?? -2) - endpoint) > 0.001 {
                errors.append("\(name): endpoint mismatch")
            }
        }
    }
}
