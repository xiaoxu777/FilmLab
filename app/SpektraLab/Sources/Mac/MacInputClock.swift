//  MacInputClock.swift — when the window last had input: a click, a key, a wheel's turn, a pointer's move.
//
//  One local monitor of the app's events (`NSEvent`, reached through the Objective-C runtime as `MacScrollMonitor`
//  reaches it: Catalyst links AppKit but its headers are not ours), never consuming any. It keeps a time and nothing
//  else. Who asks: `OpenFrameSession.writeEditAtRest`, which tells the library of a tap of 个性化's only once the hand
//  has left the window alone for half a second — that write is a pass over the whole page, 93-152 ms, and landed
//  ~1 s after the last tap whatever the hand was doing (FilmLab, 2026-12-26: a scroll or the next switch could meet it).
//  Where the monitor cannot be made the clock reads "long ago", and the write goes at its rest as before.
//  Mac only, `#if targetEnvironment(macCatalyst)`.

#if targetEnvironment(macCatalyst)
import Foundation
import ObjectiveC
import QuartzCore

@MainActor
final class MacInputClock {
    static let shared = MacInputClock()

    private var monitor: AnyObject?
    private var tried = false
    private var last: CFTimeInterval = 0
    /// Events seen, for a check to read.
    private(set) var count = 0

    /// Seconds since the window last had input; a long time where there has been none, or no monitor.
    var sinceLastInput: Double {
        install()
        return last == 0 ? .greatestFiniteMagnitude : CACurrentMediaTime() - last
    }

    /// A check's own input (`tools`: no event reaches a parked window).
    func noteInput() { last = CACurrentMediaTime(); count += 1 }

    private func install() {
        guard !tried else { return }
        tried = true
        guard let cls: AnyClass = NSClassFromString("NSEvent"),
              let method = class_getClassMethod(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")) else { return }
        typealias Add = @convention(c) (AnyClass, Selector, UInt64, @escaping @convention(block) (AnyObject) -> AnyObject?) -> AnyObject?
        let add = unsafeBitCast(method_getImplementation(method), to: Add.self)
        let block: @convention(block) (AnyObject) -> AnyObject? = { event in
            MainActor.assumeIsolated { MacInputClock.shared.noteInput() }
            return event
        }
        // NSEventMask: left and right mouse down and up (1-4), mouse moved (5), dragged (6, 7), key down (10),
        // scroll wheel (22), other mouse down, up, dragged (25-27), magnify (30).
        let mask: UInt64 = (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5) | (1 << 6) | (1 << 7) | (1 << 10)
            | (1 << 22) | (1 << 25) | (1 << 26) | (1 << 27) | (1 << 30)
        monitor = add(cls, NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:"), mask, block)
    }
}
#endif
