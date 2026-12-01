//  FilmLabMotionFlightProbe.swift — opt-in diagnostics, kept out of the layout and rendering pipeline.
//
//  The driver presses the same mode request as the pill. The round trips may make
//  the ordinary session sidecars/previews, just as double-clicking the selected photograph would. Buffered results
//  reach disk after the flight; display callbacks never write a log or observable view state.

import Darwin
import SwiftUI
import UIKit
#if targetEnvironment(macCatalyst) && canImport(ScreenCaptureKit)
import ScreenCaptureKit
import CoreMedia
#endif

@MainActor enum FilmLabFlightOptions {
    static let off = CommandLine.arguments.contains("--filmlab-flight-off")
    static let calm = CommandLine.arguments.contains("--filmlab-reduce-motion")
    static let slow: Double = {
        let n = FilmLabCheckArgs.value("--filmlab-flight-slow").flatMap(Double.init) ?? 1
        return n.isFinite && n > 0 ? min(n, 100) : 1
    }()
    static let hold: Double? = {
        guard let n = FilmLabCheckArgs.value("--filmlab-flight-hold").flatMap(Double.init), n.isFinite else { return nil }
        return n.clamped(to: 0...1)
    }()
    static func animation(seconds: Double) -> Animation { .timingCurve(0.25, 0.6, 0.35, 1, duration: seconds) }
    /// Core Animation's timing curve at an elapsed fraction; used only once to freeze the other drawing layers.
    static func eased(_ t: Double) -> Double {
        func b(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * (1-s) * (1-s) * s * a + 3 * (1-s) * s * s * b + s*s*s }
        var low = 0.0, high = 1.0
        for _ in 0..<24 { let mid = (low + high) / 2; if b(mid, 0.25, 0.35) < t { low = mid } else { high = mid } }
        return b((low + high) / 2, 0.6, 1)
    }
}

@MainActor final class FilmLabMotionFlightProbe: NSObject {
    private static let wait = FilmLabCheckArgs.value("--filmlab-flight-probe").flatMap(Double.init)
    static var enabled: Bool { wait.map { $0.isFinite && $0 >= 0 } == true }
    private static var lastBegin: (time: Double, direction: String)?
    private static var driver: Task<Void, Never>?
    private static var meter: FilmLabMotionFlightProbe?
    private static var started = false
    private static var lastPress: Double?
    private static var opticalMarker: CALayer?
    private static var firstOpticalPress: Double?

    static func pressed() {
        guard enabled else { return }
        lastPress = CACurrentMediaTime()
        if opticalMarker != nil, firstOpticalPress == nil { firstOpticalPress = lastPress }
    }

    static func attachMarker(to layer: CALayer, at origin: CGPoint) {
        guard let marker = opticalMarker else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        marker.frame = CGRect(x: origin.x + 8, y: origin.y + 8, width: 16, height: 6)
        layer.addSublayer(marker)
        CATransaction.commit()
    }
    private static let logQueue = DispatchQueue(label: "FilmLab.flight-log", qos: .utility)
    private let cpu = MainCPU()
    private var link: CADisplayLink?
    private let began = CACurrentMediaTime()
    private var previous = CACurrentMediaTime()
    private var gaps: [Double] = []
    private var lines: [String] = []
    private var cpuStart: Double?
    private var readyTime: Double?
    private var maxLandingError: CGFloat = 0
    private var sourceRect = CGRect.zero
    private var destinationAtStart: CGRect?
    private var direction = "?"
    private var committedAt: CFTimeInterval?
    private var lastMeasuredDestination: CGRect?
    private var previousPicture: CGRect?
    private var presentationTicks: [(ms: Double, rect: CGRect, gap: Double, refresh: Double, missed: Int, jump: CGFloat)] = []
    private var largestJump: CGFloat = 0
    private var largestTimelyJump: CGFloat = 0
    private var missedTicks = 0
    private var refreshInterval: CFTimeInterval = 1.0 / 60

