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
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.titlebar?.titleVisibility = .hidden
        }
    }

    /// Every window of the app, as it appears and as the interface scale changes (`RootView`). From 2026-10-24
    /// the least size grows with the develop page's scale past the old page's (InterfaceScale.swift: 80 %), so
    /// the page has the room it had; never past nine tenths of the display, where a window must still fit.
    @MainActor static func applyMinimumSize() {
        let f = max(1, InterfaceScale.current(.padPoints))
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            let screen = scene.screen.bounds.size
            scene.sizeRestrictions?.minimumSize = CGSize(width: min(minimumSize.width * f, screen.width * 0.9),
                                                         height: min(minimumSize.height * f, screen.height * 0.9))
        }
    }
}

extension MacWindow {
    /// A lease on one existing Catalyst window, only for the named first launch. In particular, no
    /// styleMask, frame, level or scene size is changed: hiding the decoration must not resize the page.
    /// AppKit's public properties are reached through the same runtime bridge as MacDisplay/NSEvent.
    @MainActor final class GreetingWindow {
        private let native: NSObject
        private let values: [(String, Any)]
        private let buttons: [(NSObject, Bool)]
        private var views: [(UIView, UIColor?, Bool, CGColor?)] = []
        private var nativeLayer: (CALayer, CGColor?)?
        private var monitor: AnyObject?
        private var restored = false
        private var chromeRestored = false
        private var shadow = false
        private var hiddenApps: [NSObject] = []
        private var termination: NSObjectProtocol?
        private var appsRestored = false
        private var managedApps = false
        private var openingStarted = false

        init?(window: UIWindow, probe: UIView, skip: @escaping @MainActor () -> Void) {
            guard let native = Self.nativeWindow(for: window) else { return nil }
            self.native = native
            // Establish the existing ordinary policy before snapshotting it (RootView also calls this).
            window.windowScene?.titlebar?.titleVisibility = .hidden
            let keys = ["opaque", "backgroundColor", "hasShadow", "titlebarAppearsTransparent", "titleVisibility",
                        "titlebarSeparatorStyle"]
            let getters = ["isOpaque", "backgroundColor", "hasShadow", "titlebarAppearsTransparent", "titleVisibility",
                           "titlebarSeparatorStyle"]
            let setters = ["setOpaque:", "setBackgroundColor:", "setHasShadow:", "setTitlebarAppearsTransparent:",
                           "setTitleVisibility:", "setTitlebarSeparatorStyle:"]
            guard (getters + setters + ["standardWindowButton:"]).allSatisfy({ native.responds(to: NSSelectorFromString($0)) }),
                  let colour = NSClassFromString("NSColor") as? NSObject.Type,
                  let clear = colour.value(forKey: "clearColor") else {
                // A full-window greeting would conceal a broken bridge. There is deliberately no such fallback.
                preconditionFailure("FilmLab's windowless greeting requires the native transparent-window bridge")
            }
            values = keys.map { ($0, native.value(forKey: $0)!) }
            let frame = (native.value(forKey: "frame") as? NSValue)?.cgRectValue
            let selector = NSSelectorFromString("standardWindowButton:")
            guard let method = class_getInstanceMethod(type(of: native), selector) else {
                preconditionFailure("NSWindow has no standardWindowButton:")
            }
            typealias Button = @convention(c) (AnyObject, Selector, UInt) -> Unmanaged<AnyObject>?
            let button = unsafeBitCast(method_getImplementation(method), to: Button.self)
            buttons = (0..<3).compactMap { number in
                guard let view = button(native, selector, UInt(number))?.takeUnretainedValue() as? NSObject else { return nil }
                return (view, (view.value(forKey: "hidden") as? Bool) ?? false)
            }

            // UIKit's hosting/root ancestors can paint even when the SwiftUI root is clear. Keep each
            // actual value, including nil, rather than guessing what the ordinary app's background is.
            var view: UIView? = probe.superview
            while let v = view {
                views.append((v, v.backgroundColor, v.isOpaque, v.layer.backgroundColor))
                v.backgroundColor = .clear
                v.isOpaque = false
                v.layer.backgroundColor = UIColor.clear.cgColor
                view = v.superview
            }
            if !views.contains(where: { $0.0 === window }) {
                views.append((window, window.backgroundColor, window.isOpaque, window.layer.backgroundColor))
                window.backgroundColor = .clear
                window.isOpaque = false
                window.layer.backgroundColor = UIColor.clear.cgColor
            }
            if let content = native.value(forKey: "contentView") as? NSObject,
               let layer = content.value(forKey: "layer") as? CALayer {
                nativeLayer = (layer, layer.backgroundColor)
                layer.backgroundColor = UIColor.clear.cgColor
            }
            native.setValue(false, forKey: "opaque")
            native.setValue(clear, forKey: "backgroundColor")
            native.setValue(false, forKey: "hasShadow")
            native.setValue(true, forKey: "titlebarAppearsTransparent")
            native.setValue(1, forKey: "titleVisibility")       // NSWindowTitleHidden
            native.setValue(1, forKey: "titlebarSeparatorStyle") // NSTitlebarSeparatorStyleNone
            buttons.forEach { $0.0.setValue(true, forKey: "hidden") }
            // This check is on the actual native values, not UIKit's proxy. Do not continue a fake
            // transparent phase if a Catalyst version rejects the setters.
            guard (native.value(forKey: "opaque") as? Bool) == false,
                  (native.value(forKey: "hasShadow") as? Bool) == false,
                  ((native.value(forKey: "backgroundColor") as? NSObject)?.value(forKey: "alphaComponent") as? Double) == 0,
                  (native.value(forKey: "titlebarAppearsTransparent") as? Bool) == true,
                  buttons.allSatisfy({ ($0.0.value(forKey: "hidden") as? Bool) == true }),
                  (native.value(forKey: "frame") as? NSValue)?.cgRectValue == frame else {
                restore()
                preconditionFailure("Catalyst refused a clear greeting window; no fallback is provided")
            }
            installMonitor(skip: skip)
        }

