// Check copies only. Each press gets its own one-second window, even if another press supersedes it.
import SwiftUI
import UIKit
import Darwin

enum FilmLabSwitchTiming {
    static func start() -> Double? {
        FilmLabSwitchStress.enabled ? CACurrentMediaTime() : nil
    }

    // May also bracket ImageIO or Canvas on a worker. Keep that time out of main-thread attribution.
    static func end(_ label: String, _ start: Double?) {
        guard let start else { return }
        let end = CACurrentMediaTime(), main = Thread.isMainThread
        guard end - start >= 0.001 else { return }
        let record = { @MainActor in
            FilmLabSwitchStress.running?.work(label, start: start, end: end, main: main)
        }
        if main { MainActor.assumeIsolated { record() } }
        else { Task { @MainActor in record() } }
    }

    @inline(__always) static func measure<T>(_ label: String, _ body: () -> T) -> T {
        let begin = start()
        defer { end(label, begin) }
        return body()
    }
}

// Weak, attached markers only. A retained library page and an outgoing develop page can coexist.
// Read their presentation layers in the same window at sample time, before the viewer's clip.
struct FilmLabStressMark: UIViewRepresentable {
    enum Kind { case viewer, picture, edge, edgeBitmap, libraryViewer, libraryPicture }
    let kind: Kind
    let frame: UUID?
    let row: MacImage.ID?
    let image: PictureRef?
    let aspect: Double?
    let zoom: CGFloat?
    let slot: Int
    let mask: Path?
    let area: CGSize?
    let details: [String: Any]

    init(_ kind: Kind, frame: UUID? = nil, row: MacImage.ID? = nil, image: PictureRef? = nil,
         aspect: Double? = nil, zoom: CGFloat? = nil, slot: Int = 0, mask: Path? = nil, area: CGSize? = nil,
         details: [String: Any] = [:]) {
        self.kind = kind; self.frame = frame; self.row = row; self.image = image; self.aspect = aspect
        self.zoom = zoom; self.slot = slot; self.mask = mask; self.area = area; self.details = details
    }

    @MainActor final class Marker: UIView {
        static let mounted = NSHashTable<Marker>.weakObjects()
        var sample: FilmLabStressMark?
        var rect: CGRect? { windowPath?.boundingRect }
        var visible: Bool { FilmLabStressMark.opacity(of: layer) > 0.01 }
        var windowPath: Path? {
            guard let window, let sample, bounds.width > 0, bounds.height > 0 else { return nil }
            var r = bounds
            let path: Path
            if let mask = sample.mask, let area = sample.area, area.width > 0, area.height > 0 {
                path = mask.applying(CGAffineTransform(scaleX: bounds.width / area.width, y: bounds.height / area.height))
            } else {
                if let a = sample.aspect, a > 0 {
                    let w = min(bounds.width, bounds.height * a), h = w / a
                    r = CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
                }
                path = Path(r)
            }
            let presented = layer.presentation(), root = window.layer.presentation()
            func point(_ p: CGPoint) -> CGPoint {
                if let presented, let root { return presented.convert(p, to: root) }
                return convert(p, to: window)
            }
            let o = point(.zero), x = point(CGPoint(x: 1, y: 0)), y = point(CGPoint(x: 0, y: 1))
            return path.applying(CGAffineTransform(a: x.x - o.x, b: x.y - o.y, c: y.x - o.x, d: y.y - o.y, tx: o.x, ty: o.y))
        }
    }
    @MainActor static func opacity(of layer: CALayer) -> CGFloat {
        var opacity: CGFloat = 1
        var node: CALayer? = layer
        while let current = node {
            let shown = current.presentation() ?? current
            if shown.isHidden { return 0 }
            opacity *= CGFloat(shown.opacity)
            node = current.superlayer
        }
        return opacity
    }
    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        Marker.mounted.add(view)
        return view
    }
    func updateUIView(_ view: Marker, context: Context) {
        view.sample = self
        // A fast render can replace the giant stand-in long before the 1.6 s settle.
        // Sample its actual presentation on a display tick, not while updating the SwiftUI hierarchy.
        if kind == .edge { FilmLabSwitchStress.running?.edgeUpdated = true }
    }
}