    static func startIfAsked(model: AppServices) {
        guard !started, let wait, wait.isFinite, wait >= 0 else { return }
        started = true
        driver = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            let rows = FilmLabRollFilterState.shared.visibleRows(model.macLibrary, library: model.library).rows
            let browser = MacLibraryBrowser.shared
            guard MacShellPath.develop(model.router.path) == nil,
                  let row = browser.primary(rows) ?? rows.first(where: { $0.develop != nil }) ?? rows.first else {
                write("probe skipped: start in a populated library\n"); return
            }
            @MainActor func press(_ mode: WorkspaceMode) {
                write("press=\(mode.rawValue)\n")
                FilmLabModeProbe.go(mode, model: model)
            }
            @MainActor func settled(_ mode: WorkspaceMode) async -> Bool {
                let start = CACurrentMediaTime()
                while CACurrentMediaTime() - start < max(10, 3 * FilmLabFlightOptions.slow) {
                    try? await Task.sleep(for: .milliseconds(50))
                    let actual: WorkspaceMode? = MacShellPath.develop(model.router.path) == nil ? .library : MacShellBar.shared.develop?.surface
                    if actual == mode, FilmLabMotionFlight.current?.active == false {
                        try? await Task.sleep(for: .milliseconds(200))
                        return true
                    }
                }
                write("FAIL settle-timeout expected=\(mode.rawValue)\n")
                return false
            }
            browser.selection = [row.id]; browser.focus = row.id; browser.scrollTarget = row.id
            try? await Task.sleep(for: .milliseconds(350))
            #if targetEnvironment(macCatalyst) && canImport(ScreenCaptureKit)
            if #available(macCatalyst 18.2, *) { await armScreenClock() }
            else { write("screen_first_motion_ms=NA reason=capture-api-unavailable\n") }
            #endif
            let modes = WorkspaceMode.shown.filter { $0 != .library }
            write("probe edition=\(ProMode.shared.on ? "pro" : "normal") row=\(row.fileName)\n")
            for round in 1...3 {
                for mode in modes {
                    write("round=\(round) pair=library-\(mode.rawValue)\n")
                    press(mode)
                    guard await settled(mode) else { return }
                    press(.library)
                    guard await settled(.library) else { return }
                }
            }

            // Time the reversal from the compositor preflight, even if catalog adoption or UI construction
            // delays the press. Record the actual dispatch offset for alignment with the plate samples.
            @MainActor func interrupt(_ from: WorkspaceMode, with next: WorkspaceMode) async -> Bool {
                let requested = CACurrentMediaTime()
                press(from)
                let direction = from == .library ? "out" : "in"
                while (lastBegin?.time ?? 0) < requested || lastBegin?.direction != direction {
                    if CACurrentMediaTime() - requested > 10 { write("FAIL missing preflight for interruption\n"); return false }
                    try? await Task.sleep(for: .milliseconds(5))
                }
                guard let start = lastBegin?.time else { return false }
                let delay = start + 0.150 - CACurrentMediaTime()
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                write(String(format: "interrupt direction=%@ actual_ms=%.2f\n", direction, 1000 * (CACurrentMediaTime() - start)))
                press(next)
                return await settled(next)
            }
            guard await interrupt(.develop, with: .library) else { return }
            press(.personalize)
            guard await settled(.personalize), await interrupt(.library, with: .export) else { return }
            press(.library)
            guard await settled(.library) else { return }
            // A mode with no chosen cell must still open the resolved frame through a page fade.
            browser.selectNone()
            try? await Task.sleep(for: .milliseconds(150))
            press(.develop)
            guard await settled(.develop) else { return }
            press(.library)
            guard await settled(.library) else { return }
            // With enough rows the focused cell can leave the viewport while the selection stays unchanged.
            if let far = rows.last, far.id != browser.focus {
                browser.scrollTarget = far.id
                try? await Task.sleep(for: .milliseconds(350))
                write("case=scroll-away\n")
                press(.personalize)
                guard await settled(.personalize) else { return }
                press(.library)
                guard await settled(.library) else { return }
            }
            if !ProMode.shared.on, FilmLabExportPurposeUI.shared.purpose.isSocial {
                write("case=export-mockup\n")
                let ui = FilmLabExportPurposeUI.shared, saved = ui.previewing
                ui.previewing = true
                defer { ui.previewing = saved }
                press(.export)
                guard await settled(.export) else { return }
                press(.library)
                guard await settled(.library) else { return }
            }
            write("probe finished rounds=3 round_trips=\(3 * modes.count) interruptions=2 no_selection=1\n"); driver = nil
        }
    }

    static func begin(_ direction: String, source: CGRect, destination: CGRect?, fade: String? = nil) {
        guard let wait, wait.isFinite, wait >= 0 else { return }
        interrupted()
        let p = FilmLabMotionFlightProbe(); meter = p; p.direction = direction
        lastBegin = (p.began, direction)
        p.sourceRect = source
        p.lines = ["\(ISO8601DateFormatter().string(from: Date())) \(direction) source=\(rect(source))"]
        p.lines.append(fade.map { "transition=fade reason=\($0)" } ?? "transition=flight")
        if let destination { p.destinationAtStart = destination; p.lines.append("destination.start=\(rect(destination))") }
        p.cpuStart = p.cpu.milliseconds()
        let l = CADisplayLink(target: p, selector: #selector(tick(_:)))
        p.refreshInterval = 1 / Double(max(1, FilmLabMotionFlight.current?.surface?.window?.screen.maximumFramesPerSecond ?? 60))
        p.previousPicture = source
        p.link = l; l.add(to: .main, forMode: .common)
    }
    static func committed() {
        guard let p = meter else { return }
        p.committedAt = CACurrentMediaTime()
        if let lastPress { p.lines.append(String(format: "press_to_commit_ms=%.3f", (p.committedAt! - lastPress) * 1000)) }
        p.lines.append(String(format: "preflight_commit_ms=%.3f flushed_before_navigation=true", (p.committedAt! - p.began) * 1000))
    }
    static func navigation() {
        guard let p = meter, let committed = p.committedAt else { return }
        p.lines.append(String(format: "navigation_after_commit_ms=%.3f", (CACurrentMediaTime() - committed) * 1000))
    }
    static func presentedDestination(at time: Double) {
        guard let p = meter else { return }
        p.lines.append(String(format: "live_display_tick_ms=%.3f plate_release_ms=%.3f",
                              (time - p.began) * 1000, (CACurrentMediaTime() - p.began) * 1000))
    }
    static func measuredDestination(_ rect: CGRect) {
        guard let p = meter, p.lastMeasuredDestination != rect else { return }
        p.lastMeasuredDestination = rect
        p.lines.append("destination.measured=\(self.rect(rect))")
    }
    static func retargetSkipped(_ rect: CGRect, expectedAspect: CGFloat) {
        meter?.lines.append(String(format: "retarget_skipped=aspect-mismatch rect=%@ expected_aspect=%.6f measured_aspect=%.6f ready=false",
                                  self.rect(rect), expectedAspect, rect.width / rect.height))
    }
    static func destination(_ rect: CGRect) {
        guard let p = meter else { return }
        if p.destinationAtStart == nil { p.destinationAtStart = rect; p.lines.append("destination.start=\(self.rect(rect))") }
    }
    static func baseline(_ reason: String) {
        guard wait != nil else { return }
        begin(reason.hasPrefix("out") ? "out" : "in", source: .zero, destination: nil, fade: reason)
        let recording = meter
        Task { @MainActor in
            do { try await Task.sleep(for: .seconds(0.6 * FilmLabFlightOptions.slow)) } catch { return }
            guard meter === recording else { return }
            recording?.finish(reason: reason); meter = nil
        }
    }
    static func settled(surface: FilmLabFlightSurface?, inLibrary: Bool, frame: LibraryFrame.ID?, hidden: Bool) {
        guard enabled else { return }
        let focus = MacLibraryBrowser.shared.focus
        let visible = FilmLabStressMark.Marker.mounted.allObjects.contains { marker in
            guard let window = marker.window, window === surface?.window,
                  let sample = marker.sample, sample.slot == -1,
                  inLibrary ? (sample.kind == .libraryPicture && sample.row == focus) : (sample.kind == .picture && sample.frame == frame),
                  let rect = marker.rect, rect.width > 1, rect.height > 1, window.bounds.intersects(rect) else { return false }
            var layer: CALayer? = marker.layer
            while let current = layer {
                let showing = current.presentation() ?? current
                if showing.isHidden || showing.opacity < 0.01 { return false }
                layer = current.superlayer
            }
            return true
        }
        let clear = surface?.overlaysGone == true
        let mockup = !inLibrary && MacShellBar.shared.develop?.surface == .export && FeatureFlags.simpleWindow
            && FilmLabExportPurposeUI.shared.previewing && FilmLabExportPurposeUI.shared.purpose.isSocial
        let name = inLibrary ? "cell" : mockup ? "canvas-under-mockup" : "canvas"
        write("settle_assert=\(clear && visible && !hidden ? "PASS" : "FAIL") surface=\(name) overlays_gone=\(clear) live_visible=\(visible && !hidden) mockup_photo_geometry_measured=false\n")
    }
    static func landed(_ overlay: CGRect, at destination: CGRect) {
        guard let p = meter else { return }
        p.maxLandingError = max(p.maxLandingError, edgeError(overlay, destination))
        p.lines.append(String(format: "landing_ms=%.2f presented=%@ target=%@", (CACurrentMediaTime() - p.began) * 1000,
                              rect(overlay), rect(destination)))
    }
    static func ready(after seconds: Double) { meter?.readyTime = seconds }
    static func handoff(overlay: CGRect, canvas: CGRect?, destination: CGRect?, reason: String) {
        guard let p = meter else { return }
        p.lines.append("handoff reason=\(reason) overlay.final=\(rect(overlay)) destination.handoff=\(destination.map(rect) ?? "none") canvas=\(canvas.map(rect) ?? "none")")
        let reference = p.direction == "in" ? canvas : destination
        if reason == "no-cell-anchor" || reason == "cell-offscreen" || reason == "cell-unmounted" {
            p.lines.append("outcome=fade reason=\(reason)")
        } else { p.lines.append("outcome=\(reference == nil ? "fade" : "flight")") }
        if let reference {
            let error = edgeError(overlay, reference)
            p.lines.append(String(format: "max_edge_error_pt=%.4f", max(error, p.maxLandingError)))
        } else { p.lines.append("max_edge_error_pt=NA") }
        p.finish(reason: reason); meter = nil
    }
    static func interrupted() {
        guard let p = meter else { return }
        p.finish(reason: "interrupted"); meter = nil
    }
    @objc private func tick(_ display: CADisplayLink) {
        let now = CACurrentMediaTime()
        let gap = now - previous
        gaps.append(gap * 1000); previous = now
        // Use the link's target interval (variable refresh), not elapsed callback time: a blocked callback must not
        // become one very long "frame" when estimating the missing samples.
        let interval = display.targetTimestamp - display.timestamp
        let nominal = interval > 0 && interval < 0.1 ? interval : refreshInterval
        refreshInterval = nominal
        let missed = max(0, Int((gap / nominal).rounded()) - 1)
        missedTicks += missed
        guard let flight = FilmLabMotionFlight.current, flight.active, let surface = flight.surface,
              surface.hasPlate else { return }
        let rect = surface.pictureRect
        let jump = previousPicture.map { hypot(rect.midX - $0.midX, rect.midY - $0.midY) } ?? 0
        previousPicture = rect
        largestJump = max(largestJump, jump)
        if missed == 0 { largestTimelyJump = max(largestTimelyJump, jump) }
        presentationTicks.append(((now - began) * 1000, rect, gap * 1000, nominal * 1000, missed, jump))
    }
    private func finish(reason: String) {
        link?.invalidate(); link = nil
        // Include a final unfinished interval: a blocked main thread must not disappear from the result.
        let tail = CACurrentMediaTime() - previous
        gaps.append(tail * 1000)
        missedTicks += max(0, Int((tail / refreshInterval).rounded(.down)))
        let cpuMS = cpuStart.flatMap { start in cpu.milliseconds().map { max(0, $0 - start) } }
        lines.append(String(format: "finish=%@ elapsed_ms=%.1f ready_ms=%@ longest_gap_ms=%.2f gaps_gt_33=%d main_cpu_ms=%@",
            reason, (CACurrentMediaTime() - began) * 1000, readyTime.map { String(format: "%.1f", $0 * 1000) } ?? "none",
            gaps.max() ?? 0, gaps.filter { $0 > 33 }.count, cpuMS.map { String(format: "%.2f", $0) } ?? "unavailable"))
        lines.append(String(format: "presentation_ticks=%d missed_ticks=%d missed_ticks_estimated=true largest_tick_jump_pt=%.3f largest_unmissed_tick_jump_pt=%.3f",
            presentationTicks.count, missedTicks, largestJump, largestTimelyJump))
        // Project the presented centre on the source-to-target line: the arc is perpendicular to it.
        let destination = lastMeasuredDestination ?? destinationAtStart
        func fraction(_ r: CGRect) -> String {
            guard let destination else { return "NA" }
            let dx = destination.midX - sourceRect.midX, dy = destination.midY - sourceRect.midY
            let squared = dx * dx + dy * dy
            if squared > 1 {
                return String(format: "%.5f", ((r.midX - sourceRect.midX) * dx + (r.midY - sourceRect.midY) * dy) / squared)
            }
            let width = destination.width - sourceRect.width
            return abs(width) > 1 ? String(format: "%.5f", (r.width - sourceRect.width) / width) : "NA"
        }
        // A jump across a late main-thread callback spans missed display samples; it is not evidence that CA froze.
        // Keep every delivered sample so a recording can be aligned with the compositor path and the missed ticks.
        lines += presentationTicks.map {
            String(format: "presentation_tick_ms=%.3f rect=%@ progress=%@ gap_ms=%.3f refresh_ms=%.3f missed=%d center_jump_pt=%.3f",
                   $0.ms, Self.rect($0.rect), fraction($0.rect), $0.gap, $0.refresh, $0.missed, $0.jump)
        }
        Self.write(lines.joined(separator: "\n") + "\n")
    }
    static func edgeError(_ a: CGRect, _ b: CGRect) -> CGFloat {
        [abs(a.minX-b.minX), abs(a.minY-b.minY), abs(a.maxX-b.maxX), abs(a.maxY-b.maxY)].max() ?? 0
    }
    private static func rect(_ r: CGRect) -> String { String(format: "[%.3f,%.3f,%.3f,%.3f]", r.minX, r.minY, r.width, r.height) }
    #if targetEnvironment(macCatalyst) && canImport(ScreenCaptureKit)
    /// Compare the moving plate's small two-colour mark with its position before the press.
    /// ScreenCaptureKit supplies WindowServer display timestamps even when the main actor is building the page.
    @available(macCatalyst 18.2, *)
    private static func armScreenClock() async {
        guard let flight = FilmLabMotionFlight.current, let surface = flight.surface, let window = surface.window,
              let origin = flight.probeCellRect?.origin,
              let number = MacDisplay.nsWindow(for: window)?.value(forKey: "windowNumber") as? NSNumber else {
            write("screen_first_motion_ms=NA reason=no-source-window\n"); return
        }
        do {
            let content = try await SCShareableContent.currentProcess
            guard let own = content.windows.first(where: { $0.windowID == number.uint32Value }) else {
                write("screen_first_motion_ms=NA reason=window-unavailable\n"); return
            }
            let config = SCStreamConfiguration()
            config.width = max(1, Int(own.frame.width)); config.height = max(1, Int(own.frame.height))
            config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(max(60, window.screen.maximumFramesPerSecond)))
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.showsCursor = false; config.ignoreShadowsSingleWindow = true
            let sampler = FilmLabFlightScreenSample()
            let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: own), configuration: config, delegate: nil)
            try stream.addStreamOutput(sampler, type: .screen, sampleHandlerQueue: sampler.queue)
            try await stream.startCapture()
            let mark = CALayer(), right = CALayer()
            mark.backgroundColor = UIColor.magenta.cgColor; right.backgroundColor = UIColor.green.cgColor
            right.frame = CGRect(x: 8, y: 0, width: 8, height: 6); mark.addSublayer(right)
            opticalMarker = mark; attachMarker(to: surface.layer, at: origin); CATransaction.flush()
            let deadline = CACurrentMediaTime() + 1.5
            while !sampler.hasReference, CACurrentMediaTime() < deadline { try? await Task.sleep(for: .milliseconds(15)) }
            let ready = sampler.hasReference
            if !ready {
                opticalMarker = nil; mark.removeFromSuperlayer(); try? await stream.stopCapture()
                write("screen_first_motion_ms=NA reason=reference-unseen\n"); return
            }
            lastPress = nil
            Task { @MainActor in
                let deadline = CACurrentMediaTime() + 3
                while sampler.movement == nil, CACurrentMediaTime() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
                let moved = sampler.movement
                mark.removeFromSuperlayer(); opticalMarker = nil
                try? await stream.stopCapture()
                if let moved, let press = firstOpticalPress, moved >= press {
                    write(String(format: "screen_first_motion_ms=%.3f display_host_s=%.6f source=windowserver threshold_px=1\n", (moved - press) * 1000, moved))
                } else { write("screen_first_motion_ms=NA reason=no-presented-displacement\n") }
            }
        } catch { write("screen_first_motion_ms=NA capture_error=\(error.localizedDescription)\n") }
    }
    #endif
    private static func write(_ text: String) {
        logQueue.async {
            let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs", isDirectory: true)
            let url = folder.appendingPathComponent("FilmLab-flight.txt")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let data = Data(text.utf8)
                if FileManager.default.fileExists(atPath: url.path) {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd(); try handle.write(contentsOf: data)
                } else { try data.write(to: url) }
            } catch { NSLog("[filmlab-flight] log write failed: %@", error.localizedDescription) }
        }
    }
    /// Same thread accounting as FilmLabModeProbe. RSS omits the Metal pool; no memory claim is made here.
    private final class MainCPU {
        private let thread = mach_thread_self()
        deinit { mach_port_deallocate(mach_task_self_, thread) }
        func milliseconds() -> Double? {
            var info = thread_basic_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            guard status == KERN_SUCCESS else { return nil }
            return (Double(info.user_time.seconds) + Double(info.system_time.seconds)) * 1000
                + (Double(info.user_time.microseconds) + Double(info.system_time.microseconds)) / 1000
        }
    }
}