        func beginOpening(hideOtherApps: Bool) {
            guard !restored, !openingStarted else { return }
            openingStarted = true
            if hideOtherApps { hideApps() }
            activateGreeting()
        }

        func apply(ground: Double, ordinary: Bool) {
            guard !restored else { return }
            if ordinary {
                restoreChrome()
            } else if !chromeRestored {
                let wanted = ground > 0 && (values.first { $0.0 == "hasShadow" }?.1 as? Bool) == true
                if wanted != shadow { native.setValue(wanted, forKey: "hasShadow"); shadow = wanted }
            }
        }

        private func restoreChrome() {
            guard !chromeRestored else { return }
            chromeRestored = true
            // Restore the ground and title-bar policy before returning the buttons, which arrive last.
            for (key, value) in values { native.setValue(value, forKey: key) }
            for (view, background, opaque, layerColour) in views {
                view.backgroundColor = background
                view.isOpaque = opaque
                view.layer.backgroundColor = layerColour
            }
            if let (layer, colour) = nativeLayer { layer.backgroundColor = colour }
            for (button, hidden) in buttons { button.setValue(hidden, forKey: "hidden") }
        }

        func restore(reason: String = "restored") {
            guard !restored else { return }
            restoreChrome()
            unhideApps(reason: reason)
            if let monitor, let cls = NSClassFromString("NSEvent") as? NSObject.Type {
                cls.perform(NSSelectorFromString("removeMonitor:"), with: monitor)
            }
            monitor = nil
            restored = true
        }

        private func hideApps() {
            guard let cls = NSClassFromString("NSWorkspace") as? NSObject.Type,
                  let workspace = cls.value(forKey: "sharedWorkspace") as? NSObject,
                  let running = workspace.value(forKey: "runningApplications") as? [NSObject] else { return }
            managedApps = true
            // Subscribe before the first hide. Only previously visible regular apps belong to this run;
            // pre-hidden apps and background agents are never restored.
            termination = NotificationCenter.default.addObserver(forName: NSNotification.Name("NSApplicationWillTerminateNotification"),
                                                                  object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restore(reason: "termination") }
            }
            for app in running {
                guard (app.value(forKey: "activationPolicy") as? Int) == 0,
                      (app.value(forKey: "hidden") as? Bool) == false,
                      let pid = app.value(forKey: "processIdentifier") as? Int,
                      pid != Int(ProcessInfo.processInfo.processIdentifier) else { continue }
                // hide and unhide answer false even when they work (seen on macOS 27), so remember every
                // app we asked: trusting the answer left them all hidden for good.
                hiddenApps.append(app)
                Self.appAction(app, "hide")
            }
            FileHandle.standardError.write(Data("FilmLabGreeting: hid \(hiddenApps.count) apps\n".utf8))
        }

