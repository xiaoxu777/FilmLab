//  MacWindow.swift — the Mac window's least size (the owner, 2026-10-23): no upright or narrow layout on
//  the Mac **at all**. The window cannot be made narrower than the column needs, and `WindowLayout`
//  answers `.column` for any Mac window (WindowLayoutRule.swift), so a tall window is the column too —
//  never the window's stack, never the host's pages.

import UIKit
import ObjectiveC

enum MacWindow {
    /// In the scene's points (scene points, drawn at 0.77 of a Mac point): 1,100 × 700 is 847 × 539 Mac
    /// points. The picture side keeps room for the bar's way back, the frame count and its ten controls
    /// beside the 393 pt column; the Library its 260 Mac pt sidebar and a grid five pictures wide.
    static let minimumSize = CGSize(width: 1100, height: 700)

    /// The owner, 2026-10-24: no "SpektraLab" at the top of the window, in either mode (bold white on the Light
    /// ground, it was all but unreadable). The title bar's title is hidden; the window keeps its name for the
    /// Window menu and Mission Control (`UIWindowScene.title` is not touched), and its buttons.
    @MainActor static func hideTitle() {
        guard !FilmLabOpening.shared.active else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.titlebar?.titleVisibility = .hidden
        }
    }

    /// Every window of the app, as it appears and as the interface scale changes (`RootView`). From 2026-10-24
    /// the least size grows with the develop page's scale past the old page's (InterfaceScale.swift: 80 %), so
    /// the page has the room it had; never past nine tenths of the display, where a window must still fit.
    @MainActor static func applyMinimumSize() {
        // Suppress new policy writes during a lease. Acquisition must ALSO lift any minimum
        // already installed on a live window; this guard alone cannot release replay's constraints.
        guard !FilmLabOpening.shared.holdsMinimumSize else { return }
        let f = max(1, InterfaceScale.current(.padPoints))
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            let screen = scene.screen.bounds.size
            scene.sizeRestrictions?.minimumSize = CGSize(width: min(minimumSize.width * f, screen.width * 0.9),
                                                         height: min(minimumSize.height * f, screen.height * 0.9))
        }
    }
}

