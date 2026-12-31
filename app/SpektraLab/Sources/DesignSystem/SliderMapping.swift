//  SliderMapping.swift — the slider's arithmetic: where the knob is for a value, and the value under the pointer.
//
//  `SliderTrack` draws a fixed track and a knob at the value. This is what it computes, with no view in it, so
//  `tools/slider_selftest.swift` can hold it (2026-11-11, "滑块有时不太准").

import CoreGraphics
import Foundation

struct SliderMapping: Equatable {
    var range: ClosedRange<Double>
    /// The track's width in points: the whole range across it.
    var width: CGFloat
    var rest: Double = 0
    var step: Double? = nil
    var detentAtRest = false

    /// A press this near the knob's middle takes the knob (it is 13 pt wide; a little to spare either side).
    static let grabHalfWidth: CGFloat = 9
    /// The knob's half width, as `SliderTrack` draws it (FilmLab 暗房: a 13 pt round knob; was a 9 pt bar).
    static let knobHalfWidth: CGFloat = 6.5

    var span: Double { max(range.upperBound - range.lowerBound, .ulpOfOne) }

    /// The knob's middle for `value`.
    func x(_ value: Double) -> CGFloat {
        CGFloat((value.clamped(to: range) - range.lowerBound) / span) * max(width, 1)
    }

    /// The value under `x`, before any snapping.
    func raw(_ x: CGFloat) -> Double {
        (range.lowerBound + Double(x / max(width, 1)) * span).clamped(to: range)
    }

    /// How near rest a drag is held there (where the control has a detent): 1.2 % of the span (the owner,
    /// 2026-10-19: every slider snaps to its default), but never as far as half the control's step.
    ///
    /// 2026-12-22, the owner: "0-1 之间的 0.01 什么的无法在拖动的时候触发". 1.2 % of a span is more than a step
    /// on the fine controls, so the steps beside rest could not be reached by a drag at all: Pre-flash's 0.01
    /// (0…1, step 0.01: held at 0 up to 0.012), Yellow and Magenta's ±0.01 and ±0.02, Grain's 0.98…1.02,
    /// Halation's 0.96…1.04, Couplers' 0.99 and 1.01. Within half a step the step's own rounding lands on rest
    /// anyway, so a stepped control still snaps to its default; it no longer swallows the step next to it.
    var detentBand: Double {
        let band = span * 0.012
        guard let step, step > 0 else { return band }
        return min(band, step / 2)
    }

    /// Held at rest within `detentBand` (where the control has a detent), then on the step.
    func snapped(_ v: Double) -> Double {
        if detentAtRest, range.contains(rest), abs(v - rest) <= detentBand { return rest }
        return stepped(v)
    }

    /// On the step, within the range; no detent.
    func stepped(_ v: Double) -> Double {
        guard let step, step > 0 else { return v.clamped(to: range) }
        return ((v / step).rounded() * step).clamped(to: range)
    }

    /// A drag from the press: how far from the knob's middle the pointer took it.
    struct Drag: Equatable {
        /// Pointer minus knob, kept for the whole drag: the press's distance from the knob's middle where the
        /// press was on the knob, and 0 where it was on the track (the knob came to the pointer).
        var grab: CGFloat
        /// While ⌥ is held: where the fine drag took up, the pointer's x and the value there.
        var fine: Fine? = nil

        struct Fine: Equatable {
            var x: CGFloat
            var value: Double
        }
    }

    /// ⌥ held on the track: the value moves a tenth as fast as the pointer (as ⌥ does on the number box), so a
    /// step smaller than a point is reached by a drag (2026-12-22, "0-1 之间的 0.01 … 无法在拖动的时候触发":
    /// across a ~130 pt track, 0.01 of 0…1 is 1.3 pt and of Halation's 0…4 a third of a point).
    static let fineRate: Double = 0.1

    /// A press at `x` with the knob at `value`. On the knob (within `grabHalfWidth` of its middle) the knob is
    /// taken where it was pressed and nothing moves; anywhere else on the track the knob comes to the pointer.
    func begin(at x: CGFloat, value: Double) -> Drag {
        let off = x - self.x(value)
        return Drag(grab: abs(off) <= Self.grabHalfWidth ? off : 0)
    }