@MainActor final class FilmLabSwitchStress {
    nonisolated static let enabled = ProcessInfo.processInfo.arguments.contains("--filmlab-switch-stress")
    private(set) static var running: FilmLabSwitchStress?
    private static func arg(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func startIfAsked(_ model: AppServices) {
        guard enabled, running == nil else { return }
        let run = FilmLabSwitchStress(model)
        running = run
        Task { await run.run() }
    }

    private let model: AppServices
    private let seed: UInt64
    private var random: UInt64
    private let count: Int
    private let script: [String]
    private let keepPhoto = ProcessInfo.processInfo.arguments.contains("--filmlab-switch-keep-photo")
    private var pinnedRow: MacImage.ID?
    private var pinnedFrame: UUID?
    private let interval: Double
    private let handle: FileHandle
    private let io = DispatchQueue(label: "filmlab.switch-stress.jsonl", qos: .utility)
    private let origin = CACurrentMediaTime()
    private var step = 0
    private var failures = 0, missing = 0, skipped = 0, switches = 0, verified = 0
    private var transientOversize = 0, settledOversize = 0, recovered = 0
    fileprivate var edgeUpdated = false
    private var lastEdgeOutside: Bool?
    private var requested: WorkspaceMode?
    private var baseline: CGRect?
    private var clock: CADisplayLink?
    private var ticks: [Double] = []
    private var stalls: [(start: Double, end: Double)] = []
    private var opened: [(step: Int, from: String, to: String, start: Double)] = []
    private var heartbeat: DispatchSourceTimer?

    private init(_ model: AppServices) {
        self.model = model
        seed = Self.arg("--filmlab-switch-seed").flatMap(UInt64.init) ?? UInt64.random(in: 0...UInt64.max)
        random = seed
        count = Self.arg("--filmlab-switch-stress").flatMap(Int.init) ?? 0
        script = Self.arg("--filmlab-switch-script")?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        interval = Self.arg("--filmlab-switch-interval").flatMap(Double.init) ?? 2
        let path = Self.arg("--filmlab-switch-log") ?? NSTemporaryDirectory() + "FilmLab-switch.jsonl"
        do {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: path) { try Data().write(to: url) }
            handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
        } catch { NSLog("[switch-stress] %@: %@", path, error.localizedDescription); exit(2) }
        NSLog("[switch-stress] %@", path)
    }

