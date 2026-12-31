//  StockCompareWindow.swift — 胶片对比's own window.
//
//  The owner, 2026-12-26, having tried the comparison laid over the develop page's picture: "对比界面单独开窗口吧，不然信息太多
//  了". So the comparison (`StockCompareStage`) is a window of its own — a second scene of the app
//  (`SpektraLabApp`: `WindowGroup(id: StockCompareWindow.sceneID)`) — and the develop page keeps its picture.
//
//  - **One window.** 对比 opens it; pressed while it is open, it brings that one forward (`show`). A window nobody
//    asked for in this run — one the system brings back by itself at a relaunch — has nothing to compare and is closed
//    before it is seen (`adopt`, `discardKept`): a relaunch never leaves an empty window.
//  - **It follows the develop page's photograph** (`StockCompare.host`). Another photograph: the window stays, its
//    films are none (the owner: "每次新照片应该默认重新选择"), and it says how to choose them or offers the saved sets.
//    The develop page left (the Library, the home page), or the main window closed: it closes.
//  - **Use This** puts the film on the photograph and closes the window, so the main window is the one in front.
//  - **⌘W and the red button close it as any window's; Esc and Done close it too** (`close`).
//  - **A short way in and out** (the owner: "进入对比界面和退出对比界面都应该有一点小动画"): the window and its page fade in
//    together while the page settles from a little small (0.22 s, the curve the app's pages come back with); out, the
//    same the other way and quicker (0.16 s). With Reduce Motion only the fade, shorter. The system's own close (⌘W,
//    the red button) is the system's.
//  - **It remembers where it was and how large** (`frameKey`), and comes back there when that is still on a screen.
//  - **Its keys are its own** while it is in front, and the main window's are not pressed from it
//    (`MacShortcutRegistry.side`).
//  - **A check copy's is put past the screen's corner** with its main window (`--filmlab-window-park`), invisible until
//    it is there, and never brought forward.
//
//  AppKit's window is reached through the Objective-C runtime, as everywhere in the app (`MacWindow`).

import SwiftUI
import UIKit

@MainActor
@Observable
final class StockCompareWindow {
    static let shared = StockCompareWindow()
    /// The scene's id (`SpektraLabApp`).
    static let sceneID = "filmlab.stock-compare"
    /// The window's frame as AppKit has it, kept across launches.
    static let frameKey = "filmlab.stockCompare.windowFrame"
    /// The sessions of the windows this app opened, so a relaunch can let go of one the system kept.
    static let sessionsKey = "filmlab.stockCompare.sessions"
    /// In the scene's points: two tiles side by side still large enough to tell two films apart.
    static let minimumSize = CGSize(width: 820, height: 560)

    /// The page is in (drawn whole); false on its way in and out.
    private(set) var shown = false
    /// The window is the one the keys go to.
    private(set) var isKey = false

    @ObservationIgnored private(set) weak var window: UIWindow?
    /// The window's scene's session: what `close` lets go of, and how its going is known.
    @ObservationIgnored private var session: UISceneSession?
    @ObservationIgnored private weak var native: NSObject?
    /// 对比 asked for the window and it is not here yet.
    @ObservationIgnored private var asking = false
    /// AppKit's windows as 对比 was pressed: the one that comes after is the comparison's.
    @ObservationIgnored private var known: Set<ObjectIdentifier> = []
    @ObservationIgnored private var leaving = false
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var fade: Fade?
    @ObservationIgnored private var saving: DispatchWorkItem?
    @ObservationIgnored private let defaults: UserDefaults = .standard

    static let wayIn = Animation.timingCurve(0.2, 0.85, 0.25, 1, duration: 0.22)
    static let wayOut = Animation.easeIn(duration: 0.16)

    /// Whether `scene` is the comparison's: the main window's rules (its least size, its panels) are not its.
    func owns(_ scene: UIScene) -> Bool { session != nil && scene.session === session }

