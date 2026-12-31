//  MacEdgeStaleCheck.swift — whether what a check reads off its window is what the page has (`edge_crop_check.sh --stale N`).
//
//  2026-12-28: 个性化 was read with the picture of the crop before it, laid out as it had been to the pixel, while the page's
//  own state was the new one and the files were right; 2 runs of 14, which did not say whether the window was in sight.
//  The same can be had at will by taking the window off the screen: what is cut out of it then can be what it last showed,
//  and shown again, with nothing touched, it is the page's picture within a second. With only its corner covered it was
//  wrong in one run (2 of 6) and right in others. In sight it was never wrong. So those two are most likely the reading's
//  own, and a reading taken with the window out of sight makes the run NOT RUN (`MacEdgeCropCheck.covered`).
//
//  Here the page goes between two pictures with the window parked, with its corner covered, and off the screen, each time
//  brought back and read before anything is touched: those must be right. The readings out of sight are only said.

#if DEBUG && targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

extension MacEdgeCropCheck {
    @MainActor private final class Ticks: NSObject {
        var count = 0
        private var link: CADisplayLink?
        override init() { super.init(); link = CADisplayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common) }
        @objc private func tick() { count += 1 }
        func stop() { link?.invalidate() }
    }

    private static func frame(_ w: NSObject) -> CGRect { (w.value(forKey: "frame") as? NSValue)?.cgRectValue ?? .zero }
    private static func put(_ w: NSObject, _ r: CGRect) {
        let sel = NSSelectorFromString("setFrame:display:")
        typealias Fn = @convention(c) (NSObject, Selector, CGRect, Bool) -> Void
        unsafeBitCast(w.method(for: sel), to: Fn.self)(w, sel, r, false)
    }

    /// A small black window over the piece of this one that is on the screen: covered as another copy's window covers it.
    private static func cover(_ r: CGRect) -> NSObject? {
        guard let made = (NSClassFromString("NSWindow") as? NSObject.Type)?.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject else { return nil }
        let sel = NSSelectorFromString("initWithContentRect:styleMask:backing:defer:")
        typealias Make = @convention(c) (NSObject, Selector, CGRect, UInt, UInt, Bool) -> NSObject
        let w = unsafeBitCast(made.method(for: sel), to: Make.self)(made, sel, r, 0, 2, false)
        w.setValue(false, forKey: "releasedWhenClosed")
        w.setValue((NSClassFromString("NSColor") as? NSObject.Type)?.value(forKey: "blackColor"), forKey: "backgroundColor")
        w.setValue(3, forKey: "level")
        w.setValue(true, forKey: "ignoresMouseEvents")
        w.perform(NSSelectorFromString("orderFrontRegardless"))
        return w
    }

    static func stale(_ m: AppServices, _ id: UUID, rounds: Int, keep: (CGImage?, String) -> Void) async -> [String] {
        guard let s = await MacMasksCheck.develop(m, id), let w = native() else { return ["the photograph opens, in a window"] }
        await mode(m, s, .personalize)
        func visible() -> Bool { seen(w) }
        func pose(_ second: Bool) async {
            s.change { e in
                e.geometry = .default; e.printCrop = .default; e.filmEdge = FilmEdgeSettings(); e.frameSeed = 99
                e.setAppliesFilm(!second)
                if !second { e.geometry.crop = CropRect(x: 0.2, y: 0.1, width: 0.7, height: 0.8); e.geometry.flipH = true }
            }
            s.change { $0.printCrop.crop = second ? CropRect(x: 0.2, y: 0.25, width: 0.45, height: 0.45) : CropRect(x: 0.3, y: 0.25, width: 0.4, height: 0.5) }
            await settle(m, s)
        }
        guard await MacMasksCheck.until(5, every: 100, { visible() }) else { covered += 1; return [] }
        var good: [CGImage?] = []
        for second in [false, true] { await pose(second); good.append(canvasPicture(id)) }
        guard let a = good[0], let b = good[1], !Match(a, in: b).found else { return ["two pictures that differ"] }
        keep(a, "A"); keep(b, "B")
        let home = frame(w), ticks = Ticks()
        var wrong: [String: Int] = [:]
        /// What the window has now against what the page should have; `place` counts it.
        func read(_ place: String, _ n: Int, second: Bool) async -> Bool {
            let before = ticks.count
            await MacMasksCheck.pause(0.5)
            let given = ticks.count - before, seen = canvasPicture(id), r = seen.map { Match($0, in: second ? b : a) }
            let right = r.map { $0.found && $0.worst <= 2 } ?? false
            if !right { wrong[place, default: 0] += 1; keep(seen, "\(place)-\(n)") }
            print("\(tag): \(place) \(n): \(right ? "the page's picture" : "NOT the page's picture") · system says visible \(visible()) · \(given) display frames in half a second · catching up \(s.isCatchingUp)")
            return right
        }
        for n in 0..<rounds * 2 { await pose(n % 2 == 1); _ = await read("parked", n, second: n % 2 == 1) }
        // Covered, changed, uncovered: the window shown again with nothing touched on the page.
        // Kept covered for some twenty seconds each time: four or five seconds of it never showed anything (0 of 6).
        for n in 0..<rounds {
            let second = false
            let lid = cover(CGRect(x: home.minX - 20, y: home.maxY - 40, width: 60, height: 60))
            let hidden = await MacMasksCheck.until(4) { !visible() }
            for k in 0..<5 {
                await pose(k % 2 == 1)
                _ = await read(hidden ? "covered" : "covered (the system had it visible)", n * 10 + k, second: k % 2 == 1)
            }
            _ = lid?.perform(NSSelectorFromString("orderOut:"), with: nil)
            _ = lid?.perform(NSSelectorFromString("close"))
            w.perform(NSSelectorFromString("orderFrontRegardless"))
            let start = Date(), back = await MacMasksCheck.until(6) { visible() }
            print("\(tag): uncovered \(n): visible again \(back) after \(String(format: "%.1f", -start.timeIntervalSinceNow)) s")
            _ = await read(back ? "uncovered" : "uncovered (the system had it covered)", n, second: second)
        }
        // Off the screen altogether, as on another desktop: changed there, and shown again with nothing touched.
        for n in 0..<rounds * 2 {
            w.perform(NSSelectorFromString("orderOut:"), with: nil)
            _ = await MacMasksCheck.until(4) { !visible() }
            for k in 0..<(2 + n % 2) {
                await pose((n + k) % 2 == 1)
                _ = await read("away", n * 10 + k, second: (n + k) % 2 == 1)
            }
            let second = (n + 1 + n % 2) % 2 == 1
            // AppKit brings a window it orders in wholly onto the screen: seen through until it is parked again.
            w.setValue(0.0, forKey: "alphaValue")
            w.perform(NSSelectorFromString("orderFrontRegardless"))
            put(w, home)
            w.setValue(1.0, forKey: "alphaValue")
            let start = Date(), back = await MacMasksCheck.until(6) { visible() }
            print("\(tag): back \(n): visible again \(back) after \(String(format: "%.1f", -start.timeIntervalSinceNow)) s, scene \(UIApplication.shared.connectedScenes.map { $0.activationState.rawValue })")
            _ = await read("back", n, second: second)
        }
        ticks.stop()
        covered = 0     // out of sight on purpose, here
        print("\(tag): NOTE wrong readings: \(wrong), of \(rounds * 2) parked, \(rounds * 5) covered, \(rounds) uncovered, \(rounds * 5) away, \(rounds * 2) back")
        return ["parked", "uncovered", "back"].filter { wrong[$0, default: 0] > 0 }.map { "read \($0)" }
    }
}
#endif
