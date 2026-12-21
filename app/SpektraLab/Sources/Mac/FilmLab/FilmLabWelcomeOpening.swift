// FilmLabWelcomeOpening.swift — one immersive room for the greeting and the whole tour, including replay.
import SwiftUI
import UIKit
import Darwin

@MainActor @Observable
final class FilmLabOpening {
    static let shared = FilmLabOpening()
    enum Phase { case arriving, shown, leaving, done }
    static let slow: Double = {
        guard let n = FilmLabOpeningCheck.value("--filmlab-opening-slow").flatMap(Double.init), n.isFinite, n > 0 else { return 1 }
        return n
    }()
    // Snapshot launch eligibility once; explicit replays acquire their own fresh lease.
    static let launchRequested = !FilmLabOpeningCheck.contains("--filmlab-opening-off")
        && (WelcomeCheck.on || !UserDefaults.standard.bool(forKey: FilmLabHome.welcomedKey))
    private(set) var active = FilmLabOpening.launchRequested
    private(set) var phase: Phase = FilmLabOpening.launchRequested ? .arriving : .done
    private(set) var contentOpacity = 0.0
    private(set) var rootVisible = false
    private(set) var tourReady = false
    private(set) var shownAt: Date?
    @ObservationIgnored var normalSizePolicyAllowed = false
    var holdsMinimumSize: Bool { active && !normalSizePolicyAllowed }
    var elapsed: TimeInterval { shownAt.map { Date.now.timeIntervalSince($0) } ?? 0 }
    var calm: Bool { UIAccessibility.isReduceMotionEnabled || FilmLabOpeningCheck.contains("--filmlab-reduce-motion") }
    private(set) var replaying = false
    private(set) var runID = 0
    private(set) var greeting: FilmLabGreetingRun?
    @ObservationIgnored var captureBounds: CGRect?
    private(set) var preparedTour = false
    private(set) var normalSize: CGSize?
    private(set) var heldShellSize: CGSize?
    @ObservationIgnored private var measuredShellSize: CGSize?
    @ObservationIgnored private var lastShellResize = 0.0
    @ObservationIgnored private var lease: MacWindow.OpeningWindow?
    @ObservationIgnored private var arrivalTask: Task<Void, Never>?
    @ObservationIgnored private var autoLeaveTask: Task<Void, Never>?
    @ObservationIgnored private var quitTask: Task<Void, Never>?
    // Also restores an early alpha hold if the deadline arrives before a lease is acquired.
    @ObservationIgnored var restoreLaunchWindow: (() -> Void)?
    @ObservationIgnored var captureReplayFrame: (() -> CGRect?)?
    @ObservationIgnored private(set) var replayFrame: CGRect?
    @ObservationIgnored private var replayQueued = false
    @ObservationIgnored private let logEpoch = CACurrentMediaTime()
    @ObservationIgnored private var completions: [() -> Void] = []
    private init() {
        if active { FilmLabOpeningProbe.current?.start() }
        // The root creates this coordinator even on --filmlab-opening-off / already-welcomed launches.
        // Read once, before waiting for any window geometry or opening eligibility.
        if let seconds = FilmLabOpeningCheck.value("--filmlab-quit-after").flatMap(Double.init), seconds.isFinite, seconds >= 0 {
            let deadline = logEpoch + seconds
            log("quit timer armed; launch deadline=\(seconds)s (opening requested=\(active))")
            quitTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, deadline - CACurrentMediaTime()))) } catch { return }
                guard let self else { return }
                self.log("quit deadline; restoring synchronously before exit(0)")
                self.lease?.restoreNow(reason: "check quit deadline")
                self.restoreLaunchWindow?()
                FilmLabOpeningProbe.current?.write(reason: "quit deadline")
                exit(0)
            }
        }
    }

    /// Help and the home button both arrive through Home.welcome's false-to-true edge.
    /// The persistent bridge captures the current frame, rather than reusing the launch recovery key.
    func replay() {
        guard !active else {
            if phase == .leaving { replayQueued = true; log("replay queued until current lease ends") }
            return
        }
        replayQueued = false
        if FilmLabWhatsNew.shared.holdReplay() { log("replay waits for the release notes sheet to close"); return }
        replayFrame = captureReplayFrame?()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            replaying = true
            greeting = nil
            preparedTour = false; captureBounds = nil
            normalSize = nil; heldShellSize = nil
            normalSizePolicyAllowed = false
            rootVisible = false; contentOpacity = 0
            tourReady = false; shownAt = nil
            phase = .arriving
            runID += 1
            active = true
        }
        log("replay requested; run=\(runID); current window frame=\(String(describing: replayFrame)); page=0")
    }

    func noteShellSize(_ size: CGSize) {
        guard heldShellSize == nil, size.width > 0, size.height > 0 else { return }
        if let previous = measuredShellSize, previous != size { lastShellResize = CACurrentMediaTime() }
        measuredShellSize = size
    }

    // On cold launch the normal minimum can widen the window (1024 -> 1059 pt in the box
    // traces). Let Catalyst do that once, still decorated and invisible, before taking the
    // restore frame. Keep the original normal-window cap for the tour artwork.
    func prepareNormalMinimum(original: CGSize) {
        guard active, !replaying, !normalSizePolicyAllowed else { return }
        FilmLabOpeningProbe.current?.mark("entry-normal-minimum")
        normalSize = original
        normalSizePolicyAllowed = true
        MacWindow.applyMinimumSize()
    }

    func attach(_ lease: MacWindow.OpeningWindow) {
        guard active, self.lease == nil else { lease.restoreNow(reason: "unused lease"); return }
        self.lease = lease
        lease.failed = { [weak self] in self?.fallback() }
        normalSizePolicyAllowed = false
        let captured = lease.capturedNormalSize
        let cap = normalSize ?? captured
        normalSize = CGSize(width: min(cap.width, captured.width), height: min(cap.height, captured.height))
        FilmLabOpeningProbe.current?.normalSize = normalSize
        heldShellSize = measuredShellSize ?? lease.normalContentSize
        lease.show(prepare: { [weak self, weak lease] in
            guard let self, let lease else { return }
            if let name = FilmLabGreeting.name, self.replaying || FilmLabGreeting.shouldShow {
                let run = await FilmLabGreeting.prepareRun(name: name)
                guard self.active, self.lease === lease, self.phase != .leaving else { return }
                run.calm = self.calm
                self.greeting = run
                if !self.replaying { FilmLabGreeting.run = run }
            }
            self.preparedTour = true
            // ShellContent.resized reattaches LibraryScreen 400 ms after a real resize.
            // Allow that work to commit behind zero alpha if the normal minimum just grew.
            let remaining = self.lastShellResize + 0.4 - CACurrentMediaTime()
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }) { [weak self, weak lease] in
            guard let self, let lease, self.active, self.phase != .leaving else { return }
            FilmLabOpeningProbe.current?.mark("surface-ready")
            self.shownAt = .now
            self.log("surface clock started; reduceMotion=\(self.calm); backdrop arrival=\(1.6 * Self.slow)s")
            self.contentOpacity = 1
            lease.fadeBackdrop(to: 1, duration: 1.6 * Self.slow) { [weak self] in
                guard let self, self.phase == .arriving else { return }
                self.phase = .shown
            }
            if let greeting = self.greeting {
                greeting.calm = self.calm
                if !lease.greetingMonitor(skip: { [weak self] in self?.skipGreeting() }) {
                    self.log("greeting monitor unavailable; tap gesture still skips the greeting")
                }
                self.log("gift pen started; checked 0...7.6s schedule unchanged")
                greeting.start()
            } else {
                self.arrivalTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(0.5)) } catch { return }
                    guard let self, self.active, self.phase != .leaving else { return }
                    FilmLabOpeningProbe.current?.tourEntrance(duration: 0.3 * Self.slow)
                    self.log("ordinary tour entrance, after 0.5s")
                    withAnimation(.easeInOut(duration: 0.3 * Self.slow)) { self.tourReady = true }
                }
            }
            if let seconds = FilmLabOpeningCheck.value("--filmlab-opening-leave-after").flatMap(Double.init), seconds.isFinite, seconds >= 0 {
                self.autoLeaveTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    self?.leave()
                }
            }
        }
    }

    func greetingAdvanced() {
        guard let greeting, greeting.finished, !tourReady else { return }
        lease?.endGreetingMonitor()
        tourReady = true
        log("gift title handed over; greeting callback removed; focus monitor retained")
    }
    func skipGreeting() {
        greeting?.skip()
        greetingAdvanced()
    }

    func leave(completion: (() -> Void)? = nil) {
        if let completion { completions.append(completion) }
        guard active else {
            FilmLabHome.shared.finishWelcome()
            drainCompletions()
            return
        }
        guard phase != .leaving else { return }
        phase = .leaving
        log("leave start; content fade=\(0.3 * Self.slow)s")
        FilmLabOpeningProbe.current?.mark("exit-start")
        lease?.beginLeaveBackdrop()
        arrivalTask?.cancel(); autoLeaveTask?.cancel()
        lease?.endGreetingMonitor()
        guard let lease else { fallback(); return }
        lease.leave(hideTour: { [weak self] in
            guard let self else { return }
            var preparation = Transaction(animation: nil)
            preparation.disablesAnimations = true
            withTransaction(preparation) {
                self.contentOpacity = 0
                // Paint the real root underneath the native alpha hold, before the reveal clock.
                self.rootVisible = true
            }
        }, prepareHome: { [weak self] in
            self?.greeting?.skip()
            FilmLabHome.shared.openingWelcome(reveal: false)
        }, reveal: { [weak self] in
            guard let self, self.active, self.phase == .leaving else { return }
            self.log("root/home reveal; scale duration=\(0.5 * Self.slow)s, calm=\(self.calm)")
            FilmLabHome.shared.openingWelcome(reveal: true)
        }, completion: { [weak self] in self?.finish() })
    }

    func releaseShellSize() { heldShellSize = nil }

    func fallback() {
        FilmLabOpeningProbe.current?.ended("fallback")
        log("in-window fallback")
        arrivalTask?.cancel(); autoLeaveTask?.cancel()
        lease?.restoreNow(reason: "fallback to in-window tour")
        lease = nil
        let wasLeaving = phase == .leaving
        // MainWindowLayout still passes the greeting's staging flags; settle them before revealing it.
        greeting?.skip()
        heldShellSize = nil; active = false; phase = .done; rootVisible = true
        normalSizePolicyAllowed = true
        MacWindow.applyMinimumSize()
        MacWindow.hideTitle()
        MacWindow.holdActiveAppearance()
        if wasLeaving {
            if FilmLabHome.shared.welcome { FilmLabHome.shared.openingWelcome(reveal: false) }
            FilmLabHome.shared.openingWelcome(reveal: true)
        }
        drainCompletions()
    }

    func detach() {
        guard active else { return }
        lease?.restoreNow(reason: "surface detached")
        fallback()
    }
    private func finish() {
        lease?.restoreNow(reason: "opening done")
        FilmLabOpeningProbe.current?.ended("opening-done")
        log("opening done; deferred actions released")
        lease = nil
        heldShellSize = nil; active = false; phase = .done; rootVisible = true
        MacWindow.hideTitle()
        MacWindow.holdActiveAppearance()
        drainCompletions()
        if replayQueued {
            replayQueued = false
            if FilmLabHome.shared.welcome { replay() }
        }
    }
    // Native and SwiftUI steps share one monotonic epoch, including before first display.
    func log(_ message: String) {
        let time = String(format: "+%.3fs", CACurrentMediaTime() - logEpoch)
        FileHandle.standardError.write(Data("FilmLabOpening: \(time) \(message)\n".utf8))
    }
    private func drainCompletions() {
        let pending = completions; completions.removeAll()
        pending.forEach { $0() }
    }
}