    /// The main window's scene: never the comparison's (the scenes are a set, in no order).
    static var mainScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { !shared.owns($0) } ?? scenes.first
    }

    // MARK: in

    /// The window, in front: the one that is open, else a new one (`open` asks SwiftUI for it).
    func show(_ open: () -> Void) {
        if let session, let scene = window?.windowScene {
            _ = session
            if leaving || !shown { enter() }
            // A check copy is never brought forward.
            if !FilmLabCheckCopy.isOne {
                UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil, errorHandler: nil)
            }
            return
        }
        guard !asking else { return }
        asking = true
        known = Set(Self.nativeWindows().map(ObjectIdentifier.init))
        watch()
        open()
        // Never came (the system refused the scene): 对比 can ask again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.asking, self.window == nil else { return }
            self.asking = false
            StockCompare.shared.closed()
        }
    }

    /// The window's page is in its window (`StockCompareWindowProbe`).
    func adopt(_ window: UIWindow) {
        guard let scene = window.windowScene, self.window !== window else { return }
        // Not asked for in this run (the system's own restoring at a relaunch), or a second one: let go of at once.
        guard asking, self.window == nil else {
            Self.discard(scene.session, "that nobody asked for")
            return
        }
        asking = false
        self.window = window
        session = scene.session
        remember(scene.session.persistentIdentifier)
        scene.title = L("Compare Films")
        scene.titlebar?.titleVisibility = .hidden
        scene.sizeRestrictions?.minimumSize = Self.minimumSize
        // As the main window's (`MacWindow.holdActiveAppearance`): nothing here draws differently behind another app.
        window.traitOverrides.activeAppearance = .active
        MacShortcutRegistry.shared.side = window
        shown = false
        place(tries: 0)
    }

    /// AppKit's window found, made ready before it is seen (clear, where it was last, a check copy's past the
    /// screen's corner), then the way in. AppKit makes it a moment after the scene: looked for a few times.
    private func place(tries: Int) {
        guard let window else { return }
        if native == nil { native = findNative(for: window) }
        guard let native else {
            if tries < 12 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in self?.place(tries: tries + 1) } }
            else { enter() }
            return
        }
        Self.set(native, "alphaValue", 0)
        // No tab bar and no "Merge All Windows" for it: it is one window.
        Self.set(native, "tabbingMode", 2)
        restoreFrame(native)
        park()
        // Catalyst places a new window itself a moment later: put back where it belongs, then shown.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, let native = self.native else { return }
            self.restoreFrame(native)
            self.park()
            // Two frames on: the page's first layout (its tiles, its pictures) is on the screen's side of the main
            // thread, so the way in is drawn whole and does not start part way (measured 2026-12-26: begun at once,
            // its first frame drawn was 0.44 of the way).
            AfterFrame.run(after: 2) { [weak self] in self?.enter() }
            for delay in [0.1, 0.3, 0.8] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.park() } }
        }
    }

    private func enter() {
        leaving = false
        let reduce = UIAccessibility.isReduceMotionEnabled
        refreshKey()
        withAnimation(reduce ? .easeOut(duration: 0.12) : Self.wayIn) { shown = true }
        fadeNative(to: 1, duration: reduce ? 0.12 : 0.2)
    }

    // MARK: out

    /// Done, Esc, Use This, the develop page left: the page and the window fade out, then the scene is let go of.
    func close(animated: Bool = true) {
        guard let session else {
            asking = false
            StockCompare.shared.closed()
            return
        }
        guard !leaving else { return }
        leaving = true
        saveFrame()
        let reduce = UIAccessibility.isReduceMotionEnabled
        let time = animated ? (reduce ? 0.1 : 0.16) : 0
        if animated {
            withAnimation(reduce ? .easeIn(duration: time) : Self.wayOut) { shown = false }
            fadeNative(to: 0, duration: time)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + time) { [weak self] in
            // 对比 pressed again meanwhile: it stays.
            guard let self, self.leaving, self.session === session else { return }
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
        }
    }

    /// The scene is gone, by `close` or by the system's own (⌘W, the red button).
    private func gone() {
        fade?.stop(); fade = nil
        window = nil
        session = nil
        native = nil
        shown = false
        leaving = false
        asking = false
        isKey = false
        MacShortcutRegistry.shared.side = nil
        defaults.removeObject(forKey: Self.sessionsKey)
        StockCompare.shared.closed()
    }

    // MARK: a relaunch

    private func remember(_ session: String) {
        defaults.set([session], forKey: Self.sessionsKey)
    }

    /// As the app launches: a comparison's window the system kept from the last run is let go of before it connects.
    /// (One that connects all the same is let go of by `adopt`, which nobody asked.)
    static func discardKept() {
        let kept = Set(UserDefaults.standard.stringArray(forKey: sessionsKey) ?? [])
        #if DEBUG
        if checking {
            print("stock-compare-check: launch — \(UIApplication.shared.openSessions.count) session(s) kept by the system, \(kept.count) of 胶片对比's remembered")
        }
        #endif
        guard !kept.isEmpty else { return }
        stale = kept
        UserDefaults.standard.removeObject(forKey: sessionsKey)
        for session in UIApplication.shared.openSessions where kept.contains(session.persistentIdentifier) { discard(session, "at launch") }
        // Asked before the scene is there, the system may connect it all the same (measured 2026-12-26, a relaunch with
        // "keep windows" on: the session came back connected): let go of again as it connects.
        NotificationCenter.default.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { note in
            guard let session = (note.object as? UIScene)?.session else { return }
            MainActor.assumeIsolated {
                guard stale.contains(session.persistentIdentifier) else { return }
                DispatchQueue.main.async { discard(session, "as it connected") }
            }
        }
    }

    /// The sessions of the last run's comparison windows: never shown in this one.
    private static var stale: Set<String> = []

    private static func discard(_ session: UISceneSession, _ when: String) {
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil) { error in
            #if DEBUG
            if checking { print("stock-compare-check: letting go of a kept window \(when) failed: \(error.localizedDescription)") }
            #endif
        }
        #if DEBUG
        if checking { print("stock-compare-check: a kept 胶片对比 window is let go of \(when)") }
        #endif
    }

    #if DEBUG
    private static let checking = CommandLine.arguments.contains("--stock-compare-check")
    #endif

    // MARK: what is watched

    private func watch() {
        guard !watching else { return }
        watching = true
        let centre = NotificationCenter.default
        centre.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { note in
            let scene = note.object as? UIScene
            MainActor.assumeIsolated {
                let me = StockCompareWindow.shared
                guard let scene, me.session != nil else { return }
                if me.owns(scene) { me.gone() }
                // The main window closed: nothing is left to compare on.
                else { me.close(animated: false) }
            }
        }
        // The app quits with the window open: let go of first, so the system has no window of it to bring back.
        centre.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                guard let session = StockCompareWindow.shared.session else { return }
                StockCompareWindow.shared.saveFrame()
                UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
            }
        }
        // AppKit's own word for which window has the keys: UIKit keeps a key window a scene.
        for name in ["NSWindowDidBecomeKeyNotification", "NSWindowDidResignKeyNotification", "NSApplicationDidBecomeActiveNotification",
                     "NSApplicationDidResignActiveNotification"] {
            centre.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { StockCompareWindow.shared.refreshKey() }
            }
        }
    }

    private func refreshKey() {
        let now: Bool = {
            #if DEBUG
            // A check copy is never in front, so AppKit names no key window: the check says which has the keys.
            if let forced = Self.keyForCheck { return forced && window != nil }
            #endif
            guard let native, let key = Self.app?.value(forKey: "keyWindow") as? NSObject else { return false }
            return key === native
        }()
        if now != isKey {
            isKey = now
            MacShortcutRegistry.shared.sideKey = now
            if !now { saveFrame() }
        }
    }

    #if DEBUG
    /// `--stock-compare-check`: the window the keys go to, said outright.
    static var keyForCheck: Bool? { didSet { shared.refreshKey() } }
    #endif

    /// The page was laid out at another size (`StockCompareWindowRoot`): the frame is kept once the drag rests.
    func resized() {
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveFrame() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // MARK: AppKit's window

    private static var app: NSObject? {
        (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject
    }

    /// The app's own windows (Catalyst's, one a scene), not its panels, menus and tooltips.
    private static func nativeWindows() -> [NSObject] {
        ((app?.value(forKey: "windows") as? [NSObject]) ?? []).filter { NSStringFromClass(type(of: $0)).contains("UINSWindow") }
    }

    private func findNative(for window: UIWindow) -> NSObject? {
        let fresh = Self.nativeWindows().filter { !known.contains(ObjectIdentifier($0)) }
        return fresh.count == 1 ? fresh[0] : nil
    }

    private static func set(_ object: NSObject, _ key: String, _ value: Double) {
        guard object.responds(to: NSSelectorFromString(key)) else { return }
        object.setValue(value, forKey: key)
    }

    private static func frame(_ object: NSObject) -> CGRect? {
        (object.value(forKey: "frame") as? NSValue)?.cgRectValue
    }

    private static func setFrame(_ object: NSObject, _ frame: CGRect) {
        let sel = NSSelectorFromString("setFrame:display:")
        guard object.responds(to: sel) else { return }
        typealias Fn = @convention(c) (NSObject, Selector, CGRect, Bool) -> Void
        unsafeBitCast(object.method(for: sel), to: Fn.self)(object, sel, frame, true)
    }

    /// Each screen's room for windows, in AppKit's points.
    private static func screens() -> [CGRect] {
        let all = ((NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "screens") as? [NSObject]) ?? []
        return all.compactMap { ($0.value(forKey: "visibleFrame") as? NSValue)?.cgRectValue }
    }

    private var parks: Bool { FilmLabCheckCopy.isOne && CommandLine.arguments.contains("--filmlab-window-park") }

    /// Where it was last, where enough of that is still on a screen to be found and moved; else in the middle of the
    /// main window's screen, at most 1,180 × 780 and never more than 86 % of the screen's room.
    private func restoreFrame(_ native: NSObject) {
        let screens = Self.screens()
        if let kept = defaults.string(forKey: Self.frameKey).map(NSCoder.cgRect(for:)), kept.width >= 400, kept.height >= 300,
           parks || screens.contains(where: { $0.intersection(kept).width >= 160 && $0.intersection(kept).height >= 120 }) {
            Self.setFrame(native, kept)
            return
        }
        let main = Self.nativeWindows().first { $0 !== native }.flatMap(Self.frame)
        guard let room = screens.first(where: { r in main.map { r.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false }) ?? screens.first else { return }
        let size = CGSize(width: min(1180, room.width * 0.86), height: min(780, room.height * 0.86))
        Self.setFrame(native, CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height))
    }

    private func saveFrame() {
        saving?.cancel(); saving = nil
        guard let native, let frame = Self.frame(native), frame.width >= 400, frame.height >= 300 else { return }
        defaults.set(NSCoder.string(for: frame), forKey: Self.frameKey)
    }

    /// A check copy's window past the screen's bottom-right corner, 24 pt of it left on the screen so it keeps its
    /// display (`FilmLabResizeProbe.park`).
    private func park() {
        guard parks, let native, var frame = Self.frame(native),
              let screen = (NSClassFromString("NSScreen") as? NSObject.Type)?.value(forKey: "mainScreen") as? NSObject,
              let area = (screen.value(forKey: "frame") as? NSValue)?.cgRectValue else { return }
        frame.origin = CGPoint(x: area.maxX - 24, y: area.minY - frame.height + 24)
        Self.setFrame(native, frame)
    }

    #if DEBUG
    /// For `--stock-compare-check`: AppKit's frame and how clear the window is.
    var nativeFrame: CGRect? { native.flatMap(Self.frame) }
    var nativeAlpha: Double? { (native?.value(forKey: "alphaValue") as? NSNumber)?.doubleValue }
    func setNativeSize(_ size: CGSize) {
        guard let native, var frame = Self.frame(native) else { return }
        frame.origin.y += frame.height - size.height
        frame.size = size
        Self.setFrame(native, frame)
    }
    #endif

    // MARK: the window's own fade

    /// AppKit's window made clearer or less clear frame by frame: the window's shadow and its bar with its page.
    private func fadeNative(to target: Double, duration: Double) {
        fade?.stop(); fade = nil
        guard let native else { return }
        let from = (native.value(forKey: "alphaValue") as? NSNumber)?.doubleValue ?? 1
        guard duration > 0, abs(from - target) > 0.001 else { Self.set(native, "alphaValue", target); return }
        fade = Fade(from: from, to: target, duration: duration) { [weak self, weak native] alpha, done in
            if let native { Self.set(native, "alphaValue", alpha) }
            if done { self?.fade = nil }
        }
    }

    private final class Fade: NSObject {
        private var link: CADisplayLink?
        private let from: Double, to: Double, duration: Double
        private var last = CACurrentMediaTime(), elapsed = 0.0
        private let step: (Double, Bool) -> Void

        init(from: Double, to: Double, duration: Double, step: @escaping (Double, Bool) -> Void) {
            self.from = from; self.to = to; self.duration = duration; self.step = step
            super.init()
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick() {
            // A frame that came late is one step, not a jump: the fade is drawn through, never skipped.
            let now = CACurrentMediaTime()
            elapsed += min(now - last, 1.0 / 30)
            last = now
            let t = min(1, elapsed / duration)
            // Ease out: fast at first, as the page's own.
            let eased = 1 - (1 - t) * (1 - t)
            step(from + (to - from) * eased, t >= 1)
            if t >= 1 { stop() }
        }

        func stop() { link?.invalidate(); link = nil }
    }
}

/// The comparison's window: the develop page's photograph and its films, or nothing where there is none to show
/// (a window on its way out, or one `StockCompareWindow.adopt` is letting go of).
struct StockCompareWindowRoot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let compare = StockCompare.shared, window = StockCompareWindow.shared
        ZStack {
            if compare.isOpen, let source = compare.source {
                // One for each frame: a full-size render is kept by its edit alone (`StockCompareFull`), and two
                // photographs may have the same one.
                StockCompareStage(session: source.session, strip: source.strip)
                    .id(source.session.frameID)
                    .opacity(window.shown ? 1 : 0)
                    .scaleEffect(window.shown || reduceMotion ? 1 : 0.972)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .interfaceScaled(.padPoints)
        .background(Theme.background.ignoresSafeArea())
        .background(StockCompareWindowProbe().allowsHitTesting(false))
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { _ in window.resized() }
        .appColorScheme()
        .tint(Theme.accent)
    }
}

/// Tells `StockCompareWindow` the window its page is in.
private struct StockCompareWindowProbe: UIViewRepresentable {
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            tell(tries: 0)
        }
        /// The window's scene may be a moment behind the window (a scene the system brings back).
        private func tell(tries: Int) {
            guard let window else { return }
            if window.windowScene != nil { StockCompareWindow.shared.adopt(window); return }
            if tries < 40 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.tell(tries: tries + 1) } }
        }
    }
    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ view: Probe, context: Context) {}
}
