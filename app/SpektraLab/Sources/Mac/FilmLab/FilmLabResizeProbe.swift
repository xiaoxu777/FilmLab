//  FilmLabResizeProbe.swift — a check's launch only: the window resized by the app itself, and how smoothly it went.
//
//  The owner, 2026-11-24: "改变窗口大小好卡啊". A drag on the window's edge cannot be driven from outside here, so
//  `--filmlab-resize-probe SECONDS` waits SECONDS (the page settles, a develop finishes), then for four seconds asks
//  the window for a new width at every display frame — narrower and back, as a hand drags it — and writes what
//  happened to `~/Library/Logs/FilmLab-resize.txt`: how many sizes the window took, and the gaps between display
//  frames (a long gap is the main thread busy re-laying out the page). Nothing is changed in the library or settings.

import UIKit
import notify

/// A check copy's A/B switch for the window work of 2026-12-20 (`--filmlab-perf-off active,exportstage`): each named
/// change goes back to what it was, so one binary measures before and after in interleaved launches (trap 17). A shipped
/// build (no `.check.` in its bundle identifier) never reads it.
@MainActor
enum FilmLabPerfSwitch {
    static let offNames: Set<String> = {
        guard FilmLabCheckCopy.isOne, let list = FilmLabCheckArgs.value("--filmlab-perf-off") else { return [] }
        return Set(list.split(separator: ",").map(String.init))
    }()
    static func off(_ name: String) -> Bool { offNames.contains(name) }
}

@MainActor
final class FilmLabResizeProbe: NSObject {
    private static var running: FilmLabResizeProbe?

    static func startIfAsked() {
        listenOnce()
        guard running == nil, let wait = FilmLabCheckArgs.value("--filmlab-resize-probe").flatMap(Double.init) else { return }
        let probe = FilmLabResizeProbe()
        running = probe
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { probe.start() }
    }

    /// FilmLab (2026-12-20, the owner on an M1 Max: "我拖动窗口有卡顿的感觉"): a check copy also runs a sweep whenever
    /// the Darwin notification `com.filmlab.check.window-probe.resize` or `…move` is posted (`notifyutil -p`), so one
    /// launch can be measured again and again on whichever page is in front, before and after, interleaved (trap 17).
    /// `move` slides the window 300 pt right and back without changing its size, as a drag on the title bar moves it.
    private static var listening = false
    private static func listenOnce() {
        guard !listening, FilmLabCheckCopy.isOne else { return }
        listening = true
        // `--filmlab-window-park`: the window put almost wholly past the screen's bottom-right corner (24 pt of it
        // left on the screen, so it keeps its display and its display link), for scripted runs that measure the main
        // thread's work without taking the owner's screen. Layout is by size, so a parked window lays out as a shown one.
        if CommandLine.arguments.contains("--filmlab-window-park") {
            // From the first moment a window is there (2026-12-22): parked a second in, a background copy's window stood
            // at its own place on the owner's screen for that second of every run.
            for delay in [0.02, 0.1, 0.25, 0.5, 1.0, 3.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { park() } }
        }
        for kind in ["resize", "move", "watch", "appear"] {
            let name = "com.filmlab.check.window-probe." + kind
            var token: Int32 = 0
            notify_register_dispatch(name, &token, DispatchQueue.main) { _ in
                MainActor.assumeIsolated {
                    guard running == nil else { return }
                    let probe = FilmLabResizeProbe()
                    probe.moves = kind == "move"
                    probe.watches = kind == "watch" || kind == "appear"
                    probe.flipsAppearance = kind == "appear"
                    running = probe
                    probe.start()
                }
            }
        }
    }
    private var moves = false

    private static func park() {
        guard let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
              let windows = app.value(forKey: "windows") as? [NSObject],
              let screen = (NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "mainScreen") as? NSObject,
              let area = (screen.value(forKey: "frame") as? NSValue)?.cgRectValue else { return }
        let sel = NSSelectorFromString("setFrame:display:")
        typealias Fn = @convention(c) (NSObject, Selector, CGRect, Bool) -> Void
        for window in windows where (window.value(forKey: "isVisible") as? Bool) == true {
            guard var frame = (window.value(forKey: "frame") as? NSValue)?.cgRectValue, frame.height > 200 else { continue }
            frame.origin = CGPoint(x: area.maxX - 24, y: area.minY - frame.height + 24)
            unsafeBitCast(window.method(for: sel), to: Fn.self)(window, sel, frame, true)
        }
    }
    /// `watch`: nothing is moved; the display frames are only counted for eight seconds, while a hand (or a scripted
    /// mouse) drags the window's title bar or edge.
    private var watches = false
    /// `appear`: as `watch`, while the window's active appearance is turned inactive and back once a second — what the
    /// window's traits do when the app loses and regains the front (a click on its title bar from another app), without
    /// taking the front from whoever has it.
    private var flipsAppearance = false
    private var flips = 0
    /// What the traits said once the first flip (inactive) had landed: the scene's, the window's, its root's.
    private var seen = ""

    private var link: CADisplayLink?
    private var scene: UIWindowScene?
    private var origin = CGRect.zero
    private var t0: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var gaps: [Double] = []
    /// The link's own frame period, as it last said (8.3 ms at 120 Hz).
    private var interval: CFTimeInterval = 1.0 / 60
    private var sizes: Set<Int> = []
    private let duration: CFTimeInterval = 4