/// The ordinary root is pre-mounted before the opening becomes visible. The only tour that can paint while the lease is held
/// is this surface's instance, so the title preference comes from its actual screen-sized layout.
struct FilmLabOpeningRoot: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var opening: FilmLabOpening { .shared }

    func body(content: Content) -> some View {
        ZStack {
            content
                .opacity(!opening.active || opening.rootVisible ? 1 : 0)
                .allowsHitTesting(!opening.active)
                .accessibilityHidden(opening.active)
            if opening.active && !opening.rootVisible {
                surface
                    .id(opening.runID)
                    .opacity(opening.contentOpacity)
                    .allowsHitTesting(opening.phase != .leaving)
                    .accessibilityHidden(opening.phase == .leaving)
                    .ignoresSafeArea()
            }
        }
        .background(FilmLabOpeningBridge(run: opening.runID))
        .onChange(of: reduceMotion, initial: true) { _, reduce in
            opening.greeting?.calm = reduce || opening.calm
        }
    }

    private var surface: some View {
        ZStack {
            // An invisible full-screen hit target owns the surface; the native backdrop ignores clicks.
            Color.clear.contentShape(Rectangle())
            if let run = opening.greeting {
                FilmLabWelcome(firstArtReady: run.finished, firstArtCalm: run.calm,
                               firstPageStaged: !run.finished,
                               firstTitleHidden: !run.finished && (!run.handingOff || (!run.calm && run.hasTitleAnchor)),
                               firstTitleOpacity: run.calm ? run.revealing : 1, immersive: true)
                    .opacity(run.handingOff ? 1 : 0)
                    .allowsHitTesting(run.finished)
                    .disabled(!run.finished)
                    .accessibilityHidden(!run.finished)
            } else if opening.preparedTour && (opening.tourReady || (WelcomeCheck.page ?? 0) == 0) {
                FilmLabWelcome(firstArtReady: opening.tourReady, firstArtCalm: opening.calm, immersive: true)
                    .opacity(opening.tourReady ? 1 : 0)
                    .allowsHitTesting(opening.tourReady)
                    .accessibilityHidden(!opening.tourReady)
            }
        }
        .overlayPreferenceValue(FilmLabGreetingTitleKey.self) { anchor in
            GeometryReader { proxy in
                let rect = anchor.map { proxy[$0] }.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
                if let run = opening.greeting, !run.finished {
                    FilmLabGreetingWelcome(run: run, titleFrame: rect)
                        .onChange(of: rect, initial: true) { _, rect in run.hasTitleAnchor = (rect?.width ?? 0) > 0 }
                }
            }
        }
        .environment(\.interfaceFactor, 1)
        .onChange(of: opening.greeting?.finished) { _, _ in opening.greetingAdvanced() }
    }
}