extension MacWindow {
    /// One lease on the scene window; the desktop blur is a separate, non-key AppKit window.
    /// All AppKit calls stay behind the existing runtime bridge, including before first display.
    @MainActor final class OpeningWindow {
        static let normalFrameKey = "filmlab.opening.normalFrame"
        // Check alternative if this Catalyst version's live effect ignores its ancestor layer opacity.
        // Default: compositor-driven content opacity; true restores the window-alpha timer path.
        private static let useBackdropWindowAlphaFallback = false
        // Invalid/missing dimensions still select a safe corner check, never a full-screen run.
        private static let boxSize: CGSize? = {
            guard CommandLine.arguments.contains("--filmlab-opening-box") else { return nil }
            let parts = (FilmLabCheckArgs.value("--filmlab-opening-box") ?? "").lowercased().split(separator: "x")
            guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]),
                  w.isFinite, h.isFinite, w > 0, h > 0 else { return CGSize(width: 900, height: 600) }
            return CGSize(width: w, height: h)
        }()
        private var boxMode: Bool { Self.boxSize != nil }
        private var surfaceLevel: Double { boxMode ? 3 : 26 }
        private let native: NSObject
        private weak var uiWindow: UIWindow?
        private var normalFrame = CGRect.zero
        private var values: [(String, Any)] = []
        private var buttons: [(NSObject, Bool)] = []
        private var views: [(UIView, UIColor?, Bool, CGColor?)] = []
        private var nativeLayer: (CALayer, CGColor?)?
        private var backdrop: NSObject?
        private var backdropLayer: CALayer?
        private var snapshotHost: CALayer?
        private var surfaceClear: Any?
        private var savedSizeRestrictions: (minimum: CGSize, maximum: CGSize)?
        private var surfaceTask: Task<Void, Never>?
        private var surfacePrepared = false
        private var leavingSnapshot: CALayer?
        private var backdropFadeID: UUID?
        private var monitor: AnyObject?
        private var greetingSkip: (@MainActor () -> Void)?
        private var activationObservers: [NSObjectProtocol] = []
        private var termination: NSObjectProtocol?
        private var timers: [UUID: Timer] = [:]
        private var restored = false
        private var normal = false
        private var started = false
        private var requestingKey = false
        private var reassertingFrame = false
        private var pendingReveal: (() -> Void)?
        private var leaveCompletion: (() -> Void)?
        private var backdropGone = false
        private var leaveBackdropStarted = false
        private var backdropFaded = false
        private var windowRevealed = false
        private var restoreReady = false
        private var restoreBegan = 0.0
        private var leaveBegan = 0.0
        private var revealDisplayLink: CADisplayLink?
        private var revealTimeout: Timer?
        private var matchedDisplayFrame: CGRect?
        private var revealWaitBegan = 0.0
        var failed: (() -> Void)?

        /// CADisplayLink retains its target; the target must not retain the window lease.
        @MainActor private final class RevealFrameProbe: NSObject {
            weak var owner: OpeningWindow?
            init(owner: OpeningWindow) { self.owner = owner; super.init() }
            @objc func tick(_ link: CADisplayLink) { owner?.revealDisplayFrame() }
        }

        /// Capture alpha independently of geometry. This may run before ordering, while the normal
        /// frame is still in scene units; the stable native frame is captured later at alpha zero.
        @MainActor final class EarlyAlphaHold {
            private let native: NSObject
            private let alpha: Any
            private var released = false
            private var termination: NSObjectProtocol?

            init?(window: UIWindow) {
                guard let native = OpeningWindow.nativeWindow(for: window, includeUnordered: true),
                      let alpha = native.value(forKey: "alphaValue"),
                      native.responds(to: NSSelectorFromString("setAlphaValue:")) else { return nil }
                self.native = native
                self.alpha = alpha
                native.setValue(0.0, forKey: "alphaValue")
                FilmLabOpening.shared.log("early native alpha hold=0; ordered=\(native.value(forKey: "isVisible") ?? "?"); native frame=\(String(describing: OpeningWindow.nativeFrame(native))); UIKit scene bounds=\(window.bounds)")
                termination = NotificationCenter.default.addObserver(forName: NSNotification.Name("NSApplicationWillTerminateNotification"),
                                                                      object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.restore(reason: "termination before surface") }
                }
            }

            func originalAlpha(for window: NSObject) -> Any? { window === native && !released ? alpha : nil }

            func keepHidden() {
                guard !released else { return }
                if (native.value(forKey: "alphaValue") as? Double) != 0 {
                    native.setValue(0.0, forKey: "alphaValue")
                    FilmLabOpening.shared.log("early native alpha hold re-asserted=0")
                }
            }

            func transfer() {
                guard !released else { return }
                released = true
                removeObserver()
                FilmLabOpening.shared.log("early native alpha hold transferred to surface; normal alpha captured separately")
            }

            func restore(reason: String) {
                guard !released else { return }
                released = true
                native.setValue(1.0, forKey: "alphaValue")
                removeObserver()
                FilmLabOpening.shared.log("early native alpha hold released (\(reason)); alpha=1, native level unchanged")
            }

            private func removeObserver() {
                if let termination { NotificationCenter.default.removeObserver(termination) }
                termination = nil
            }
        }

        init?(window: UIWindow, probe: UIView, alphaHold: EarlyAlphaHold? = nil, replayFrame: CGRect? = nil) {
            guard let native = Self.nativeWindow(for: window) else { return nil }
            self.native = native
            self.uiWindow = window
            if let alphaHold, alphaHold.originalAlpha(for: native) == nil {
                log("early alpha hold belongs to a different native window; refusing transfer")
                return nil
            }
            guard Self.frameMatchesScene(native, window: window), let captured = Self.nativeFrame(native),
                  let screens = Self.screenGeometry() else {
                log("normal native frame not ready; refusing an early snapshot")
                return nil
            }
            normalFrame = Self.validatedFrame(replayFrame ?? captured, screens: screens, window: window, reason: replayFrame == nil ? "capture" : "replay start capture")
            let keys = ["styleMask", "level", "collectionBehavior", "opaque", "backgroundColor", "hasShadow",
                        "titlebarAppearsTransparent", "titleVisibility", "titlebarSeparatorStyle", "alphaValue"]
            let setters = ["styleMask", "frame", "level", "collectionBehavior", "isOpaque", "backgroundColor", "hasShadow",
                           "titlebarAppearsTransparent", "titleVisibility", "titlebarSeparatorStyle", "alphaValue", "isKeyWindow",
                           "ignoresMouseEvents", "canBecomeKeyWindow", "contentView", "setStyleMask:", "setFrame:display:", "setLevel:", "setCollectionBehavior:", "setOpaque:",
                           "setBackgroundColor:", "setHasShadow:", "setTitlebarAppearsTransparent:", "setTitleVisibility:",
                           "setTitlebarSeparatorStyle:", "setAlphaValue:", "standardWindowButton:", "orderFrontRegardless"]
            guard setters.allSatisfy({ native.responds(to: NSSelectorFromString($0)) }),
                  let colourClass = NSClassFromString("NSColor") as? NSObject.Type,
                  let clear = colourClass.value(forKey: "clearColor") else {
                log("bridge unavailable; use in-window tour")
                return nil
            }
            let frame = Self.surfaceFrame(screens)
            for key in keys {
                guard let value = native.value(forKey: key) else {
                    log("missing native value \(key); use in-window tour")
                    return nil
                }
                values.append((key, key == "alphaValue" ? (alphaHold?.originalAlpha(for: native) ?? value) : value))
            }
            guard let method = class_getInstanceMethod(type(of: native), NSSelectorFromString("standardWindowButton:")) else {
                log("normal frame/buttons unavailable; use in-window tour")
                return nil
            }
            typealias Button = @convention(c) (AnyObject, Selector, UInt) -> Unmanaged<AnyObject>?
            let button = unsafeBitCast(method_getImplementation(method), to: Button.self)
            buttons = (0..<3).compactMap { number in
                guard let view = button(native, NSSelectorFromString("standardWindowButton:"), UInt(number))?.takeUnretainedValue() as? NSObject else { return nil }
                return (view, (view.value(forKey: "hidden") as? Bool) ?? false)
            }
            // Persist before restyling, even if the process is killed before our termination observer.
            Self.saveRecoveryFrame(normalFrame)
            log("captured native normal frame \(normalFrame) AppKit points, bottom-left; UIKit scene size=\(window.bounds.size), scale=\(MacMetric.scale), window=\(native.value(forKey: "windowNumber") ?? "?") \(type(of: native))")
            native.setValue(0.0, forKey: "alphaValue")
            log("captured normal values; surface alpha=0, visible=\(native.value(forKey: "isVisible") ?? "unknown")")
            checkAlpha(native, target: 0, step: "initial clear")
            termination = NotificationCenter.default.addObserver(forName: NSNotification.Name("NSApplicationWillTerminateNotification"),
                                                                  object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreNow(reason: "termination") }
            }
            guard let backdrop = Self.makeBackdrop(frame: frame, clear: clear, level: boxMode ? 3 : 25) else {
                restoreNow(reason: "backdrop unavailable")
                return nil
            }
            self.backdrop = backdrop.window
            self.backdropLayer = backdrop.layer
            self.snapshotHost = backdrop.snapshotHost
            var view: UIView? = probe.superview
            while let v = view {
                views.append((v, v.backgroundColor, v.isOpaque, v.layer.backgroundColor))
                v.backgroundColor = .clear; v.isOpaque = false; v.layer.backgroundColor = UIColor.clear.cgColor
                view = v.superview
            }
            if !views.contains(where: { $0.0 === window }) {
                views.append((window, window.backgroundColor, window.isOpaque, window.layer.backgroundColor))
                window.backgroundColor = .clear; window.isOpaque = false; window.layer.backgroundColor = UIColor.clear.cgColor
            }
            if let content = native.value(forKey: "contentView") as? NSObject,
               let layer = content.value(forKey: "layer") as? CALayer {
                nativeLayer = (layer, layer.backgroundColor)
                layer.backgroundColor = UIColor.clear.cgColor
            }
            surfaceClear = clear
            // Capture all normal values BEFORE lifting policy. On a live replay Catalyst can apply
            // that policy on a later turn; no style/frame/level writes belong before it settles.
            logNativeValues(step: "normal captured before size-policy lift")
        }

        private func liftSizeRestrictions() -> Bool {
            guard let restrictions = uiWindow?.windowScene?.sizeRestrictions,
                  let screens = Self.screenGeometry() else { return false }
            savedSizeRestrictions = (restrictions.minimumSize, restrictions.maximumSize)
            let frame = Self.surfaceFrame(screens)
            let room = CGSize(width: frame.width / MacMetric.scale + 64, height: frame.height / MacMetric.scale + 64)
            restrictions.minimumSize = CGSize(width: 1, height: 1)
            // A caller such as --tour may also have installed a finite maximum. Full-screen needs
            // the entire surface in scene points; box mode uses this same acquisition sequence.
            restrictions.maximumSize = CGSize(width: max(restrictions.maximumSize.width, room.width),
                                               height: max(restrictions.maximumSize.height, room.height))
            log("scene size policy lifted before restyling; saved=\(String(describing: savedSizeRestrictions)); minimum=\(restrictions.minimumSize), maximum=\(restrictions.maximumSize)")
            return true
        }

        private func waitForSizePolicy() async -> Bool {
            let began = CACurrentMediaTime()
            var previous = ""
            var stable = 0
            while !restored, !normal, CACurrentMediaTime() - began < 1 {
                guard !Task.isCancelled, let restrictions = uiWindow?.windowScene?.sizeRestrictions else { return false }
                logNativeValues(step: "size-policy settling")
                let sample = "\(String(describing: rect(native))) / \(String(describing: uiWindow?.bounds)) / \(String(describing: number(native, "styleMask"))) / \(String(describing: number(native, "level"))) / \(String(describing: number(native, "opaque"))) / \(restrictions.minimumSize) / \(restrictions.maximumSize)"
                stable = sample == previous ? stable + 1 : 0
                previous = sample
                // At least two quiet display turns AND 80ms after the policy write. A dispatch to
                // the next main-queue turn alone did not wait for Catalyst's live scene reconciliation.
                if restrictions.minimumSize == CGSize(width: 1, height: 1), stable >= 2,
                   CACurrentMediaTime() - began >= 0.080 {
                    log("scene size policy settled; elapsed=\(CACurrentMediaTime() - began)s; restyling now")
                    return true
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
            }
            return false
        }

        private func restoreSizeRestrictions() {
            guard let saved = savedSizeRestrictions else { return }
            savedSizeRestrictions = nil
            guard let restrictions = uiWindow?.windowScene?.sizeRestrictions else { return }
            restrictions.maximumSize = saved.maximum
            restrictions.minimumSize = saved.minimum
            log("scene size policy restored before native values; minimum=\(restrictions.minimumSize), maximum=\(restrictions.maximumSize)")
        }

        private func applySurfaceStyle(frame: CGRect, alpha: Double = 0) {
            guard let clear = surfaceClear else { return }
            for (view, _, _, _) in views {
                view.backgroundColor = .clear; view.isOpaque = false; view.layer.backgroundColor = UIColor.clear.cgColor
            }
            if let (layer, _) = nativeLayer { layer.backgroundColor = UIColor.clear.cgColor }
            native.setValue(alpha, forKey: "alphaValue")
            native.setValue(false, forKey: "opaque")
            native.setValue(clear, forKey: "backgroundColor")
            native.setValue(false, forKey: "hasShadow")
            native.setValue(true, forKey: "titlebarAppearsTransparent")
            native.setValue(1, forKey: "titleVisibility")
            native.setValue(1, forKey: "titlebarSeparatorStyle")
            native.setValue(0, forKey: "styleMask")
            Self.setFrame(native, frame)
            native.setValue(surfaceLevel, forKey: "level")
            native.setValue(337, forKey: "collectionBehavior")
            buttons.forEach { $0.0.setValue(true, forKey: "hidden") }
            native.setValue(alpha, forKey: "alphaValue")
        }

        func show(completion: @escaping () -> Void) {
            guard !restored, !started else { return }
            started = true
            guard liftSizeRestrictions() else { refused("scene size policy unavailable"); return }
            surfaceTask = Task { @MainActor [weak self] in
                guard let self else { return }
                guard await self.waitForSizePolicy() else {
                    if !self.restored, !Task.isCancelled { self.refused("scene size policy did not settle") }
                    return
                }
                guard !self.restored, !Task.isCancelled else { return }
                guard let screens = Self.screenGeometry() else { self.refused("surface screen geometry unavailable"); return }
                let frame = Self.surfaceFrame(screens)
                self.applySurfaceStyle(frame: frame)
                guard self.verifySurface(frame: frame, alpha: 0, step: "after policy settled / surface applied") else {
                    self.refused("surface apply refused; see verification differences"); return
                }
                self.surfacePrepared = true
                self.installActivationHandling()
                self.backdrop?.perform(NSSelectorFromString("orderFrontRegardless"))
                if self.boxMode {
                    self.native.perform(NSSelectorFromString("orderFrontRegardless"))
                    self.log("box mode ordered backdrop and surface without activation or key request")
                } else {
                    self.native.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
                    if let cls = NSClassFromString("NSApplication") as? NSObject.Type,
                       let app = cls.value(forKey: "sharedApplication") as? NSObject,
                       let method = class_getInstanceMethod(type(of: app), NSSelectorFromString("activateIgnoringOtherApps:")) {
                        typealias Activate = @convention(c) (AnyObject, Selector, Bool) -> Void
                        unsafeBitCast(method_getImplementation(method), to: Activate.self)(app, NSSelectorFromString("activateIgnoringOtherApps:"), true)
                    }
                    self.log("ordered backdrop and surface; requested activation")
                }
                // Ordering/key activation can reconcile native attributes again. Keep the surface
                // hidden until two post-order display turns agree; repair the full native style,
                // not just its frame, if a queued Catalyst write overtakes our settled policy.
                var stable = 0
                for attempt in 0..<10 {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    guard !self.restored, !self.normal, !Task.isCancelled else { return }
                    if self.verifySurface(frame: frame, alpha: 0, step: "post-order turn \(attempt)") {
                        let sceneMatches = self.uiWindow.map { Self.frameMatchesScene(self.native, window: $0) } ?? false
                        self.log("post-order scene agreement turn \(attempt): matched=\(sceneMatches)")
                        stable = sceneMatches ? stable + 1 : 0
                        if stable >= 2 { break }
                    } else {
                        stable = 0
                        self.applySurfaceStyle(frame: frame)
                    }
                }
                guard stable >= 2 else { self.refused("post-order surface did not settle; see verification differences"); return }
                self.native.setValue(1.0, forKey: "alphaValue")
                guard self.verifySurface(frame: frame, alpha: 1, step: "surface show") else {
                    self.refused("surface show refused; see verification differences"); return
                }
                self.surfaceGeometryEvent(reason: "surface shown")
                guard !self.restored else { return }
                self.log("verified borderless \(self.boxMode ? "box mode" : "main-screen") surface shown after size-policy and ordered layout settled")
                self.surfaceTask = nil
                completion()
            }
        }

        /// One local monitor lasts through the surface. Only its greeting callback consumes input;
        /// in the tour it retries focus on mouse-down and passes Esc/Return/clicks to the normal controls.
        func greetingMonitor(skip: @escaping @MainActor () -> Void) -> Bool {
            greetingSkip = skip
            return monitor != nil
        }

        func endGreetingMonitor() { greetingSkip = nil }

        private func makeSurfaceKey(reason: String) {
            guard !boxMode, started, surfacePrepared, !restored, !normal, !requestingKey else { return }
            guard (native.value(forKey: "isKeyWindow") as? Bool) != true else { return }
            requestingKey = true
            defer { requestingKey = false }
            native.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
            let key = (native.value(forKey: "isKeyWindow") as? Bool) == true
            log(key ? "surface became key (\(reason))" : "not key yet (\(reason)); retaining surface")
        }

        private func surfaceGeometryEvent(reason: String) {
            checkSurfaceGeometry(reason: reason)
            // Catalyst can update its scene again after the activation/key notification returns.
            DispatchQueue.main.async { [weak self] in self?.checkSurfaceGeometry(reason: "\(reason), next turn") }
        }

        private func checkSurfaceGeometry(reason: String) {
            guard started, surfacePrepared, !restored, !normal, !reassertingFrame else { return }
            reassertingFrame = true
            defer { reassertingFrame = false }
            guard let screens = Self.screenGeometry() else { return }
            let frame = Self.surfaceFrame(screens)
            if !verifySurface(frame: frame, step: reason) {
                let alpha = number(native, "alphaValue") ?? 0
                applySurfaceStyle(frame: frame, alpha: alpha)
                if !verifySurface(frame: frame, alpha: alpha, step: "\(reason), full style reasserted") {
                    refused("surface reassertion refused; see verification differences")
                }
            }
        }

        private func installActivationHandling() {
            for name in [NSNotification.Name("NSApplicationDidBecomeActiveNotification"), UIApplication.didBecomeActiveNotification] {
                let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.surfaceGeometryEvent(reason: "app became active")
                        self?.makeSurfaceKey(reason: "app became active")
                    }
                }
                activationObservers.append(observer)
            }
            let keyObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("NSWindowDidBecomeKeyNotification"),
                                                                      object: native, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.surfaceGeometryEvent(reason: "surface became key") }
            }
            activationObservers.append(keyObserver)
            guard let cls: AnyClass = NSClassFromString("NSEvent"),
                  let method = class_getClassMethod(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")) else {
                log("surface mouse monitor unavailable; activation notifications still retry key status")
                return
            }
            typealias Add = @convention(c) (AnyClass, Selector, UInt64, @escaping @convention(block) (AnyObject) -> AnyObject?) -> AnyObject?
            let block: @convention(block) (AnyObject) -> AnyObject? = { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, !self.restored, !self.normal, let object = event as? NSObject else { return event }
                    let eventWindow = object.value(forKey: "window") as? NSObject
                    let key = (self.native.value(forKey: "isKeyWindow") as? Bool) == true
                    guard eventWindow === self.native || (eventWindow == nil && key) else { return event }
                    let type = (object.value(forKey: "type") as? Int) ?? -1
                    if type == 1 || type == 3 || type == 25 { self.makeSurfaceKey(reason: "surface mouse-down") }
                    if let skip = self.greetingSkip {
                        self.endGreetingMonitor()
                        self.log("greeting skipped by key/click")
                        skip()
                        return nil
                    }
                    return event
                }
            }
            monitor = unsafeBitCast(method_getImplementation(method), to: Add.self)(cls,
                NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:"), (1 << 1) | (1 << 3) | (1 << 25) | (1 << 10), block)
            if monitor == nil { log("surface mouse monitor refused; activation notifications still retry key status") }
        }

        private func removeActivationHandling() {
            endGreetingMonitor()
            if let monitor, let cls = NSClassFromString("NSEvent") as? NSObject.Type {
                cls.perform(NSSelectorFromString("removeMonitor:"), with: monitor)
            }
            monitor = nil
            activationObservers.forEach { NotificationCenter.default.removeObserver($0) }
            activationObservers.removeAll()
        }

        func fadeBackdrop(to target: Double, duration: Double, completion: @escaping () -> Void = {}) {
            guard let backdrop, !restored else { return }
            if Self.useBackdropWindowAlphaFallback {
                log("backdrop window-alpha fallback to \(target), duration=\(duration)s")
                fade(backdrop, to: target, duration: duration, easeOut: false, completion: completion)
                return
            }
            guard let layer = backdropLayer else { return }
            cancelBackdropFade()
            let from = layer.presentation()?.opacity ?? layer.opacity
            let id = UUID()
            backdropFadeID = id
            let start = CACurrentMediaTime()
            let end = start + duration
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = from
            animation.toValue = Float(target)
            animation.duration = duration
            animation.beginTime = layer.convertTime(start, from: nil)
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            log("CA backdrop opacity start \(from)->\(target), duration=\(duration)s, mediaStart=\(start), mediaEnd=\(end); window alpha=1")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self, weak layer] in
                // The render server finishes independently of launch work. A busy main thread may
                // deliver this callback later; log that delay separately from the animation clock.
                DispatchQueue.main.async {
                    guard let self, !self.restored, self.backdropFadeID == id else { return }
                    self.backdropFadeID = nil
                    layer?.removeAnimation(forKey: "filmlab.opening.backdrop.opacity")
                    self.log("CA backdrop opacity end target=\(target), mediaEnd=\(end), completion delivery delay=\(max(0, CACurrentMediaTime() - end))s")
                    completion()
                }
            }
            layer.opacity = Float(target) // model first; the explicit animation owns the whole fade
            layer.add(animation, forKey: "filmlab.opening.backdrop.opacity")
            CATransaction.commit()
            CATransaction.flush() // submit before launch work can occupy the main thread again
        }

        private func cancelBackdropFade() {
            guard backdropFadeID != nil, let layer = backdropLayer else { return }
            let visible = layer.presentation()?.opacity ?? layer.opacity
            backdropFadeID = nil // invalidate a completion already queued by the interrupted fade
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = visible
            layer.removeAnimation(forKey: "filmlab.opening.backdrop.opacity")
            CATransaction.commit()
            log("CA backdrop opacity interrupted at \(visible)")
        }

        /// Freeze the transparent UIKit surface before replacing it with the normal root. The
        /// snapshot is a sibling of the blur/tint layer, so their fades cannot dim the ink twice.
        func freezeContentForLeave() -> Bool {
            guard let window = uiWindow, let host = snapshotHost, !restored, !normal,
                  window.bounds.width > 0, window.bounds.height > 0 else { return false }
            let began = CACurrentMediaTime()
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            format.scale = window.screen.scale * MacMetric.scale
            var captured = false
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                captured = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            guard captured, let cgImage = image.cgImage else {
                log("surface snapshot refused; use synchronous in-window fallback")
                return false
            }
            let snapshot = CALayer()
            snapshot.frame = CGRect(origin: .zero, size: rect(native)?.size ?? host.bounds.size)
            snapshot.contents = cgImage
            snapshot.contentsScale = format.scale / MacMetric.scale
            snapshot.contentsGravity = .resize
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            host.addSublayer(snapshot)
            leavingSnapshot = snapshot
            CATransaction.commit()
            CATransaction.flush()
            log("snapshot shown; AppKit frame=\(snapshot.frame); capture=\(CACurrentMediaTime() - began)s")
            return true
        }

        private func fadeLeavingSnapshot() {
            guard let snapshot = leavingSnapshot else { return }
            let duration = 0.3 * FilmLabOpening.slow
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1; animation.toValue = 0
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self, weak snapshot] in
                DispatchQueue.main.async {
                    guard let self, !self.restored, let snapshot, self.leavingSnapshot === snapshot else { return }
                    snapshot.removeFromSuperlayer()
                    self.leavingSnapshot = nil
                    self.log("snapshot gone; content fade=\(duration)s")
                    self.retireBackdropIfReady()
                }
            }
            snapshot.opacity = 0
            snapshot.add(animation, forKey: "filmlab.opening.snapshot.opacity")
            CATransaction.commit()
        }

        /// Start the compositor fade at leave entry, before snapshot capture or native restoration.
        /// The snapshot is a sibling, so it stays visible independently of this blur/tint fade.
        func beginLeaveBackdrop() {
            guard !leaveBackdropStarted, !restored else { return }
            leaveBackdropStarted = true
            leaveBegan = CACurrentMediaTime()
            log("leave backdrop fade started at leave start; duration=\(1.2 * FilmLabOpening.slow)s")
            guard backdrop != nil else { backdropGone = true; completeLeaveIfReady(); return }
            fadeBackdrop(to: 0, duration: 1.2 * FilmLabOpening.slow) { [weak self] in
                guard let self, !self.restored else { return }
                self.backdropFaded = true
                self.retireBackdropIfReady()
            }
        }

        private func retireBackdropIfReady() {
            // With a very small --opening-slow the blur can finish before the reveal race. Keep
            // its transparent host alive until neither the snapshot nor the window needs it.
            guard backdropFaded, windowRevealed, leavingSnapshot == nil, !backdropGone else { return }
            removeBackdrop(reason: "fade-out ended; snapshot and window reveal complete")
            completeLeaveIfReady()
        }

        func leave(reduceMotion: Bool, reveal: @escaping () -> Void, completion: @escaping () -> Void) {
            guard !restored, !normal else { return }
            // The snapshot holds the last full-screen frame while this same window is restored.
            // Its fade waits for the reveal winner, so even the 120ms timeout cannot leave a veil alone.
            surfaceTask?.cancel(); surfaceTask = nil
            removeActivationHandling()
            restoreBegan = CACurrentMediaTime()
            pendingReveal = reveal
            leaveCompletion = completion
            log("native restore begin; surface alpha=0; reduceMotion=\(reduceMotion)")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated { self?.normalLayoutCommitted(source: "restore CATransaction completion") }
            }
            defer { CATransaction.commit() }
            native.setValue(0.0, forKey: "alphaValue")
            checkAlpha(native, target: 0, step: "leave")
            normal = true
            FilmLabOpening.shared.nativeRestored = true
            log("restoring scene size policy; applying minimum size BEFORE native values")
            restoreSizeRestrictions()
            MacWindow.applyMinimumSize()
            restoreValues(keepLevel: true, keepInvisible: true)
            native.setValue(surfaceLevel, forKey: "level")
            // Changing sizeRestrictions may reset Catalyst's geometry. The final write is native,
            // after that policy change, and invalidates the state that otherwise keeps the surface.
            restoreNormalFrame(reason: "leave after minimum size")
            adoptRestoredFrame(reason: "after minimum size")
            guard restoredCoreMatches(keepLevel: true, checkFrame: false) else { refused("minimum size changed normal styleMask/level/opaque"); return }
            if !restoredValuesMatch(keepLevel: true, keepInvisible: true) { log("normal decoration/alpha read-back differs; continuing reveal") }
            restoreReady = true
            armRevealRace()
            uiWindow?.setNeedsLayout()
            uiWindow?.layoutIfNeeded()
            log("restore done; normal frame/style restored at alpha=0; restore work=\(CACurrentMediaTime() - restoreBegan)s; reveal race: commit / matched next display frame / 120ms timeout; post-minimum native=\(String(describing: Self.nativeFrame(native)))")
        }

        /// A commit is one independent winner, never gated on pre-opening/captured dimensions.
        func normalLayoutCommitted(source: String) {
            startReveal(reason: "commit: \(source)")
        }

        private func armRevealRace() {
            cancelRevealRace()
            revealWaitBegan = CACurrentMediaTime()
            let link = CADisplayLink(target: RevealFrameProbe(owner: self), selector: #selector(RevealFrameProbe.tick(_:)))
            revealDisplayLink = link
            link.add(to: .main, forMode: .common)
            let timeout = Timer(timeInterval: 0.120, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.startReveal(reason: "120ms timeout") }
            }
            revealTimeout = timeout
            RunLoop.main.add(timeout, forMode: .common)
        }

        private func cancelRevealRace() {
            revealDisplayLink?.invalidate(); revealDisplayLink = nil
            revealTimeout?.invalidate(); revealTimeout = nil
            matchedDisplayFrame = nil
        }

        private func revealDisplayFrame() {
            guard !restored, normal, restoreReady, pendingReveal != nil,
                  let window = uiWindow, let frame = Self.nativeFrame(native) else { return }
            // sizeRestrictions can widen the captured frame AFTER restore. Sample the native frame
            // anew on every tick. A scene may include the titlebar or use contentLayoutRect instead.
            let scale = MacMetric.scale
            guard scale.isFinite, scale > 0 else { return }
            let expected = CGSize(width: frame.width / scale, height: frame.height / scale)
            let content = Self.appKitRect(native, className: "NSWindow", selector: "contentLayoutRect")
            let bounds = window.bounds.size
            func matches(_ size: CGSize) -> Bool {
                abs(bounds.width - size.width) < 2 && abs(bounds.height - size.height) < 2
            }
            let contentMatches = content.map { matches(CGSize(width: $0.width / scale, height: $0.height / scale)) } ?? false
            guard matches(expected) || contentMatches else { matchedDisplayFrame = nil; return }
            if let matchedDisplayFrame, Self.framesAgree(matchedDisplayFrame, frame) {
                startReveal(reason: "next display frame after scene match")
            } else {
                matchedDisplayFrame = frame
                log("reveal scene matched post-minimum native=\(frame), converted=\(expected), scene=\(bounds); armed next display frame")
            }
        }

        private func startReveal(reason: String) {
            guard !restored, normal, restoreReady, let reveal = pendingReveal else { return }
            pendingReveal = nil
            cancelRevealRace()
            adoptRestoredFrame(reason: "reveal winner")
            log("window fade-in start; leave-to-reveal=\(CACurrentMediaTime() - leaveBegan)s; reveal fired: \(reason); geometry-wait=\(CACurrentMediaTime() - revealWaitBegan)s, restore-to-reveal=\(CACurrentMediaTime() - restoreBegan)s; native=\(String(describing: Self.nativeFrame(native))), scene=\(String(describing: uiWindow?.bounds.size)); window fade=\(0.45 * FilmLabOpening.slow)s")
            // Both appearances start on this turn; the frozen content is never removed first.
            fadeLeavingSnapshot()
            fade(native, to: 1, duration: 0.45 * FilmLabOpening.slow, easeOut: true) { [weak self] in
                guard let self, !self.restored else { return }
                self.windowRevealed = true
                self.restoreNormalPresentation(reason: "window reveal ended")
                self.retireBackdropIfReady()
                self.completeLeaveIfReady()
            }
            reveal()
        }

        private func completeLeaveIfReady() {
            guard backdropGone, windowRevealed, let completion = leaveCompletion else { return }
            leaveCompletion = nil
            restoreNow(reason: "leave complete")
            completion()
        }

        func restoreNow(reason: String) {
            guard !restored else { return }
            surfaceTask?.cancel(); surfaceTask = nil
            cancelRevealRace()
            cancelFades()
            pendingReveal = nil
            leaveCompletion = nil
            removeActivationHandling()
            // Do this before anything can save a borderless full-screen frame, including termination.
            native.setValue(0.0, forKey: "alphaValue")
            normal = true
            FilmLabOpening.shared.nativeRestored = true
            restoreSizeRestrictions()
            MacWindow.applyMinimumSize()
            restoreValues(keepLevel: false, keepInvisible: true)
            removeBackdrop(reason: reason)
            restoreNormalFrame(reason: reason)
            adoptRestoredFrame(reason: reason)
            restoreNormalPresentation(reason: reason)
            let matches = restoredValuesMatch(keepLevel: false, keepInvisible: false)
            if matches { UserDefaults.standard.removeObject(forKey: Self.normalFrameKey) }
            if let termination { NotificationCenter.default.removeObserver(termination) }
            termination = nil
            restored = true
            log("restored synchronously (\(reason)); read-back=\(matches)")
        }

        private func removeBackdrop(reason: String) {
            cancelBackdropFade()
            if let backdrop {
                backdrop.perform(NSSelectorFromString("orderOut:"), with: nil)
                log("backdrop gone; ordered out (\(reason)); visible=\(backdrop.value(forKey: "isVisible") ?? "?")")
            }
            leavingSnapshot?.removeAllAnimations()
            leavingSnapshot?.removeFromSuperlayer()
            if leavingSnapshot != nil { log("snapshot gone (\(reason))") }
            leavingSnapshot = nil
            snapshotHost = nil
            backdropLayer = nil
            backdrop = nil
            backdropGone = true
        }

        private func restoreNormalPresentation(reason: String) {
            if let (_, level) = values.first(where: { $0.0 == "level" }) { native.setValue(level, forKey: "level") }
            // A launch alpha hold is not a terminal presentation: every exit must be visible.
            native.setValue(1.0, forKey: "alphaValue")
            log("normal presentation restored (\(reason)); level=\(native.value(forKey: "level") ?? "?"), alpha=\(native.value(forKey: "alphaValue") ?? "?")")
        }

        private func adoptRestoredFrame(reason: String) {
            guard normal, let frame = Self.nativeFrame(native), let screens = Self.screenGeometry(),
                  Self.fitsScreens(frame, screens: screens) else { return }
            if !Self.framesAgree(frame, normalFrame) {
                log("accepted post-minimum native frame (\(reason)): \(normalFrame) -> \(frame)")
                normalFrame = frame
            }
        }

        private func restoreValues(keepLevel: Bool, keepInvisible: Bool) {
            // style first, frame last: Catalyst may resize when its decoration is restored.
            for (key, value) in values where !(keepLevel && key == "level") && !(keepInvisible && key == "alphaValue") {
                native.setValue(value, forKey: key)
            }
            restoreNormalFrame(reason: "restore")
            for (view, background, opaque, layerColour) in views {
                view.backgroundColor = background; view.isOpaque = opaque; view.layer.backgroundColor = layerColour
            }
            if let (layer, colour) = nativeLayer { layer.backgroundColor = colour }
            for (button, hidden) in buttons { button.setValue(hidden, forKey: "hidden") }
        }

        private func restoredCoreMatches(keepLevel: Bool, checkFrame: Bool = true) -> Bool {
            logNativeValues(step: "restored core", expected: "saved native values=\(values); expected frame=\(normalFrame), keepLevel=\(keepLevel), checkFrame=\(checkFrame)")
            var differences: [String] = []
            if checkFrame && !Self.framesAgree(rect(native), normalFrame) { differences.append("frame actual=\(String(describing: rect(native))) expected=\(normalFrame)") }
            for (key, saved) in values where ["styleMask", "level", "opaque"].contains(key) {
                let expected: Any = keepLevel && key == "level" ? surfaceLevel : saved
                let actual = native.value(forKey: key) as? NSObject
                if let expected = expected as? NSObject, actual?.isEqual(expected) == true { continue }
                differences.append("\(key) actual=\(String(describing: actual)) expected=\(expected)")
            }
            log("restored core verification: differences=\(differences.isEmpty ? "none" : differences.joined(separator: "; "))")
            return differences.isEmpty
        }

        /// Read every field before evaluating any guard: the old comma-separated guards short-
        /// circuited and discarded the property that caused a live replay to fall back.
        private func logNativeValues(step: String, expected: String = "") {
            let keys = ["styleMask", "level", "opaque", "alphaValue", "collectionBehavior", "backgroundColor",
                        "hasShadow", "titlebarAppearsTransparent", "titleVisibility", "titlebarSeparatorStyle",
                        "ignoresMouseEvents", "isVisible", "isKeyWindow", "minSize", "maxSize", "contentMinSize", "contentMaxSize"]
            let fields = keys.map { "\($0)=\(String(describing: native.value(forKey: $0)))" }.joined(separator: ", ")
            let hidden = buttons.map { String(describing: $0.0.value(forKey: "hidden")) }.joined(separator: ",")
            log("native verification (\(step)): frame=\(String(describing: rect(native))), contentLayoutRect=\(String(describing: Self.appKitRect(native, className: "NSWindow", selector: "contentLayoutRect"))); \(fields); buttonsHidden=[\(hidden)]; scene=\(String(describing: uiWindow?.bounds)); minimum=\(String(describing: uiWindow?.windowScene?.sizeRestrictions?.minimumSize)), maximum=\(String(describing: uiWindow?.windowScene?.sizeRestrictions?.maximumSize)); backdrop=\(String(describing: backdrop.flatMap { rect($0) })); \(expected)")
        }

        private func verifySurface(frame: CGRect, alpha: Double? = nil, step: String) -> Bool {
            logNativeValues(step: step, expected: "expected frame=\(frame), styleMask=0, level=\(surfaceLevel), opaque=0, alpha=\(String(describing: alpha))")
            var differences: [String] = []
            let actualFrame = rect(native)
            if !Self.framesAgree(actualFrame, frame) { differences.append("frame actual=\(String(describing: actualFrame)) expected=\(frame)") }
            for (key, expected) in [("styleMask", 0.0), ("level", surfaceLevel), ("opaque", 0.0)] {
                let actual = number(native, key)
                if actual != expected { differences.append("\(key) actual=\(String(describing: actual)) expected=\(expected)") }
            }
            if let alpha {
                let actual = number(native, "alphaValue")
                if actual.map({ abs($0 - alpha) > 0.002 }) ?? true { differences.append("alpha actual=\(String(describing: actual)) expected=\(alpha)") }
            }
            let actualBackdrop = backdrop.flatMap { rect($0) }
            if !Self.framesAgree(actualBackdrop, frame) { differences.append("backdrop frame actual=\(String(describing: actualBackdrop)) expected=\(frame)") }
            log("surface verification (\(step)): differences=\(differences.isEmpty ? "none" : differences.joined(separator: "; "))")
            return differences.isEmpty
        }

        private func checkAlpha(_ window: NSObject, target: Double, step: String) {
            let actual = number(window, "alphaValue") ?? -1
            log("alpha verification (\(step)): actual=\(actual), expected=\(target)")
            if abs(actual - target) > 0.002 { log("alpha read-back differs (\(step)): wanted=\(target), actual=\(actual); retaining surface") }
        }

        private func restoredValuesMatch(keepLevel: Bool, keepInvisible: Bool) -> Bool {
            logNativeValues(step: "restored all values", expected: "saved native values=\(values); expected frame=\(normalFrame), keepLevel=\(keepLevel), keepInvisible=\(keepInvisible)")
            var differences: [String] = []
            if !Self.framesAgree(rect(native), normalFrame) { differences.append("frame actual=\(String(describing: rect(native))) expected=\(normalFrame)") }
            for (key, saved) in values {
                let expected: Any
                if keepLevel && key == "level" { expected = surfaceLevel }
                else if key == "alphaValue" { expected = keepInvisible ? 0.0 : 1.0 }
                else { expected = saved }
                let actual = native.value(forKey: key) as? NSObject
                if let expected = expected as? NSObject, actual?.isEqual(expected) == true { continue }
                differences.append("\(key) actual=\(String(describing: actual)) expected=\(expected)")
            }
            for (index, button) in buttons.enumerated() {
                let actual = button.0.value(forKey: "hidden") as? Bool
                if actual != button.1 { differences.append("button[\(index)].hidden actual=\(String(describing: actual)) expected=\(button.1)") }
            }
            log("restored all-values verification: differences=\(differences.isEmpty ? "none" : differences.joined(separator: "; "))")
            return differences.isEmpty
        }

        private func fade(_ window: NSObject, to target: Double, duration: Double, easeOut: Bool,
                          completion: @escaping () -> Void = {}) {
            let from = number(window, "alphaValue") ?? 0
            let start = CACurrentMediaTime()
            let id = UUID()
            var loggedAlphaMismatch = false
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window, !self.restored else { return }
                    let t = min(1, (CACurrentMediaTime() - start) / max(duration, 0.001))
                    let eased = easeOut ? 1 - pow(1 - t, 3) : t * t * (3 - 2 * t)
                    let alpha = from + (target - from) * eased
                    window.setValue(alpha, forKey: "alphaValue")
                    if !loggedAlphaMismatch, abs((self.number(window, "alphaValue") ?? -1) - alpha) >= 0.002 {
                        loggedAlphaMismatch = true
                        self.checkAlpha(window, target: alpha, step: "fade; continuing to target")
                    }
                    if t >= 1 {
                        self.timers.removeValue(forKey: id)?.invalidate()
                        self.log("fade reached \(target) in \(CACurrentMediaTime() - start)s")
                        completion()
                    }
                }
            }
            timers[id] = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func cancelFades() {
            timers.values.forEach { $0.invalidate() }; timers.removeAll()
            cancelBackdropFade()
        }
        private func refused(_ reason: String) { restoreNow(reason: reason); failed?() }
        private func number(_ object: NSObject, _ key: String) -> Double? { (object.value(forKey: key) as? NSNumber)?.doubleValue }
        private func rect(_ object: NSObject) -> CGRect? { Self.nativeFrame(object) }
        private func log(_ message: String) { FilmLabOpening.shared.log(message) }
        private static func logRecovery(_ message: String) { FilmLabOpening.shared.log(message) }

        /// Use NSWindow's own implementation for both directions. Catalyst subclasses can expose
        /// scene-scaled geometry through their overrides/KVC before the window is ordered.
        static func nativeFrame(_ object: NSObject) -> CGRect? {
            appKitRect(object, className: "NSWindow", selector: "frame")
        }

        private static func appKitRect(_ object: NSObject, className: String, selector name: String) -> CGRect? {
            let selector = NSSelectorFromString(name)
            guard let cls = NSClassFromString(className), object.isKind(of: cls),
                  let method = class_getInstanceMethod(cls, selector) else { return nil }
            typealias GetRect = @convention(c) (AnyObject, Selector) -> CGRect
            return unsafeBitCast(method_getImplementation(method), to: GetRect.self)(object, selector)
        }

        private static func setFrame(_ object: NSObject, _ frame: CGRect) {
            let selector = NSSelectorFromString("setFrame:display:")
            guard let cls = NSClassFromString("NSWindow"), object.isKind(of: cls),
                  let method = class_getInstanceMethod(cls, selector) else { return }
            typealias SetFrame = @convention(c) (AnyObject, Selector, CGRect, Bool) -> Void
            unsafeBitCast(method_getImplementation(method), to: SetFrame.self)(object, selector, frame, false)
        }

        private static func invalidateFrame(_ native: NSObject, reason: String) {
            let selector = NSSelectorFromString("invalidateRestorableState")
            if native.responds(to: selector) {
                native.perform(selector)
                logRecovery("invalidated restorable state (\(reason)); native frame=\(String(describing: nativeFrame(native)))")
            }
        }

        private func restoreNormalFrame(reason: String) {
            guard let screens = Self.screenGeometry() else {
                log("no screen geometry; retaining recovery key")
                return
            }
            normalFrame = Self.validatedFrame(normalFrame, screens: screens, window: uiWindow, reason: reason)
            if !Self.framesAgree(Self.nativeFrame(native), normalFrame) { Self.setFrame(native, normalFrame) }
            Self.invalidateFrame(native, reason: reason)
        }

        private static func framesAgree(_ a: CGRect?, _ b: CGRect) -> Bool {
            guard let a else { return false }
            return abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
                && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
        }

        private static func makeView(_ name: String, frame: CGRect) -> NSObject? {
            guard let cls = NSClassFromString(name) as? NSObject.Type,
                  let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
                  let method = class_getInstanceMethod(cls, NSSelectorFromString("initWithFrame:")) else { return nil }
            typealias Init = @convention(c) (AnyObject, Selector, CGRect) -> Unmanaged<AnyObject>?
            return unsafeBitCast(method_getImplementation(method), to: Init.self)(allocated, NSSelectorFromString("initWithFrame:"), frame)?.takeRetainedValue() as? NSObject
        }

        private static func makeBackdrop(frame: CGRect, clear: Any, level: Int) -> (window: NSObject, layer: CALayer, snapshotHost: CALayer)? {
            guard let cls = NSClassFromString("NSWindow") as? NSObject.Type,
                  let method = class_getInstanceMethod(cls, NSSelectorFromString("initWithContentRect:styleMask:backing:defer:")),
                  let allocated = cls.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return nil }
            typealias Init = @convention(c) (AnyObject, Selector, CGRect, UInt, UInt, Bool) -> Unmanaged<AnyObject>?
            guard let window = unsafeBitCast(method_getImplementation(method), to: Init.self)(allocated,
                NSSelectorFromString("initWithContentRect:styleMask:backing:defer:"), frame, 0, 2, false)?.takeRetainedValue() as? NSObject else { return nil }
            window.setValue(false, forKey: "releasedWhenClosed")
            window.setValue(2, forKey: "animationBehavior") // NSWindowAnimationBehaviorNone
            var prepared = false
            defer {
                if !prepared { window.perform(NSSelectorFromString("orderOut:"), with: nil) }
            }
            let bounds = CGRect(origin: .zero, size: frame.size)
            guard let root = makeView("NSView", frame: bounds),
                  let container = makeView("NSView", frame: bounds),
                  let blur = makeView("NSVisualEffectView", frame: bounds), let tint = makeView("NSView", frame: bounds) else { return nil }
            root.setValue(true, forKey: "wantsLayer")
            container.setValue(true, forKey: "wantsLayer")
            blur.setValue(0, forKey: "blendingMode") // behindWindow: blur the live desktop, not our own pixels
            blur.setValue(13, forKey: "material")   // hudWindow
            blur.setValue(1, forKey: "state")       // active
            tint.setValue(true, forKey: "wantsLayer")
            guard let layer = tint.value(forKey: "layer") as? CALayer else { return nil }
            layer.backgroundColor = UIColor(red: 14/255, green: 15/255, blue: 17/255, alpha: 0.86).cgColor
            let glow = CAGradientLayer()
            glow.frame = bounds; glow.type = .radial
            glow.startPoint = CGPoint(x: 0.5, y: 0.5); glow.endPoint = CGPoint(x: 1, y: 1)
            glow.colors = [UIColor(red: 232/255, green: 163/255, blue: 61/255, alpha: 0.10).cgColor, UIColor.clear.cgColor]
            layer.addSublayer(glow)
            container.perform(NSSelectorFromString("addSubview:"), with: blur)
            container.perform(NSSelectorFromString("addSubview:"), with: tint)
            root.perform(NSSelectorFromString("addSubview:"), with: container)
            window.setValue(root, forKey: "contentView")
            guard let contentLayer = container.value(forKey: "layer") as? CALayer,
                  let snapshotHost = root.value(forKey: "layer") as? CALayer else { return nil }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            contentLayer.opacity = useBackdropWindowAlphaFallback ? 1 : 0
            CATransaction.commit()
            window.setValue(false, forKey: "opaque"); window.setValue(clear, forKey: "backgroundColor")
            window.setValue(false, forKey: "hasShadow"); window.setValue(true, forKey: "ignoresMouseEvents")
            window.setValue(level, forKey: "level"); window.setValue(337, forKey: "collectionBehavior")
            window.setValue(useBackdropWindowAlphaFallback ? 0.0 : 1.0, forKey: "alphaValue")
            let backdropKeys = ["styleMask", "level", "opaque", "alphaValue", "animationBehavior",
                                "collectionBehavior", "hasShadow", "ignoresMouseEvents"]
            let readback = backdropKeys.map { "\($0)=\(String(describing: window.value(forKey: $0)))" }.joined(separator: ", ")
            logRecovery("backdrop native verification: frame=\(String(describing: nativeFrame(window))); \(readback); expected frame=\(frame), styleMask=0, level=\(level), opaque=false, alpha=\(useBackdropWindowAlphaFallback ? 0 : 1); blur blendingMode=\(String(describing: blur.value(forKey: "blendingMode"))), material=\(String(describing: blur.value(forKey: "material"))), state=\(String(describing: blur.value(forKey: "state")))")
            guard (window.value(forKey: "styleMask") as? Int) == 0,
                  (window.value(forKey: "level") as? Int) == level,
                  (window.value(forKey: "opaque") as? Bool) == false,
                  framesAgree(nativeFrame(window), frame) else { return nil }
            if (window.value(forKey: "alphaValue") as? Double) != (useBackdropWindowAlphaFallback ? 0 : 1)
                || (window.value(forKey: "animationBehavior") as? Int) != 2
                || (window.value(forKey: "collectionBehavior") as? Int) != 337
                || (window.value(forKey: "hasShadow") as? Bool) != false
                || (window.value(forKey: "ignoresMouseEvents") as? Bool) != true
                || (blur.value(forKey: "blendingMode") as? Int) != 0
                || (blur.value(forKey: "material") as? Int) != 13
                || (blur.value(forKey: "state") as? Int) != 1 {
                logRecovery("backdrop decoration/alpha read-back differs; retaining surface")
            }
            prepared = true
            logRecovery("backdrop prepared; container opacity=\(contentLayer.opacity), window alpha=\(window.value(forKey: "alphaValue") ?? "?"); animationBehavior=2; window-alpha fallback=\(useBackdropWindowAlphaFallback)")
            return (window, contentLayer, snapshotHost)
        }

        private struct Screens {
            let mainFrame: CGRect
            let visibleFrame: CGRect
            let frames: [CGRect]
        }

        private static func surfaceFrame(_ screens: Screens) -> CGRect {
            guard let size = boxSize else { return screens.mainFrame }
            // Clamp an oversized check request inside the visible screen; never cover the menu bar.
            return CGRect(x: screens.visibleFrame.minX + 20, y: screens.visibleFrame.minY + 20,
                          width: min(size.width, max(1, screens.visibleFrame.width - 40)),
                          height: min(size.height, max(1, screens.visibleFrame.height - 40)))
        }

        private static func screenGeometry() -> Screens? {
            guard let cls = NSClassFromString("NSScreen") as? NSObject.Type,
                  let main = cls.value(forKey: "mainScreen") as? NSObject,
                  let mainFrame = appKitRect(main, className: "NSScreen", selector: "frame"),
                  let visible = appKitRect(main, className: "NSScreen", selector: "visibleFrame"),
                  finiteRect(mainFrame), finiteRect(visible),
                  let all = cls.value(forKey: "screens") as? [NSObject] else { return nil }
            let frames = all.compactMap { appKitRect($0, className: "NSScreen", selector: "frame") }.filter { finiteRect($0) }
            guard !frames.isEmpty else { return nil }
            return Screens(mainFrame: mainFrame, visibleFrame: visible, frames: frames)
        }

        private static func finiteRect(_ frame: CGRect) -> Bool {
            [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
                && frame.width > 0 && frame.height > 0
        }

        /// Subtract each screen from the remaining area. A bounding-box union would admit windows
        /// in the empty gap of an L-shaped display arrangement; spanning adjacent displays is valid.
        private static func fitsScreens(_ frame: CGRect, screens: Screens) -> Bool {
            guard finiteRect(frame), frame.width <= screens.visibleFrame.width + 0.5,
                  frame.height <= screens.visibleFrame.height + 0.5 else { return false }
            var uncovered = [frame]
            for screen in screens.frames {
                let cover = screen.insetBy(dx: -0.25, dy: -0.25)
                uncovered = uncovered.flatMap { part -> [CGRect] in
                    let intersection = part.intersection(cover)
                    guard !intersection.isNull, !intersection.isEmpty else { return [part] }
                    return [
                        CGRect(x: part.minX, y: part.minY, width: part.width, height: intersection.minY - part.minY),
                        CGRect(x: part.minX, y: intersection.maxY, width: part.width, height: part.maxY - intersection.maxY),
                        CGRect(x: part.minX, y: intersection.minY, width: intersection.minX - part.minX, height: intersection.height),
                        CGRect(x: intersection.maxX, y: intersection.minY, width: part.maxX - intersection.maxX, height: intersection.height)
                    ].filter { $0.width > 0 && $0.height > 0 }
                }
                if uncovered.isEmpty { return true }
            }
            return false
        }

        private static func saneFrame(window: UIWindow?, screens: Screens) -> CGRect {
            // The untouched scaled-Catalyst launch measured by welcome6 is a 1376x998 scene,
            // about 1059x768 native points. Never infer this default from a possibly poisoned frame.
            let minimum = window?.windowScene?.sizeRestrictions?.minimumSize ?? MacWindow.minimumSize
            let scale = MacMetric.scale
            let sceneWidth = minimum.width.isFinite ? max(MacWindow.minimumSize.width, minimum.width) : MacWindow.minimumSize.width
            let sceneHeight = minimum.height.isFinite ? max(MacWindow.minimumSize.height, minimum.height) : MacWindow.minimumSize.height
            let size = CGSize(width: min(screens.visibleFrame.width, (max(1376, sceneWidth) * scale).rounded()),
                              height: min(screens.visibleFrame.height, (max(998, sceneHeight) * scale).rounded()))
            return CGRect(x: screens.visibleFrame.midX - size.width / 2,
                          y: screens.visibleFrame.midY - size.height / 2, width: size.width, height: size.height)
        }

        private static func validatedFrame(_ frame: CGRect, screens: Screens, window: UIWindow?, reason: String) -> CGRect {
            guard fitsScreens(frame, screens: screens) else {
                let fallback = saneFrame(window: window, screens: screens)
                logRecovery("refused invalid normal frame (\(reason)): \(frame); main visibleFrame=\(screens.visibleFrame); using sane native default \(fallback)")
                return fallback
            }
            return frame
        }

        private static func saveRecoveryFrame(_ frame: CGRect) {
            // Version and units travel in one defaults value: legacy arrays may contain scene points
            // and can fit inside a screen, so geometry validation alone cannot make them trustworthy.
            let record: [String: Any] = ["version": 2, "units": "AppKit.points.bottomLeft",
                "rect": [Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height)]]
            UserDefaults.standard.set(record, forKey: normalFrameKey)
        }

        /// Runs once the real window is visible and stable, on EVERY launch, including opening-off.
        /// The probe waits for the resulting geometry to settle again before acquiring a surface.
        static func recoverIfNeeded(window: UIWindow) -> Bool {
            guard let native = nativeWindow(for: window), let screens = screenGeometry(),
                  let current = nativeFrame(native) else { return false }
            if let saved = UserDefaults.standard.object(forKey: normalFrameKey) {
                let target: CGRect
                if let record = saved as? [String: Any], record["version"] as? Int == 2,
                   record["units"] as? String == "AppKit.points.bottomLeft",
                   let a = record["rect"] as? [Double], a.count == 4 {
                    target = validatedFrame(CGRect(x: a[0], y: a[1], width: a[2], height: a[3]),
                                            screens: screens, window: window, reason: "recovery")
                } else {
                    target = saneFrame(window: window, screens: screens)
                    logRecovery("refused legacy/untagged saved normal frame \(saved); using sane native default \(target)")
                }
                setFrame(native, target)
                invalidateFrame(native, reason: "recovery")
                guard framesAgree(nativeFrame(native), target) else {
                    logRecovery("normal frame recovery read-back differs; keeping recovery key")
                    return false
                }
                UserDefaults.standard.removeObject(forKey: normalFrameKey)
                logRecovery("recovered saved normal frame \(target) AppKit points, bottom-left; UIKit scene size=\(window.bounds.size)")
                return true
            }
            if !fitsScreens(current, screens: screens) {
                let target = saneFrame(window: window, screens: screens)
                setFrame(native, target)
                invalidateFrame(native, reason: "launch heal")
                guard framesAgree(nativeFrame(native), target) else {
                    logRecovery("oversized window heal read-back differs; will retry")
                    return false
                }
                logRecovery("healed oversized window frame: \(current) -> \(target) AppKit points, bottom-left; UIKit scene size=\(window.bounds.size)")
            }
            return true
        }

        static func normalFrameFitsScreens(_ native: NSObject) -> Bool {
            guard let frame = nativeFrame(native), let screens = screenGeometry() else { return false }
            return fitsScreens(frame, screens: screens)
        }

        static func frameMatchesScene(_ native: NSObject, window: UIWindow) -> Bool {
            guard let frame = nativeFrame(native), finiteRect(frame), window.bounds.width > 0,
                  let content = appKitRect(native, className: "NSWindow", selector: "contentLayoutRect"),
                  content.width > 0, abs(content.width - frame.width) < 2 else { return false }
            // Check the *content* width, not a titlebar-inclusive height, against the UIKit scene.
            return abs(content.width / window.bounds.width / MacMetric.scale - 1) < 0.02
        }

        static func nativeWindow(for window: UIWindow, includeUnordered: Bool = false) -> NSObject? {
            guard let cls = NSClassFromString("NSApplication") as? NSObject.Type,
                  let app = cls.value(forKey: "sharedApplication") as? NSObject,
                  let windows = app.value(forKey: "windows") as? [NSObject],
                  let windowClass = NSClassFromString("NSWindow") else { return nil }
            // Unordered windows may be used ONLY for an alpha hold. Geometry capture/heal still
            // requires the ordered, sized native window and the probe's stability checks.
            let panelClass = NSClassFromString("NSPanel")
            let visible = windows.filter { candidate in
                if let panelClass, candidate.isKind(of: panelClass) { return false }
                guard candidate.isKind(of: windowClass), candidate.value(forKey: "parentWindow") == nil,
                      candidate.value(forKey: "sheetParent") == nil else { return false }
                if includeUnordered { return true }
                return (candidate.value(forKey: "isVisible") as? Bool) == true
                    && ((candidate.value(forKey: "windowNumber") as? Int) ?? 0) > 0
                    && nativeFrame(candidate).map { finiteRect($0) } == true
            }
            let matching = visible.filter { frameMatchesScene($0, window: window) }
            if matching.count == 1 { return matching.first }
            // A sole oversized main window must still be identifiable so launch healing can fix it
            // before asking its scene to agree. Never guess among several unrelated windows.
            return visible.count == 1 ? visible.first : nil
        }
    }
}