    private var dev: MacDevelopBar? { MacShellPath.develop(model.router.path) == nil ? nil : MacShellBar.shared.develop }
    private var mode: WorkspaceMode {
        MacShellPath.develop(model.router.path) == nil ? .library : dev?.surface ?? .develop
    }
    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil }
    }
    private var browser: MacLibraryBrowser { .shared }

    private var displayedRows: [MacImage] {
        browser.fullGrid ? model.macLibrary.actionRows : FilmLabRollFilterState.shared.visibleRows(model.macLibrary, library: model.library).rows
    }

    private func checkPhoto() {
        guard keepPhoto else { return }
        if mode == .library {
            if let row = browser.primary(model.macLibrary.actionRows), row.id != pinnedRow { finish("photo-changed-in-library") }
        } else if let frame = dev?.frameID {
            if let pinnedFrame, frame != pinnedFrame { finish("photo-changed-in-develop") }
            pinnedFrame = frame
        }
    }

    // SplitMix64, including a valid zero seed. All choices and delays draw from this stream.
    private func pick(_ n: Int) -> Int {
        random &+= 0x9e3779b97f4a7c15
        var v = random
        v = (v ^ (v >> 30)) &* 0xbf58476d1ce4e5b9
        v = (v ^ (v >> 27)) &* 0x94d049bb133111eb
        return Int((v ^ (v >> 31)) % UInt64(n))
    }

    private func log(_ type: String, _ values: [String: Any]) {
        var row = values
        row["type"] = type; row["seed"] = String(seed)
        if row["step"] == nil { row["step"] = step }
        row["atMs"] = ms(CACurrentMediaTime())
        do {
            var data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
            data.append(10)
            let line = data
            io.async { [handle] in
                do { try handle.write(contentsOf: line); try handle.synchronize() }
                catch { NSLog("[switch-stress] write: %@", error.localizedDescription); exit(2) }
            }
        } catch { NSLog("[switch-stress] invalid %@ row: %@", type, error.localizedDescription); exit(2) }
    }
    private func ms(_ time: Double) -> Double { (time - origin) * 1000 }

    func work(_ label: String, start: Double, end: Double, main: Bool) {
        let steps = opened.filter { $0.start <= end && $0.start + 1 >= start }.map(\.step)
        guard !steps.isEmpty else { return }
        log("work", ["name": label, "pressSteps": steps, "startMs": ms(start), "durationMs": (end - start) * 1000, "main": main])
    }

    private func startClock() {
        clock = FilmLabModeProbe.frameClock { [weak self] now in
            guard let self else { return }
            ticks.append(now)
            if edgeUpdated {
                edgeUpdated = false
                let s = sample()
                if s.edge != nil, let outside = s.outside, lastEdgeOutside != outside {
                    lastEdgeOutside = outside
                    if outside && s.fit == true { transientOversize += 1 }
                    log("morphGeometry", s.fields.merging(["oversize": outside && s.fit == true]) { $1 })
                }
            }
            // Keep the first tick past the deadline and give an outstanding main-queue ping a turn to arrive.
            if let first = opened.first, now > first.start + 1.05 {
                // The first display tick after a long stall may precede the ping already queued on main.
                DispatchQueue.main.async { [self] in
                    while let first = self.opened.first, now > first.start + 1.05 { self.recordWindow() }
                }
            }
            let oldest = opened.first?.start ?? now
            ticks.removeAll { $0 < oldest }
            stalls.removeAll { $0.end < oldest }
        }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "filmlab.switch-stress.ping", qos: .userInitiated))
        let available = DispatchSemaphore(value: 1)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            guard available.wait(timeout: .now()) == .success else { return }
            let sent = CACurrentMediaTime()
            DispatchQueue.main.async { [weak self] in
                let end = CACurrentMediaTime()
                if end - sent > 0.034 { self?.stalls.append((sent, end)) }
                available.signal()
            }
        }
        heartbeat = timer; timer.resume()
    }

    private func recordWindow() {
        let w = opened.removeFirst(), end = w.start + 1
        let frames = ticks.filter { $0 >= w.start && $0 <= end }
        var last = w.start, maxGap = 0.0, gaps: [[Double]] = []
        for at in frames + [end] {
            let gap = (at - last) * 1000
            maxGap = max(maxGap, gap)
            if gap > 34 { gaps.append([ms(last), ms(at)]) }
            last = at
        }
        let blocked = stalls.filter { $0.start < end && $0.end > w.start }.map { [ms($0.start), ms($0.end)] }
        log("switch", ["step": w.step, "from": w.from, "to": w.to, "startMs": ms(w.start), "endMs": ms(end),
                       "windowMs": 1000, "frames": frames.count, "maxGapMs": maxGap, "gapsOver34": gaps.count,
                       "frameGapIntervalsMs": gaps, "mainQueueStallsMs": blocked])
    }

    private func press(_ destination: WorkspaceMode) {
        beginWindow(from: mode.rawValue, to: destination.rawValue)
        requested = destination
        lastEdgeOutside = nil
        FilmLabModeProbe.go(destination, model: model)
    }
    private func beginWindow(from: String, to: String) {
        switches += 1
        opened.append((step, from, to, CACurrentMediaTime()))
    }

    private func command(_ key: MacShortcut) -> Bool {
        guard let spec = key.bindings.first else { return false }
        let command = UIKeyCommand(input: spec.input, modifierFlags: spec.flags, action: NSSelectorFromString("spkShortcut:"))
        let registry = MacShortcutRegistry.shared
        guard registry.canPerform(command) else { return false }
        registry.perform(command)
        return true
    }

    // Use the edge section's own mutation (initialises the film turn, perforations and camera seed).
    private func edge(_ desired: Bool? = nil) -> Bool {
        guard let id = dev?.frameID, let s = model.openSession(id), let frame = s.frame, !s.exportHolds(),
              s.edit.appliesFilm, frame.pair == nil, s.pair == nil else { return false }
        let a = frame.originalSize.aspect
        let aspect = s.edit.geometry.quarterTurns % 2 == 0 ? a : 1 / max(a, 0.0001)
        let on = desired ?? !s.edit.filmEdge.active
        if s.edit.filmEdge.active != on {
            withAnimation(.easeOut(duration: 0.18)) {
                s.change { FilmLabEdgeSection.setFilmEdge(on, in: &$0, pictureAspect: aspect, body: model.settings.bodySeed) }
            }
        }
        return true
    }

    private func randomAction(interrupt: Bool) -> String {
        // A direct --frame can have no library row. Going back through the grid would then open a different photo.
        let canVisitLibrary = !keepPhoto || (pinnedRow != nil && displayedRows.contains { $0.id == pinnedRow })
        let modes = WorkspaceMode.shown.filter { $0 != (FilmLabModeRequest.shared.mode ?? mode) && ($0 != .library || canVisitLibrary) }
        if interrupt || pick(2) == 0 { return modes[pick(modes.count)].rawValue }
        var choices = ["column", "pro", "resize"]
        if mode == .library { choices.append("side") }
        else { choices += ["strip", "edge", "zoomIn", "zoomOut", "100%", "fit"] }
        return choices[pick(choices.count)]
    }

    private func act(_ action: String) -> Bool {
        let parts = action.components(separatedBy: "@")
        if let to = WorkspaceMode(rawValue: parts[0]) {
            guard WorkspaceMode.shown.contains(to), parts.count <= 2 else { return false }
            if keepPhoto && (mode == .library || to == .library) {
                guard let pinnedRow, displayedRows.contains(where: { $0.id == pinnedRow }) else { return false }
                if browser.selection != [pinnedRow] { browser.selection = [pinnedRow] }
                if browser.focus != pinnedRow { browser.focus = pinnedRow }
            }
            if parts.count == 2 {
                guard ["edge", "noedge"].contains(parts[1]), edge(parts[1] == "edge") else { return false }
            }
            press(to)
            return true
        }
        switch action {
        case "edge": return edge()
        case "column": return command(.column)
        case "strip": return command(.browser)
        case "side":
            guard mode == .library else { return false }
            FilmLabLibraryLayout.shared.previewShown.toggle()
        case "pro":
            let on = ProMode.shared.on
            beginWindow(from: on ? "pro" : "normal", to: on ? "normal" : "pro")
            if on && mode == .edit { requested = .develop; beginWindow(from: "edit", to: "develop") }
            FilmLabHome.shared.setPro(!on)
        case "resize":
            guard let scene, let baseline else { return false }
            var frame = baseline
            frame.size.width += CGFloat(pick(65) - 32); frame.size.height += CGFloat(pick(33) - 16)
            scene.requestGeometryUpdate(.Mac(systemFrame: frame))
        case "fit": return mode != .library && command(.fit)
        case "100%": return mode != .library && command(.actualSize)
        case "zoomIn": return mode != .library && command(.zoomIn)
        case "zoomOut": return mode != .library && command(.zoomOut)
        default: return false
        }
        return true
    }

    private struct Sample {
        var viewer: CGRect?
        var picture: CGRect?
        var base: CGRect?
        var edge: CGRect?
        var flight: CGRect?
        var zoom: CGFloat?
        var fit: Bool? { zoom.map { abs($0 - 1) < 0.01 } } // DevelopCanvas.zoomText
        var outside: Bool? {
            guard let viewer, let picture else { return nil }
            return !viewer.insetBy(dx: -1, dy: -1).contains(picture)
        }
        var ready = false
        var fields: [String: Any] = [:]
    }

    private func sample() -> Sample {
        let library = mode == .library
        let row = library ? browser.primary(model.macLibrary.actionRows) : nil
        let id = library ? row?.develop?.frameID : dev?.frameID
        let marks = FilmLabStressMark.Marker.mounted.allObjects.filter { $0.window?.isKeyWindow == true }
        func mark(_ kind: FilmLabStressMark.Kind) -> FilmLabStressMark.Marker? {
            marks.first { marker in
                guard marker.visible, let m = marker.sample, m.kind == kind else { return false }
                if library { return m.row == nil || m.row == row?.id }
                return id != nil && m.frame == id
            }
        }
        let viewer = mark(library ? .libraryViewer : .viewer)
        let picture = mark(library ? .libraryPicture : .picture)
        let mountedMasks = marks.filter { !library && $0.sample?.kind == .edge && $0.sample?.frame == id }
        let masks = mountedMasks.filter { $0.visible && ($0.sample?.details["opacity"] as? CGFloat ?? 0) > 0.01 }
        // Both reduced-motion endpoints share the veil. Their own crossfade weights determine which bitmaps count.
        let veil = mountedMasks.compactMap { $0.sample?.details["veil"] as? CGFloat }.max() ?? 0
        var painted = CGRect.null, raw = CGRect.null
        var measuredMasks = 0
        for mask in masks {
            guard let bitmap = marks.first(where: { $0.visible && $0.sample?.kind == .edgeBitmap && $0.sample?.frame == id
                                                    && $0.sample?.slot == mask.sample?.slot })?.windowPath else { continue }
            raw = raw.union(bitmap.boundingRect)
            if mask.sample?.mask != nil {
                guard let clip = mask.windowPath else { continue }
                let visible = bitmap.intersection(clip).boundingRect
                if !visible.isEmpty { painted = painted.union(visible) }
            } else { painted = painted.union(bitmap.boundingRect) }
            measuredMasks += 1
        }
        let flight = FilmLabMotionFlight.current
        var s = Sample()
        s.viewer = viewer?.rect
        s.base = picture?.rect
        s.edge = painted.isNull ? nil : painted
        s.flight = flight?.active == true ? flight?.surface?.stressPaintedRect : nil
        s.picture = s.edge
        if let picture, let base = s.base, (1 - veil) * FilmLabStressMark.opacity(of: picture.layer) > 0.01 {
            s.picture = s.picture?.union(base) ?? base
        }
        if let plate = s.flight {
            s.picture = flight?.hidesPicture == true ? plate : (s.picture?.union(plate) ?? plate)
        }
        let needsMorph = viewer?.sample?.details["edgeNeeded"] as? Bool == true
        if flight?.hidesPicture != true && (measuredMasks != masks.count || (needsMorph && mountedMasks.isEmpty)) { s.picture = nil }
        s.zoom = library ? (s.viewer != nil && s.base != nil ? 1 : nil) : viewer?.sample?.zoom
        if let ref = picture?.sample?.image { s.ready = ThumbnailStore.shared.cachedAny(ref) != nil }
        else { s.ready = library && picture != nil } // the file thumbnail mounts its marker when UIImage arrives
        let edit = id.flatMap { model.openSession($0)?.edit ?? model.library.frame($0)?.edit }
        var canvas = viewer?.sample?.details ?? [:]
        if !library, viewer != nil { canvas["edgeVeil"] = veil }
        s.fields = ["mode": mode.rawValue, "frame": nullable(id?.uuidString),
                    "file": nullable(id.flatMap { model.library.frame($0)?.fileName } ?? row?.fileName), "edge": nullable(edit?.filmEdge.active),
                    "pro": ProMode.shared.on, "leftFolded": !(dev?.columnShown ?? browser.sidebarShown),
                    "sideFolded": !FilmLabLibraryLayout.shared.previewShown, "stripFolded": !ShellFilmStrip.shown,
                    "zoom": nullable(s.zoom), "fit": nullable(s.fit), "viewerPt": rect(s.viewer),
                    "drawnPt": rect(s.picture), "basePt": rect(s.base), "morphPt": rect(s.edge), "flightPt": rect(s.flight),
                    "outsideViewer": nullable(s.outside), "canvas": canvas,
                    "rawMorphBitmapPt": rect(raw.isNull ? nil : raw), "morph": masks.compactMap { $0.sample?.details }, "flightPhase": flight.map { String(describing: $0.phase) } ?? "idle",
                    "flightMap": nullable(flight?.active == true ? flight?.surface?.capturedAsset?.map.m : nil),
                    "flightSnapshot": flight?.usesSnapshot == true, "columnSwitching": FilmLabModeMotion.switching,
                    "columnEntrance": FilmLabColumnEntrance.ownsPageVeil, "pendingMode": nullable(FilmLabModeRequest.shared.mode?.rawValue)]
        return s
    }
    private func nullable<T>(_ value: T?) -> Any { if let value { return value }; return NSNull() }
    private func rect(_ r: CGRect?) -> Any { nullable(r.map { [$0.minX, $0.minY, $0.width, $0.height] }) }

    private func settle() async {
        checkPhoto()
        let s = sample()
        let expectedHidden = mode == .library && (browser.selection.isEmpty || !FilmLabLibraryLayout.shared.previewShown || browser.fullGrid)
        let measured = s.outside != nil && s.fit != nil
        let wrongMode = requested.map { $0 != mode } ?? false
        if wrongMode { failures += 1 }
        if !measured && !expectedHidden { missing += 1 }
        if measured && mode != .library { verified += 1 }
        let oversized = measured && s.outside == true && s.fit == true
        if oversized { settledOversize += 1 }
        var row = s.fields
        row["stage"] = "settled"
        row["expectedMode"] = nullable(requested?.rawValue)
        row["modeMismatch"] = wrongMode
        row["oversize"] = measured ? oversized as Any : NSNull()
        row["geometry"] = measured ? "measured" : expectedHidden ? "no-library-viewer" : "missing"
        log("sample", row)
        guard s.fit == false || oversized else { return }
        if mode == .library {
            // The library preview always fits. Its minus command changes grid thumbnail size.
            await sleep(0.8)
            let after = sample()
            let failed = after.outside != false
            if failed { failures += 1 } else { recovered += 1 }
            var row = after.fields
            row["stage"] = "fitOnlyLibrary"; row["oversize"] = nullable(after.outside)
            row["result"] = failed ? "FAIL" : "recovered"
            log("sample", row)
            return
        }
        // The real menu registrations can be disabled or stale. A direct test-only assignment would hide that bug.
        let fitAccepted = command(.fit)
        await sleep(0.8)
        let afterFit = sample()
        var fitRow = afterFit.fields
        fitRow["stage"] = "afterFit"; fitRow["accepted"] = fitAccepted
        fitRow["oversize"] = nullable(afterFit.outside.map { $0 || afterFit.fit == false })
        fitRow["restored"] = fitAccepted && afterFit.fit == true && afterFit.outside == false
        log("sample", fitRow)
        let outAccepted = command(.zoomOut)
        await sleep(0.8)
        let after = sample()
        let failed = !fitAccepted || !outAccepted || after.fit != true || after.outside != false
        if failed { failures += 1 } else { recovered += 1 }
        var recovery = after.fields
        recovery["stage"] = "afterZoomOut"; recovery["accepted"] = outAccepted
        recovery["oversize"] = nullable(after.outside.map { $0 || after.fit == false })
        recovery["result"] = failed ? "FAIL" : "recovered"
        log("sample", recovery)
    }

    private func sleep(_ seconds: Double) async {
        if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
    }

    private func run() async {
        guard count > 0, interval.isFinite, interval >= 0.03 else { finish("invalid-count-or-interval") }
        log("start", ["actions": count, "script": script, "interval": interval,
                      "keepPhoto": keepPhoto, "fitGuard": !FilmLabEdgeMorph.noFitGuard, "units": "UIKit window points; monotonic ms since launch of probe"])
        startClock()
        let deadline = CACurrentMediaTime() + 60
        var firstSeen: Double?
        let direct = ProcessInfo.processInfo.arguments.contains("--develop")
        while true {
            // In an unselected library there is no viewer photograph yet. Choose the same default row as the bar.
            if !direct, mode == .library, !FilmLabHome.shared.shown, !FilmLabHome.shared.welcome,
               let row = MacLibraryGo.modePicture(model.macLibrary.actionRows) {
                if browser.selection.isEmpty {
                    browser.selection = [row.id]; browser.focus = row.id; browser.scrollTarget = row.id
                }
                if !FilmLabLibraryLayout.shared.previewShown { FilmLabLibraryLayout.shared.previewShown = true }
            }
            let s = sample()
            if s.ready && s.base != nil && s.viewer != nil && !FilmLabHome.shared.shown && !FilmLabHome.shared.welcome
                && (!direct || dev != nil) {
                // Require an actual display callback after the decoded picture and laid-out viewport were both observed.
                if let firstSeen, let tick = ticks.last, tick > firstSeen { break }
                if firstSeen == nil { firstSeen = CACurrentMediaTime() }
            } else { firstSeen = nil }
            if CACurrentMediaTime() >= deadline { finish("first-picture-timeout") }
            await sleep(0.04)
        }
        if direct, let wanted = Self.arg("--frame"), let id = dev?.frameID,
           model.library.frame(id)?.fileName.hasPrefix(wanted) != true { finish("requested-frame-not-open") }
        baseline = scene?.effectiveGeometry.systemFrame
        if keepPhoto {
            if mode == .library {
                guard let row = browser.primary(model.macLibrary.actionRows) else { finish("no-photo-to-pin") }
                pinnedRow = row.id
                pinnedFrame = row.develop?.frameID
            } else {
                guard let frame = dev?.frameID else { finish("no-photo-to-pin") }
                pinnedFrame = frame
                pinnedRow = displayedRows.first { $0.develop?.frameID == frame }?.id
            }
        }
        log("ready", sample().fields)
        var interrupt = false
        for index in 0..<count {
            step = index + 1
            checkPhoto()
            let action = script.isEmpty ? randomAction(interrupt: interrupt) : script[index % script.count]
            let start = CACurrentMediaTime()
            let applied = act(action)
            if !applied { skipped += 1 }
            log("action", ["action": action, "accepted": applied, "pressMs": ms(start)])
            let checkpoint = step.isMultiple(of: 4) || step == count
            interrupt = script.isEmpty && !checkpoint && WorkspaceMode(rawValue: action) != nil && pick(9) < 4
            var gap = script.isEmpty ? Double(interrupt ? 30 + pick(201) : 450 + pick(2051)) / 1000 : interval
            if checkpoint { gap = max(1.6, gap) }
            // Fixed script intervals are press-to-press. Also ensure a synchronous slow action cannot eat the
            // quiet time of a checkpoint or sneak the next press into an outstanding recovery.
            let quietFrom = CACurrentMediaTime()
            if gap >= 1.6 {
                await sleep(max(quietFrom + 1.6, start + gap) - CACurrentMediaTime())
                await settle()
            } else { await sleep(start + gap - CACurrentMediaTime()) }
        }
        while !opened.isEmpty {
            if let last = opened.last, CACurrentMediaTime() > last.start + 1.15 {
                while !opened.isEmpty { recordWindow() }
            } else { await sleep(0.05) }
        }
        finish(nil)
    }

    private func finish(_ reason: String?) -> Never {
        clock?.invalidate(); heartbeat?.cancel()
        let status = failures > 0 ? "FAIL" : reason != nil || missing > 0 || skipped > 0 || verified == 0 ? "INCOMPLETE" : "PASS"
        log("summary", ["result": status, "reason": nullable(reason), "actions": step, "switchWindows": switches,
                        "morphOversizeEpisodes": transientOversize, "settledOversize": settledOversize,
                        "successfulRecoveries": recovered, "recoveryOrModeFailures": failures, "missingSamples": missing, "skippedActions": skipped, "editingSamples": verified])
        io.sync {} // Every preceding line, including the summary, has been written and synced.
        exit(0)
    }
}