    private func start() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        self.scene = scene
        origin = scene.effectiveGeometry.systemFrame
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // The display's own rate (120 Hz on a ProMotion panel), not a default a link may settle at.
        let top = Float(UIScreen.main.maximumFramesPerSecond)
        l.preferredFrameRateRange = CAFrameRateRange(minimum: top / 2, maximum: top, preferred: top)
        l.add(to: .main, forMode: .common)
        link = l
        t0 = CACurrentMediaTime()
        last = t0
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        interval = l.targetTimestamp - l.timestamp
        gaps.append((now - last) * 1000)
        last = now
        guard let scene else { return }
        sizes.insert(Int(scene.windows.first?.bounds.width ?? 0)); nsSizes.insert(Int((nsWindow?.value(forKey: "frame") as? NSValue)?.cgRectValue.width ?? -1))
        let t = now - t0
        if watches {
            // The scene's traits, where the system's own change comes from (the window under it may hold its own).
            if flipsAppearance, Int(t) >= flips {
                flips += 1
                scene.traitOverrides.activeAppearance = flips % 2 == 1 ? .inactive : .active
            }
            if flipsAppearance, flips == 1, seen.isEmpty, t > 0.2, let window = scene.windows.first {
                seen = "scene \(scene.traitCollection.activeAppearance.rawValue) window \(window.traitCollection.activeAppearance.rawValue) root \(window.rootViewController.map { "\(type(of: $0)) \($0.traitCollection.activeAppearance.rawValue)" } ?? "nil")"
            }
            if t >= 2 * duration {
                l.invalidate(); link = nil
                if flipsAppearance { scene.traitOverrides.remove(UITraitActiveAppearance.self) }
                write()
            }
            return
        }
        if t >= duration {
            l.invalidate(); link = nil
            setFrame(origin)
            write()
            return
        }
        // Out by 360 pt and back in (the window opens at its smallest), twice, as a hand drags the edge.
        let phase = (t / duration) * 2
        let swing = 1 - abs((phase.truncatingRemainder(dividingBy: 1)) * 2 - 1)
        var frame = origin
        if moves {
            frame.origin.x = origin.minX + 300 * swing
            setFrame(frame)
            return
        }
        frame.size.width = origin.width + 360 * swing
        frame.size.height = origin.height + (CommandLine.arguments.contains("--filmlab-resize-wide") ? 0 : 160) * swing
        setFrame(frame)
    }

    /// The AppKit window's frame set, as a drag on its edge sets it (`requestGeometryUpdate` is coalesced away when
    /// asked at every display frame). Reached through the runtime, as the app reaches AppKit elsewhere.
    private var nsWindow: NSObject?
    private func setFrame(_ r: CGRect) {
        if nsWindow == nil,
           let app = (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject,
           let windows = app.value(forKey: "windows") as? [NSObject] {
            nsWindow = windows.first { ($0.value(forKey: "isVisible") as? Bool) == true && ($0.value(forKey: "isMainWindow") as? Bool) == true }
                ?? windows.first { ($0.value(forKey: "isVisible") as? Bool) == true }
            if let w = nsWindow, let f = (w.value(forKey: "frame") as? NSValue)?.cgRectValue { originNS = f }
        }
        guard let w = nsWindow, let base = originNS else { return }
        let sel = NSSelectorFromString("setFrame:display:")
        typealias Fn = @convention(c) (NSObject, Selector, CGRect, Bool) -> Void
        let fn = unsafeBitCast(w.method(for: sel), to: Fn.self)
        // AppKit's frame is bottom-left based: keep the top edge where it was.
        let f = CGRect(x: base.minX + (r.minX - origin.minX), y: base.maxY - r.height, width: r.width, height: r.height)
        fn(w, sel, f, true)
    }
    private var originNS: CGRect?
    private var nsSizes: Set<Int> = []

    private func write() {
        let sorted = gaps.dropFirst().sorted()
        let mean = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
        let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let over50 = sorted.filter { $0 > 50 }.count
        // A gap of n of the link's frame periods (rounded) is n - 1 frames missed.
        let period = max(interval, 1.0 / 240) * 1000
        let fps = 1000 / period
        let missed = sorted.reduce(0) { $0 + max(0, Int(($1 / period).rounded()) - 1) }
        let line = String(format: "%@  %@  frames %d  sizes %d  mean %.1f ms  p95 %.1f ms  max %.1f ms  >50ms %d  missed %d of %.0f  args %@  win %@\n",
                          ISO8601DateFormatter().string(from: Date()), flipsAppearance ? "appear" : watches ? "watch" : moves ? "move" : "resize", sorted.count, sizes.count, mean, p95,
                          sorted.last ?? 0, over50, missed, (watches ? 2 : 1) * duration * fps, CommandLine.arguments.dropFirst().joined(separator: " "), "\(seen.isEmpty ? "" : "traits[\(seen)] ")ns \(nsSizes.count) \(nsWindow.map { String(describing: type(of: $0)) } ?? "nil") \(originNS.map { "\($0)" } ?? "-") now \((nsWindow?.value(forKey: "frame") as? NSValue)?.cgRectValue ?? .zero)")
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/FilmLab-resize.txt")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        Self.running = nil
    }
}