/// Retained even after the opening ends, so a late window attachment can still recover a saved frame.
private struct FilmLabOpeningBridge: UIViewRepresentable {
    let run: Int
    func makeUIView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateUIView(_ view: Probe, context: Context) { view.prepare(run: run); view.update() }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.teardown() }

    final class Probe: UIView {
        private var run = 0
        private var attempted = false
        private var launchPrepared = false
        private var updating = false
        private var sampledFrame: CGRect?
        private var sampledSize: CGSize?
        private var sampledWindow: ObjectIdentifier?
        private var sampleTime = 0.0
        private var stableSamples = 0
        private var loggedWait = false
        private weak var heldLease: MacWindow.OpeningWindow?
        private var earlyAlpha: MacWindow.OpeningWindow.EarlyAlphaHold?
        private var visible: NSObjectProtocol?
        private var retry: Task<Void, Never>?
        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear; isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window {
                if visible == nil {
                    visible = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification,
                                                                     object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.update() }
                    }
                }
                update()
            } else if attempted { teardown() }
        }
        override func layoutSubviews() {
            guard heldLease?.waitingForLayoutCommit == true else {
                super.layoutSubviews()
                update()
                return
            }
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    self?.heldLease?.normalLayoutCommitted(source: "probe layoutSubviews transaction committed")
                }
            }
            super.layoutSubviews()
            update()
            CATransaction.commit()
        }
        func prepare(run: Int) {
            guard self.run != run else { return }
            self.run = run
            retry?.cancel(); retry = nil
            heldLease = nil
            earlyAlpha = nil
            attempted = false
            // A replay takes the healthy window as it is now; launch recovery must not replace it.
            launchPrepared = true
            sampledFrame = nil; sampledSize = nil; sampledWindow = nil
            stableSamples = 0; sampleTime = 0; loggedWait = false
        }

        func update() {
            guard !attempted, !updating, let window else { return }
            updating = true
            defer { updating = false }
            let opening = FilmLabOpening.shared
            opening.captureReplayFrame = { [weak self] in
                guard let window = self?.window,
                      let native = MacWindow.OpeningWindow.nativeWindow(for: window) else { return nil }
                return MacWindow.OpeningWindow.nativeFrame(native)
            }
            opening.restoreLaunchWindow = { [weak self] in
                self?.earlyAlpha?.restore(reason: "check quit deadline before acquisition")
                self?.heldLease?.restoreNow(reason: "check quit deadline")
            }
            if opening.active {
                // Hide as soon as NSApp knows this window, before waiting for ordering, sizing or
                // recovery. Only alpha is captured early; never persist this early frame.
                if earlyAlpha == nil { earlyAlpha = MacWindow.OpeningWindow.EarlyAlphaHold(window: window) }
                earlyAlpha?.keepHidden()
            } else {
                earlyAlpha?.restore(reason: "opening cancelled before acquisition")
                earlyAlpha = nil
            }
            startPolling()
            guard let native = MacWindow.OpeningWindow.nativeWindow(for: window),
                  let frame = MacWindow.OpeningWindow.nativeFrame(native) else {
                if !loggedWait {
                    loggedWait = true
                    opening.log("waiting for ordered/sized native window before capture or launch repair")
                }
                return
            }
            // UIKit visibility alone was too early. Require the *same native* frame and scene size
            // across display turns, then repair before doing the scale-agreement check for capture.
            let now = CACurrentMediaTime()
            guard now - sampleTime >= 1.0 / 60 else { return }
            sampleTime = now
            if sampledWindow == ObjectIdentifier(native), sampledFrame == frame, sampledSize == window.bounds.size {
                stableSamples += 1
            } else {
                sampledWindow = ObjectIdentifier(native)
                sampledFrame = frame
                sampledSize = window.bounds.size
                stableSamples = 0
            }
            guard stableSamples >= 2 else { return }
            if !launchPrepared {
                let prepared = MacWindow.OpeningWindow.recoverIfNeeded(window: window)
                earlyAlpha?.keepHidden() // A heal/resize must not release the opening's alpha hold.
                guard prepared else { return }
                if earlyAlpha != nil, let repaired = MacWindow.OpeningWindow.nativeFrame(native),
                   MacWindow.OpeningWindow.normalFrameFitsScreens(native) {
                    opening.prepareNormalMinimum(original: repaired.size)
                }
                launchPrepared = true
                stableSamples = 0
                sampledFrame = nil // Wait again after a recovery/heal may have resized the scene.
                return
            }
            guard MacWindow.OpeningWindow.normalFrameFitsScreens(native) else {
                launchPrepared = false
                stableSamples = 0
                return
            }
            if !opening.active {
                attempted = true // Healthy windows are left untouched; this is launch-only healing.
                retry?.cancel(); retry = nil
                return
            }
            guard MacWindow.OpeningWindow.frameMatchesScene(native, window: window) else {
                if !loggedWait {
                    loggedWait = true
                    opening.log("waiting for native frame / UIKit scene scale agreement; native=\(frame), scene=\(window.bounds.size), scale=\(MacMetric.scale)")
                }
                return
            }
            // Only alpha changed early. Capture the normal state now; the lease then lifts and
            // settles scene size policy before restyling. Observable changes wait for the next turn.
            attempted = true
            retry?.cancel(); retry = nil
            let lease = MacWindow.OpeningWindow(window: window, probe: self, alphaHold: earlyAlpha,
                                                replayFrame: opening.replaying ? opening.replayFrame : nil)
            if lease != nil { earlyAlpha?.transfer() }
            else { earlyAlpha?.restore(reason: "surface acquisition failed") }
            earlyAlpha = nil
            heldLease = lease
            DispatchQueue.main.async {
                if let lease { opening.attach(lease) }
                else { opening.fallback() }
            }
        }

        private func startPolling() {
            guard retry == nil else { return }
            retry = Task { @MainActor [weak self] in
                let deadline = CACurrentMediaTime() + 2
                while CACurrentMediaTime() < deadline {
                    do { try await Task.sleep(for: .seconds(1.0 / 60)) } catch { return }
                    guard let self, !self.attempted, self.window != nil else { return }
                    self.update()
                }
                guard let self, !self.attempted else { return }
                self.retry = nil
                if FilmLabOpening.shared.active {
                    FilmLabOpening.shared.log("native normal geometry not settled after 2s; in-window fallback; launch repair remains available")
                    self.earlyAlpha?.restore(reason: "normal geometry timeout")
                    self.earlyAlpha = nil
                    FilmLabOpening.shared.fallback()
                }
            }
        }

        func teardown() {
            earlyAlpha?.restore(reason: "probe teardown")
            earlyAlpha = nil
            heldLease?.restoreNow(reason: "bridge teardown")
            heldLease = nil
            retry?.cancel(); retry = nil
            if let visible { NotificationCenter.default.removeObserver(visible) }; visible = nil
            DispatchQueue.main.async { FilmLabOpening.shared.detach() }
        }
    }
}


