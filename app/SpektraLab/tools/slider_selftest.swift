// slider_selftest.swift — the slider's arithmetic (Sources/DesignSystem/SliderMapping.swift), 2026-11-11.
//
// A user, forwarded by the owner: "滑块有时不太准" — the slider is sometimes not where the pointer is. The knob
// must be where the pointer puts it: a press on the knob takes it where it was pressed, a press on the track
// brings it to the pointer, and after either it follows the pointer point for point, held at the ends, on the
// step, and at rest where the control has a detent.
//
//   swiftc -O -parse-as-library Sources/Model/Format.swift Sources/Model/Localization.swift \
//     Sources/DesignSystem/SliderMapping.swift tools/slider_selftest.swift -o build/tools/slider_selftest

import CoreGraphics
import Foundation

@main struct SliderCheck {
    static func main() {
        var passed = 0, failed = 0
        func check(_ ok: Bool, _ name: String) {
            if ok { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
        }
        func near(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { abs(a - b) <= tol }

        // Brightness's shape: −100…100 on a 200 pt track, continuous, a detent at 0.
        let m = SliderMapping(range: -100...100, width: 200, rest: 0, step: nil, detentAtRest: true)

        // The knob at 40 (x = 140). A press 3 pt right of its middle takes it there: nothing jumps.
        let onKnob = m.begin(at: 143, value: 40)
        check(near(m.value(onKnob, at: 143), 40), "a press on the knob leaves the value as it was")
        // …and it follows the pointer point for point, keeping the 3 pt where it was taken.
        check(near(Double(m.x(m.value(onKnob, at: 173))), 170, 1e-6), "a knob taken follows the pointer 1:1")
        check(near(Double(m.x(m.value(onKnob, at: 63))), 60, 1e-6), "…both ways")

        // A press on the track, 100 pt from the knob: the knob comes to the pointer.
        let onTrack = m.begin(at: 40, value: 40)
        check(near(m.value(onTrack, at: 40), -60), "a press on the track puts the knob under the pointer")
        // …and stays under it as the pointer moves (absolute, not relative to the press).
        for x in stride(from: 40.0, through: 190.0, by: 15.0) where abs(x - 100) > 2.5 {   // the detent's band aside
            let v = m.value(onTrack, at: CGFloat(x))
            check(near(Double(m.x(v)), x, 1e-6), "the knob is under the pointer at x = \(x)")
        }

        // The ends hold, and the knob is back under the pointer the moment the pointer is back on the track.
        check(near(m.value(onTrack, at: 260), 100), "past the right end: the top of the range")
        check(near(m.value(onTrack, at: -80), -100), "past the left end: the bottom of the range")
        check(near(Double(m.x(m.value(onTrack, at: 180))), 180, 1e-6), "back from past the end: under the pointer again")

        // A press just outside the knob is a press on the track; just inside, the knob.
        check(near(m.value(m.begin(at: 140 + SliderMapping.grabHalfWidth + 1, value: 40), at: 140 + SliderMapping.grabHalfWidth + 1),
                   m.raw(140 + SliderMapping.grabHalfWidth + 1)), "a press just past the knob's edge moves the knob there")
        check(near(m.value(m.begin(at: 140 + SliderMapping.grabHalfWidth - 1, value: 40), at: 140 + SliderMapping.grabHalfWidth - 1), 40),
              "a press just inside the knob's edge keeps the value")

        // The detent at rest: within 1.2 % of the span the value is held at 0.
        check(m.value(onTrack, at: 101.5) == 0, "within the detent: rest")
        check(m.value(onTrack, at: 105) > 0, "past the detent: not rest")

        // A stepped control (柔光镜 强度: −3…1, step 1, five detents across 200 pt).
        let s = SliderMapping(range: -3...1, width: 200, rest: -1, step: 1, detentAtRest: true)
        let sDrag = s.begin(at: 10, value: -1)                       // on the track, far left of the knob at x 100
        check(s.value(sDrag, at: 10) == -3, "a stepped press on the track: the step under the pointer")
        check(s.value(sDrag, at: 160) == 0, "a stepped drag lands on the step nearest the pointer")
        check(s.value(sDrag, at: 199) == 1, "…and on the last step at the end")

        // The knob's own x for a value, and the value for an x, agree.
        for v in stride(from: -100.0, through: 100.0, by: 12.5) {
            check(near(m.raw(m.x(v)), v, 1e-9), "x and raw agree at \(v)")
        }

        // The number box's drag.
        var sc = SliderScrub(at: 50, value: 10)                      // Brightness: 200 over 300 pt, so 2/3 a point
        check(near(sc.value(at: 80, factor: 1, m), 30), "a scrub of 30 pt moves 20 at the normal rate")
        check(near(sc.value(at: 80, factor: 5, m), 30), "a change of rate takes up where the value is: no jump")
        check(near(sc.value(at: 83, factor: 5, m), 40), "⇧: five times the rate")
        check(near(sc.value(at: 83, factor: 0.1, m), 40), "…and back to ⌥: no jump")
        check(near(sc.value(at: 98, factor: 0.1, m), 41), "⌥: a tenth of the rate")
        var top = SliderScrub(at: 0, value: 90)
        check(top.value(at: 400, factor: 1, m) == 100, "held at the top")
        check(near(top.value(at: 397, factor: 1, m), 98), "coming back from past the top moves the value at once")
        var st = SliderScrub(at: 0, value: -1)                       // the soft filter: −3…1, step 1
        check(st.value(at: 30, factor: 1, s) == -1, "a stepped scrub stays on the step until it reaches the next")
        check(st.value(at: 60, factor: 1, s) == 0, "…then lands on it")
        check(st.value(at: -999, factor: 1, s) == -3, "…and is held at the bottom")
        // ↑ / ↓.
        check(near(SliderScrub.keyStep(10, up: true, shift: false, option: false, m), 12), "↑: one step (a 100th of ±100: 2)")
        check(near(SliderScrub.keyStep(10, up: false, shift: true, option: false, m), -10), "⇧↓: ten")
        check(near(SliderScrub.keyStep(10, up: true, shift: false, option: true, m), 10.2), "⌥↑: a tenth")
        check(near(SliderScrub.keyStep(99.5, up: true, shift: true, option: false, m), 100), "held at the top")
        let b = SliderMapping(range: -50...50, width: 200)
        check(near(SliderScrub.keyStep(25, up: true, shift: false, option: false, b), 26), "Brightness's ±50: ↑ is 1")
        let ev = SliderMapping(range: -3...3, width: 200)
        check(near(SliderScrub.keyStep(0, up: true, shift: false, option: false, ev), 0.05), "±3 EV: ↑ is 0.05")
        check(SliderScrub.nice(0.06) == 0.05 && SliderScrub.nice(2) == 2 && SliderScrub.nice(0.8) == 1, "1, 2 or 5 of a power of ten")
        check(SliderScrub.keyStep(-1, up: true, shift: false, option: true, s) == 0, "⌥ on a stepped control is still one step")
        check(SliderScrub.keyStep(-1, up: true, shift: true, option: false, s) == 1, "⇧ on a stepped control is held at the end")

        // 2026-12-22, the owner: "0-1 之间的 0.01 什么的无法在拖动的时候触发". The detent never swallows the step next
        // to rest, and ⌥ held on the track reaches every step, however small against the track.
        let track: CGFloat = 130                                     // the inspector's track: 92 label, 78 number
        struct Control { let name: String; let range: ClosedRange<Double>; let rest: Double; let step: Double? }
        let fineControls = [
            Control(name: "Pre-flash", range: 0...1, rest: 0, step: 0.01),
            Control(name: "Yellow", range: -1...1, rest: 0, step: 0.01),
            Control(name: "Grain", range: 0...2, rest: 1, step: 0.01),
            Control(name: "Halation", range: 0...4, rest: 1, step: 0.01),
            Control(name: "Couplers", range: 0...1.5, rest: 1, step: 0.01),
            Control(name: "Mask opacity", range: 0...1, rest: 1, step: 0.01),
        ]
        for c in fineControls {
            let cm = SliderMapping(range: c.range, width: track, rest: c.rest, step: c.step, detentAtRest: true)
            let step = c.step ?? 0
            check(cm.detentBand <= step / 2 + 1e-12, "\(c.name): the detent is no wider than half a step")
            // The steps on either side of rest, by the value under the pointer.
            for side in [-1.0, 1.0] {
                let next = c.rest + side * step
                guard c.range.contains(next) else { continue }
                check(near(cm.snapped(next), next, 1e-9), "\(c.name): \(next) is not held at rest")
            }
            check(cm.snapped(c.rest + step * 0.3) == c.rest, "\(c.name): a third of a step from rest still lands on rest")
            // ⌥: from rest, one point at a time each way, every step to ±10 steps is landed on.
            var seen = Set<Int>()
            for dir in [-1.0, 1.0] {
                var d = cm.begin(at: cm.x(c.rest), value: c.rest)
                var v = c.rest
                let start = cm.x(c.rest)
                for i in 0...400 {
                    v = cm.move(&d, to: start + CGFloat(dir * Double(i)), fine: true, current: v)
                    seen.insert(Int((v / step).rounded()))
                }
            }
            let wanted = (-10...10).map { Int((c.rest / step).rounded()) + $0 }.filter { c.range.contains(Double($0) * step) }
            check(wanted.allSatisfy(seen.contains), "\(c.name): ⌥ lands on every step within ten of rest")
        }
        // Pre-flash at the normal rate: 0.01 is 1.3 pt from 0, and the pointer reaches it.
        let pf = SliderMapping(range: 0...1, width: track, rest: 0, step: 0.01, detentAtRest: true)
        let pfDrag = pf.begin(at: 10, value: 0.5)       // on the track, far from the knob at 65
        check(near(pf.value(pfDrag, at: 1.3), 0.01), "Pre-flash: 0.01 by the pointer (it was held at 0 up to 0.012)")
        check(near(pf.value(pfDrag, at: 2.6), 0.02), "Pre-flash: 0.02 by the pointer")
        // A continuous control keeps its 1.2 % detent (Brightness's, above, is unchanged).
        check(near(m.detentBand, 200 * 0.012), "a continuous control's detent is still 1.2 % of the span")

        // ⌥ on a continuous control: no jump at the press of ⌥, a tenth of the rate, no detent, the ends held.
        var fd = m.begin(at: 140, value: 40)                         // the knob at 40, taken in its middle
        var fv = m.move(&fd, to: 150, fine: false, current: 40)
        check(near(fv, 50), "before ⌥: point for point")
        fv = m.move(&fd, to: 150, fine: true, current: fv)
        check(near(fv, 50), "⌥ pressed: nothing jumps")
        fv = m.move(&fd, to: 160, fine: true, current: fv)
        check(near(fv, 51), "⌥: ten points move a tenth as far (1, not 10)")
        // Let go of ⌥: from where the knob is, at the normal rate; the knob does not jump back under the pointer.
        fv = m.move(&fd, to: 160, fine: false, current: fv)
        check(near(fv, 51), "⌥ let go: nothing jumps")
        fv = m.move(&fd, to: 170, fine: false, current: fv)
        check(near(fv, 61), "…and point for point again from there")
        // No detent under ⌥: Brightness's 0.5 (inside the 2.4 detent) is reached.
        var zd = m.begin(at: 100, value: 0)
        var zv = m.move(&zd, to: 100, fine: true, current: 0)
        zv = m.move(&zd, to: 105, fine: true, current: zv)
        check(near(zv, 0.5), "⌥: no detent at rest (0.5 is reached)")
        // The ends: held, and the pointer coming back moves the value at once.
        var ed = m.begin(at: 190, value: 90)
        var ev2 = m.move(&ed, to: 190, fine: true, current: 90)
        ev2 = m.move(&ed, to: 400, fine: true, current: ev2)
        check(ev2 == 100, "⌥: held at the top")
        ev2 = m.move(&ed, to: 390, fine: true, current: ev2)
        check(near(ev2, 99), "⌥: back from past the top moves at once")
        // ⌥ on a stepped control: still on the step.
        var sd = s.begin(at: 100, value: -1)
        var sv = s.move(&sd, to: 100, fine: true, current: -1)
        sv = s.move(&sd, to: 150, fine: true, current: sv)
        check(sv == -1, "⌥ on a stepped control: on the step (a tenth of 50 pt is a quarter step)")
        sv = s.move(&sd, to: 400, fine: true, current: sv)
        check(sv == 0, "…and lands on the next once far enough")

        print("Slider: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