#if targetEnvironment(macCatalyst) && canImport(ScreenCaptureKit)
@available(macCatalyst 18.2, *)
private final class FilmLabFlightScreenSample: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "FilmLab.flight-screen", qos: .userInitiated)
    private let lock = NSLock()
    private var reference: CGPoint?
    private var firstMove: Double?
    var hasReference: Bool { lock.withLock { reference != nil } }
    var movement: Double? { lock.withLock { firstMove } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, movement == nil, let pixels = sample.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]])?.first,
              let ticks = (info[.displayTime] as? NSNumber)?.uint64Value, ticks > 0 else { return }
        let old = lock.withLock { reference }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        guard width > 8, height > 0 else { return }
        // Start above the old mark so a one-pixel vertical move changes its first coloured row.
        let start = min(max(Int(old?.y ?? 0) - 16, 0), height - 1)
        for offset in 0..<height {
            let y = (start + offset) % height
            let row = data.advanced(by: y * stride)
            for x in 3..<(width - 4) {
                let p = row.advanced(by: 4 * x)
                guard p[2] > 205, p[0] > 205, p[1] < 55,
                      p[-10] > 205, p[-12] > 205, p[-11] < 55,
                      p[9] > 205, p[8] < 60, p[10] < 60, p[13] > 205 else { continue }
                let point = CGPoint(x: x, y: y)
                lock.withLock {
                    if let old {
                        if point != old { firstMove = CMClockMakeHostTimeFromSystemUnits(ticks).seconds }
                    } else { reference = point }
                }
                return
            }
        }
    }
}
#endif