        private func unhideApps(reason: String) {
            guard managedApps, !appsRestored else { return }
            appsRestored = true
            // NSRunningApplication.unhide does not activate; order our own window last as well.
            let count = hiddenApps.count
            for app in hiddenApps { Self.appAction(app, "unhide") }
            hiddenApps.removeAll()
            if let termination { NotificationCenter.default.removeObserver(termination) }
            termination = nil
            activateGreeting()
            FileHandle.standardError.write(Data("FilmLabGreeting: unhid \(count) apps (\(reason))\n".utf8))
        }

        private static func appAction(_ app: NSObject, _ action: String) {
            let selector = NSSelectorFromString(action)
            guard let method = class_getInstanceMethod(type(of: app), selector) else { return }
            typealias Action = @convention(c) (AnyObject, Selector) -> Bool
            _ = unsafeBitCast(method_getImplementation(method), to: Action.self)(app, selector)
        }

        private func activateGreeting() {
            guard let cls = NSClassFromString("NSApplication") as? NSObject.Type,
                  let app = cls.value(forKey: "sharedApplication") as? NSObject else { return }
            let selector = NSSelectorFromString("activateIgnoringOtherApps:")
            if let method = class_getInstanceMethod(type(of: app), selector) {
                typealias Activate = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(method_getImplementation(method), to: Activate.self)(app, selector, true)
            }
            native.perform(NSSelectorFromString("makeKeyAndOrderFront:"), with: nil)
        }

        private func installMonitor(skip: @escaping @MainActor () -> Void) {
            guard let cls: AnyClass = NSClassFromString("NSEvent"),
                  let method = class_getClassMethod(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")) else {
                restore()
                preconditionFailure("The windowless greeting requires NSEvent's local key/click monitor")
            }
            typealias Add = @convention(c) (AnyClass, Selector, UInt64, @escaping @convention(block) (AnyObject) -> AnyObject?) -> AnyObject?
            let add = unsafeBitCast(method_getImplementation(method), to: Add.self)
            let block: @convention(block) (AnyObject) -> AnyObject? = { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, !self.restored, let event = event as? NSObject else { return event }
                    let eventWindow = event.value(forKey: "window") as? NSObject
                    let key = (self.native.value(forKey: "isKeyWindow") as? Bool) == true
                    guard eventWindow === self.native || (eventWindow == nil && key) else { return event }
                    let type = (event.value(forKey: "type") as? Int) ?? -1
                    FileHandle.standardError.write(Data("FilmLabGreeting: skipped by event type \(type)\n".utf8))
                    self.restore(reason: "skip")
                    skip()
                    return nil // Consume it before a menu or the page can interpret the same input.
                }
            }
            // left/right/other mouse down and key down (NSEventMask). Not flagsChanged (1 << 12): macOS
            // posts one when the app is activated at launch, which skipped the whole opening (2026-11-29).
            let mask: UInt64 = (1 << 1) | (1 << 3) | (1 << 25) | (1 << 10)
            monitor = add(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:"), mask, block)
            if monitor == nil {
                restore()
                preconditionFailure("Could not install the greeting's skip monitor")
            }
        }

        private static func nativeWindow(for window: UIWindow) -> NSObject? {
            if let shown = MacDisplay.nsWindow(for: window) { return shown }
            // Before the first display: MacDisplay's normal lookup deliberately filters out unordered
            // windows. Match the same scene scale here, without ordering or changing any window.
            guard let cls = NSClassFromString("NSApplication") as? NSObject.Type,
                  let app = cls.value(forKey: "sharedApplication") as? NSObject,
                  let windows = app.value(forKey: "windows") as? [NSObject], window.bounds.width > 0 else { return nil }
            let matches = windows.filter {
                guard let rect = ($0.value(forKey: "contentLayoutRect") as? NSValue)?.cgRectValue else { return false }
                return abs(rect.width / window.bounds.width / MacMetric.scale - 1) < 0.05
            }
            return matches.count == 1 ? matches.first : nil
        }
    }
}