    /// The value for the pointer at `x`: absolute, so the knob stays where the pointer has it (until 2026-11-11
    /// it was relative to the press — the value moved by the pointer's travel — and a press on the track left
    /// the knob that far from the pointer for the whole drag; the pointer past an end and back stayed apart too).
    func value(_ drag: Drag, at x: CGFloat) -> Double {
        snapped(raw(x - drag.grab))
    }

    /// The pointer at `x`, ⌥ held or not, with the value at `current`. ⌥ pressed takes up from where the value is
    /// (nothing jumps) at `fineRate`, with no detent, on the step and held at the ends (the pointer coming back
    /// moves it at once). ⌥ let go goes on at the normal rate from where the knob is: the pointer keeps its
    /// distance from the knob for the rest of the drag rather than the knob jumping back under it.
    func move(_ drag: inout Drag, to x: CGFloat, fine: Bool, current: Double) -> Double {
        if fine {
            if drag.fine == nil { drag.fine = Drag.Fine(x: x, value: current) }
            guard let f = drag.fine else { return current }
            let v = f.value + Double(x - f.x) / Double(max(width, 1)) * span * Self.fineRate
            if v <= range.lowerBound || v >= range.upperBound {
                drag.fine = Drag.Fine(x: x, value: v.clamped(to: range))
            }
            return stepped(v)
        }
        if drag.fine != nil {
            drag.fine = nil
            drag.grab = x - self.x(current)
        }
        return value(drag, at: x)
    }
}

/// The number box's drag (Capture One's and Photoshop's scrubbing): a horizontal drag on the number moves the
/// value, the whole range in `pointsPerSpan`; ⇧ coarse, ⌥ fine; on the control's step and held at its ends.
struct SliderScrub: Equatable {
    /// The whole range across this many points at the normal rate.
    static let pointsPerSpan: Double = 300
    /// A press that moves less than this is a click (it opens the number for typing), not a drag.
    static let threshold: CGFloat = 3
    static func factor(shift: Bool, option: Bool) -> Double { shift ? 5 : option ? 0.1 : 1 }

    private(set) var anchorX: CGFloat
    private(set) var anchorValue: Double
    private(set) var factor: Double

    init(at x: CGFloat, value: Double, factor: Double = 1) {
        anchorX = x; anchorValue = value; self.factor = factor
    }

    /// The value for the pointer at `x` with this rate. A change of rate takes up from where the value is (no jump),
    /// and a value held at an end takes up from the end (the pointer coming back moves it at once).
    mutating func value(at x: CGFloat, factor f: Double, _ m: SliderMapping) -> Double {
        if f != factor {
            anchorValue = unsnapped(at: x, m)
            anchorX = x
            factor = f
        }
        let v = unsnapped(at: x, m)
        if v <= m.range.lowerBound || v >= m.range.upperBound {
            anchorValue = v.clamped(to: m.range); anchorX = x
        }
        guard let step = m.step, step > 0 else { return v.clamped(to: m.range) }
        return ((v / step).rounded() * step).clamped(to: m.range)
    }

    private func unsnapped(at x: CGFloat, _ m: SliderMapping) -> Double {
        (anchorValue + Double(x - anchorX) * m.span / Self.pointsPerSpan * factor).clamped(to: m.range)
    }

    /// ↑ / ↓ in the number box: one step (the control's own, or a 100th of the range rounded to 1, 2 or 5 of a
    /// power of ten — 1 on Brightness's ±50, 2 on ±100, 0.05 on ±3 EV), ⇧ ten, ⌥ a tenth — never less than the
    /// control's own step.
    static func keyStep(_ value: Double, up: Bool, shift: Bool, option: Bool, _ m: SliderMapping) -> Double {
        let base = m.step ?? nice(m.span / 100)
        var d = base * (shift ? 10 : option ? 0.1 : 1)
        if let step = m.step, step > 0 { d = max(step, (d / step).rounded() * step) }
        let next = (value + (up ? d : -d)).clamped(to: m.range)
        guard let step = m.step, step > 0 else { return next }
        return ((next / step).rounded() * step).clamped(to: m.range)
    }

    /// The nearest of 1, 2 and 5 times a power of ten.
    static func nice(_ x: Double) -> Double {
        guard x > 0, x.isFinite else { return 1 }
        let p = pow(10, (log10(x)).rounded(.down))
        return [1.0, 2, 5, 10].map { $0 * p }.min(by: { abs($0 - x) < abs($1 - x) }) ?? x
    }
}