/// Values are AppKit/screen points (not Catalyst scene points and not backing pixels).
@MainActor enum FilmLabOpeningLayout {
    static let fakeScreen: CGSize? = {
        guard let value = FilmLabOpeningCheck.value("--filmlab-opening-fake-screen") else { return nil }
        let parts = value.lowercased().split(separator: "x")
        guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]),
              w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }()
    struct Metrics {
        let scale: CGFloat
        let frame: CGRect
    }
    static let reportRequested = FilmLabOpeningCheck.contains("--filmlab-opening-layout-report")
    static let box = FilmLabOpeningCheck.contains("--filmlab-opening-box")
    static let cardWidth: CGFloat = 640
    /// The owner chose the card at about 34 % of the screen's width (1.6x of the 640 pt card on a
    /// 3008 pt screen). Small screens keep the old 1.15x ceiling; the room limits still win.
    static func scaleCeiling(screenWidth: CGFloat) -> CGFloat {
        max(1.15, min(1.6, 0.34 * screenWidth / cardWidth))
    }
    static let dotsInset: CGFloat = 14
    static let buttonsInset: CGFloat = 10

    /// `tall` is the storage page: its list must show whole, so only the main window limits its height.
    static func limits(real: CGSize, normal: CGSize?, screen: CGSize, report: Bool, tall: Bool = false) -> CGSize {
        let normal = normal ?? real
        var width = min(screen.width * 0.45, normal.width)
        var height = tall ? normal.height : min(screen.height * 0.40, normal.height)
        if !report && box {
            width = min(width, max(1, real.width - 64))
            height = min(height, max(1, real.height - 64))
        }
        return CGSize(width: width, height: height)
    }

    static func metrics(real: CGSize, natural: CGSize, normal: CGSize?, screenOverride: CGSize? = nil,
                        report: Bool = false, tall: Bool = false) -> Metrics {
        let screen = screenOverride ?? fakeScreen ?? real
        let size = natural.width > 0 && natural.height > 0 ? natural : CGSize(width: cardWidth, height: 360)
        let room = limits(real: real, normal: normal, screen: screen, report: report, tall: tall)
        let scale = min(scaleCeiling(screenWidth: screen.width), room.width / size.width, room.height / size.height)
        return Metrics(scale: scale, frame: CGRect(x: (screen.width - size.width * scale) / 2,
                                                    y: (screen.height - size.height * scale) / 2,
                                                    width: size.width * scale, height: size.height * scale))
    }
    static func report(real: CGSize, natural: CGSize, skip: CGSize, page: Int, storageBody: CGFloat?, controls: CGFloat) {
        guard real.width > 0, real.height > 0 else { return }
        let layout = metrics(real: real, natural: natural, normal: FilmLabOpening.shared.normalSize, tall: storageBody != nil)
        let actual = CGRect(x: (real.width - natural.width * layout.scale) / 2,
                            y: (real.height - natural.height * layout.scale) / 2,
                            width: natural.width * layout.scale, height: natural.height * layout.scale)
        let skipFrame = CGRect(x: real.width - CGFloat(44) - skip.width,
                               y: CGFloat(44), width: skip.width, height: skip.height)
        FilmLabOpening.shared.captureBounds = actual.union(skipFrame)
        guard reportRequested else { return }
        let screen = fakeScreen ?? real
        log(label: "layout page=\(page) real=\(real) fake=\(String(describing: fakeScreen)) layoutScreen=\(screen)",
            natural: natural, layout: layout, actual: actual, skip: skipFrame)
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 1736, height: 1117), CGSize(width: 2560, height: 1440)] {
            var fitted = natural
            if let storageBody {
                fitted.height = controls + storageBody
            }
            let sample = metrics(real: size, natural: fitted, normal: FilmLabOpening.shared.normalSize, screenOverride: size, report: true, tall: storageBody != nil)
            log(label: "layout-report page=\(page) screen=\(size)", natural: fitted, layout: sample,
                actual: sample.frame, skip: CGRect(x: size.width - CGFloat(44) - skip.width,
                                                   y: CGFloat(44), width: skip.width, height: skip.height))
        }
    }
    private static func log(label: String, natural: CGSize, layout: Metrics, actual: CGRect, skip: CGRect) {
        FilmLabOpening.shared.log("\(label); units=AppKit pt/top-left relative to surface; natural=\(natural); scale=\(layout.scale); layoutGroup=\(layout.frame); groupOnSurface=\(actual); widthFraction=\(layout.frame.width / (layout.frame.maxX + layout.frame.minX)); heightFraction=\(layout.frame.height / (layout.frame.maxY + layout.frame.minY)); title=\(28 * layout.scale)pt; body14=\(14 * layout.scale)pt; controls13=\(13 * layout.scale)pt; normal=\(String(describing: FilmLabOpening.shared.normalSize)); text-to-dots=\(dotsInset * layout.scale)pt; dots-to-buttons=\(buttonsInset * layout.scale)pt; skip=\(skip); skipFont=15pt")
    }
}
