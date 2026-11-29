//  FilmLabModeTransition.swift — a mode pressed in the bar: the window shows where it is going.
//
//  The owner, 2026-11-25: "在修图的时候点击上方切换按钮的时候，我希望切换过程也可以有对应的动画". Until now 图库 · 冲洗 · 二级调色 ·
//  个性化 · 导出 swapped in the frame the press landed in. Now, in about 0.3 s on one curve:
//
//  - **The switch**: its white tab is one shape that slides to the mode pressed (`FilmLabModePill`, in `MacModeSwitch`).
//  - **The column**, between two editing modes: what the two modes do not share leaves and arrives with a short shift and
//    a fade, towards the side the switch moved — to a mode further right the new part comes from the right and the old
//    goes left (`FilmLabModeSlide`). What they share stays where it is (the histogram and 图层 between 冲洗 and 二级调色).
//  - **The picture** is not part of it: it is the same photograph, the same view, and nothing is developed for a switch.
//  - **图库 ↔ an editing mode**: the develop page comes up through a veil that fades off it (`FilmLabModeVeil`); back,
//    the library page fades in.
//
//  Nothing here keeps a timer or a queue: each piece follows the mode it is handed, so a second press in the middle of
//  the first retargets it. The animations are `.animation(_, value: mode)` on the parts themselves — `ShellContent`
//  clears the transaction's animation for the whole page (a window resize must never animate its layout), and a mode
//  does not change while the window is resized. Reduce Motion: one short fade, no movement.
//
//  A check's launch: `--filmlab-mode-slow N` (N times longer, for screenshots), `--filmlab-mode-still` (no transition:
//  the swap as it was, for a before/after), `--filmlab-mode-probe WAIT` (`FilmLabModeProbe`).

import SwiftUI
import UIKit
import Darwin

@MainActor
enum FilmLabModeMotion {
    static let slow = FilmLabSpring.slow
    static let still = FilmLabSpring.still
    /// A check's launch draws it as under the system's Reduce Motion (`FilmLabExportStage.calmCheck`'s flag).
    static let calmCheck = FilmLabSpring.calmCheck

    /// +1 while the last switch went to a mode further right in the row, −1 to one further left. Read by the column's
    /// transition as it runs (`FilmLabModeSlide`), so the part leaving goes the way of this switch, not of the last.
    /// Main thread only (view bodies write and read it).
    static var direction: CGFloat = 1
    /// Reduce Motion as the column last saw it, for the transitions (which have no environment of their own).
    static var calm = false
    /// When the column last saw its mode change. A part made within a second of it is arriving for the switch
    /// (`FilmLabModeArrival`): the switch's parts are made 40–300 ms after the column's body, in later turns of the main
    /// queue (measured 2026-11-27), so a flag cleared on the next turn missed them. A part made at any other time (the
    /// page opening, a photo change remaking the histogram) is simply there.
    static var switchedAt: CFTimeInterval = -.infinity
    static var switching: Bool { CACurrentMediaTime() - switchedAt < max(1, FilmLabSpring.settlingTime + 0.3 * slow) }
    /// The mode 图库's row was asked for (`MacLibraryGo.choose`): what the switch wears for the frame between the develop
    /// page arriving and its first word to the bar, so the tab never visits 冲洗 on its way to 导出.
    static var wanted: WorkspaceMode?

    static func order(_ mode: WorkspaceMode) -> Int { WorkspaceMode.allCases.firstIndex(of: mode) ?? 0 }

    /// The one curve: quick off the mark, soft landing.
    static func animation(reduce: Bool) -> Animation? {
        FilmLabSpring.slide(reduce: reduce)
    }

    /// The switch's tab: it slides; under Reduce Motion it is simply there.
    static func pill(reduce: Bool) -> Animation? {
        FilmLabSpring.reduced(reduce) ? nil : animation(reduce: false)
    }

    /// One vector owns the transition: first is spring position, second is a bounded wall-time fade.
    /// Combining two AnyTransitions does not give their nested opacity properties independent clocks.
    static func partAnimation(leaving: Bool, reduce: Bool) -> Animation? {
        guard let position = FilmLabSpring.slide(reduce: reduce) else { return nil }
        return Animation(FilmLabModeClock(position: position, leaving: leaving, slow: slow))
    }
}

/// A transition's elapsed time, not its spring position, decides which part may draw. SwiftUI supplies time
/// and the lifetime; no task, timer or body rebuild can restart this clock. Keep drawing until BOTH clocks finish.
private struct FilmLabModeClock: CustomAnimation {
    let position: Animation
    let leaving: Bool
    let slow: Double

    static func fadeProgress(time: Double, leaving: Bool, slow: Double) -> Double {
        let delay = leaving ? 0 : 0.10 * slow
        let duration = (leaving ? 0.10 : 0.22) * slow
        let t = min(max((time - delay) / duration, 0), 1)
        return 1 - pow(1 - t, 3) // monotonic cubic ease-out, exactly at the endpoint by its deadline
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard let delta = value as? AnimatablePair<CGFloat, CGFloat> else { return nil }
        let spring = position.animate(value: value, time: time, context: &context)
        guard spring != nil || time < (leaving ? 0.10 : 0.32) * slow else { return nil }
        context.isLogicallyComplete = false
        let x = (spring as? AnimatablePair<CGFloat, CGFloat>)?.first ?? delta.first
        let fade = delta.second * CGFloat(Self.fadeProgress(time: time, leaving: leaving, slow: slow))
        return AnimatablePair(x, fade) as? V
    }
}

// MARK: - the switch

/// The selected tab of `MacModeSwitch`, one shape for the whole row: laid behind the titles, as wide as one of them,
/// at the chosen one's place. The row's titles are equal shares of its width, so the place is the index's.
struct FilmLabModePill: View {
    let count: Int
    /// Nil where the mode in front is not in the row.
    let index: Int?
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { room in
            // The row is padded 1 pt at each end, and each title 1 pt at each side (`MacModeSwitch`).
            let share = (room.size.width - 2) / CGFloat(max(count, 1))
            if let index {
                RoundedRectangle(cornerRadius: MacMetric.pt(6), style: .continuous).fill(Theme.selection)
                    .frame(width: max(share - 2, 0), height: MacMetric.pt(22))
                    .offset(x: 2 + share * CGFloat(index))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .animation(FilmLabModeMotion.pill(reduce: reduce), value: index)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - the column

/// A part of the develop column that belongs to one mode: it arrives from the side the switch moved towards and leaves
/// to the other, a short way, fading. The direction is read when the transition runs (`FilmLabModeMotion.direction`):
/// a transition is stored with its view, and a view that leaves would otherwise go the way the *last* switch went.
@MainActor
enum FilmLabModeSlide {
    static func transition(probeTag: String?) -> AnyTransition {
        // Interpolate the modifier itself, not a Transition body's expanded opacity/offset endpoints. Each branch
        // keeps its role even at identity: removal must evaluate the leaving formula all the way from gone = 0.
        let removal = AnyTransition.modifier(
            active: FilmLabModePartEffect(position: 1, fade: 1, leaving: true, probeTag: probeTag),
            identity: FilmLabModePartEffect(position: 0, fade: 0, leaving: true, probeTag: probeTag))
            .animation(FilmLabModeMotion.partAnimation(leaving: true, reduce: FilmLabModeMotion.calm))
        // Mode arrivals own their delayed first frame; an edition-only insertion uses the column's layout spring.
        return .asymmetric(insertion: FilmLabModeMotion.switching ? .identity
                           : .opacity.animation(FilmLabSpring.slide(reduce: FilmLabModeMotion.calm)),
                           removal: removal)
    }
}

/// An arriving part's own clock (2026-11-27). As an insertion transition, the histogram and 图层 came into 冲洗 at full
/// strength in their first frame, over the 个性化 column still leaving (`--filmlab-column-probe`: gone 0, opacity 1 from
/// the first frame; seen in slowed window captures): the insertion's transaction carried no animation to them. Here the
/// part starts gone and its own `.animation(_:value:)`, on the part itself as in `FilmLabLibraryEntrance`, takes it in
/// when it appears; SwiftUI starts that clock at the first frame drawn, after the switch's busy main thread.
private struct FilmLabModeArrival: ViewModifier {
    let probeTag: String?
    @State private var gone: CGFloat = FilmLabModeMotion.switching && !FilmLabModeMotion.still ? 1 : 0

    func body(content: Content) -> some View {
        content
            // Below the drawing's fixed boundary: only a real edition change may animate internal layout.
            .modifier(FilmLabProLayout())
            .compositingGroup()
            .modifier(FilmLabModePartEffect(position: gone, fade: gone, leaving: false, probeTag: probeTag))
            .animation(FilmLabModeMotion.partAnimation(leaving: false, reduce: FilmLabModeMotion.calm), value: gone)
            .onAppear { if gone != 0 { gone = 0 } }
    }
}

/// Independent interpolants, evaluated once on the composited layer. Position may overshoot; opacity never does.
private struct FilmLabModePartEffect: ViewModifier, Animatable {
    var position: CGFloat
    var fade: CGFloat
    let leaving: Bool
    let probeTag: String?
    var visible = true

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(position, fade) }
        set { position = newValue.first; fade = newValue.second }
    }

    func body(content: Content) -> some View {
        let reach: CGFloat = FilmLabModeMotion.calm || !FilmLabModeMotion.switching ? 0 : 28
        let shift = (leaving ? -1 : 1) * FilmLabModeMotion.direction * reach
        let shown: CGFloat = visible ? min(max(1 - fade, 0), 1) : 0
        let _ = noteStock(opacity: shown)
        // As one group: faded leaf by leaf, 冲洗's film grid (some hundred pictures and labels) cost the main thread
        // 25–40 ms a frame on the way out (measured 2026-11-26, `FilmLabModeProbe`); a group is one layer to move.
        content
            .opacity(shown)
            .filmLabColumnTag(probeTag, motion: .init(gone: position, opacity: shown,
                                                    phase: !visible ? "hidden" : leaving ? "leaving" : "arriving"))
            // Drawn shifted, not laid out shifted: an `.offset` moved the part's geometry every frame, so every
            // GeometryReader in it ran again (the kept film panel rebuilt its drawing each frame: 个性化 → 冲洗 cost
            // ~120 ms more main thread, measured 2026-11-27).
            .visualEffect { [x = visible ? shift * position : 0] effect, _ in effect.offset(x: x) }
            // A fixed boundary, including the FIRST insertion transaction. An animation(value: animatableData)
            // changes its stored value every display frame and can pass the mode spring into initial layout.
            // Keep that transaction out of width measurement/format cards; only this composited drawing moves.
            // Controls below this boundary (SegmentedSwitch, SpkToggle) own their value-scoped animations.
            .transaction { $0.animation = nil }
    }

    private func noteStock(opacity: CGFloat) {
        guard probeTag == "keptStock" else { return }
        // Preserve kept.opacity on the existing content/viewport probe rows as well as the mounted marker.
        FilmLabColumnProbe.motion("keptStock", gone: position, opacity: opacity, phase: visible ? "arriving" : "hidden")
    }
}

/// The kept panel uses exactly the same clock. It still cuts on hide; its cached drawing never animates layout.
struct FilmLabKeptStockArrival: ViewModifier {
    let shown: Bool
    let arriving: Bool
    func body(content: Content) -> some View {
        content
            .modifier(FilmLabModePartEffect(position: shown ? 0 : 1, fade: shown ? 0 : 1,
                                            leaving: false, probeTag: "keptStock", visible: shown))
            .animation(shown && arriving ? FilmLabModeMotion.partAnimation(leaving: false, reduce: FilmLabModeMotion.calm)
                       : nil, value: shown)
    }
}

/// The column's layout takes its final size at once; only the inserted/removed parts' drawing transitions animate.
private struct FilmLabModeColumn: ViewModifier {
    let mode: WorkspaceMode
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// The mode last drawn, in a box nothing observes (written in the body).
    @State private var seen = Seen()
    private final class Seen { var mode: WorkspaceMode? }

    func body(content: Content) -> some View {
        let _ = note()
        content
            // Reapply below ShellContent; a resize doesn't change Pro, so it still has no layout animation.
            .animation(FilmLabSpring.reduced(reduce) ? nil : FilmLabSpring.slide(reduce: false), value: ProMode.shared.on)
            // Clear an incoming mode/layout transaction BEFORE the inner Pro value-scoped hook runs.
            // Mode changes take final layout immediately; a genuine edition change still animates its layout.
            .transaction { $0.animation = nil }
            .overlay {
                if FilmLabSpring.reduced(reduce) { FilmLabEditionVeil().id(ProMode.shared.on) }
            }
            .clipped()
    }

    private func note() {
        FilmLabModeMotion.calm = FilmLabSpring.reduced(reduce)
        if let last = seen.mode, last != mode {
            FilmLabModeMotion.direction = FilmLabModeMotion.order(mode) > FilmLabModeMotion.order(last) ? 1 : -1
        }
        seen.mode = mode
    }
}

/// The develop page's mode as its column's body last saw it (`DevelopWorkspace.modeSeen`), noted at the top of that body:
/// the parts the body makes take their first state from `FilmLabModeMotion.switching` as they are made, before
/// `FilmLabModeColumn`'s body runs (seen 2026-11-27: noted there, the histogram and 图层 were made as if nothing had
/// changed and came into 冲洗 at full strength). A new page starts with nothing seen: opening one is not a switch.
@MainActor
final class FilmLabModeSeen {
    private var mode: WorkspaceMode?

    func note(_ now: WorkspaceMode) {
        if let mode, mode != now {
            FilmLabModeMotion.direction = FilmLabModeMotion.order(now) > FilmLabModeMotion.order(mode) ? 1 : -1
            FilmLabModeMotion.switchedAt = CACurrentMediaTime()
        }
        mode = now
    }
}

extension View {
    /// On the develop column: its parts move for a change of `mode` (`FilmLabModeColumn`).
    func filmLabModeColumn(_ mode: WorkspaceMode) -> some View { modifier(FilmLabModeColumn(mode: mode)) }
    /// On a part of the column that only some modes have (`FilmLabModeSlide`).
    func filmLabModePart(_ probeTag: String? = nil) -> some View {
        modifier(FilmLabModeArrival(probeTag: probeTag)).transition(FilmLabModeSlide.transition(probeTag: probeTag))
    }
    /// On 冲洗's panel, which takes no part: it is there, and gone, in the frame the mode changes in.
    ///
    /// The panel is the film grid and the paper grid, some hundred pictures (measured 2026-11-26, `FilmLabModeProbe`,
    /// the window walked through the modes with the transition off and on, interleaved). Kept for 0.3 s to slide out,
    /// its taking down came as a second stall after the switch had settled (冲洗 → 二级调色: late frames until ~560 ms
    /// after the press, against ~160 ms). Faded in, it halved the frames drawn in the half second after the press
    /// (二级调色 → 冲洗: 13 against 27). So the switch to and from 冲洗 costs what it did, and what shows the way is the
    /// tab, the histogram and 图层 where they come or go, and the other mode's panel.
    func filmLabModeHeavyPart() -> some View {
        // Below the kept panel's blanket protection: only an edition change animates its internal layout.
        modifier(FilmLabProLayout()).transition(.identity)
    }
}

private struct FilmLabProLayout: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .animation(FilmLabSpring.reduced(reduce) ? nil : FilmLabSpring.slide(reduce: false), value: ProMode.shared.on)
            .transaction { $0.disablesAnimations = false }
    }
}

/// Reduced-motion edition changes take their final layout immediately under one short, non-moving fade.
/// The veil is a single layer; the many leaves in Decode/stock do not each need an animation clock.
private struct FilmLabEditionVeil: View {
    @State private var lifted = false
    var body: some View {
        Theme.background.opacity(lifted ? 0 : 0.45)
            .animation(FilmLabSpring.fade(reduce: true), value: lifted)
            .onAppear { lifted = true }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension DevelopWorkspace {
    /// The page's mode as the window's switch names it (`publishShellBar` says the same to the bar).
    var filmLabMode: WorkspaceMode {
        navigation.surface == .edit ? .edit : personalizing ? .personalize : finishing ? .export : .develop
    }
}

// MARK: - 图库 ↔ an editing mode

/// The develop page arriving over the library page: a thin veil the colour of the window lies on it and fades away, so
/// the page comes up from dim to full. Going back, the develop page is gone at once and the library
/// fades in (`ShellContent`).
///
/// A veil and not the page's own opacity (measured 2026-11-26, `FilmLabModeProbe`): fading the page itself is a fade of
/// each of its hundreds of pieces at every frame, on top of the page being made (图库 → 导出: the main thread busy for
/// ~600 ms against ~370 ms); and a page kept for 0.3 s to fade *out* was taken down in a second stall after the switch
/// had settled (冲洗 → 图库: late frames until ~575 ms against ~140 ms). The veil is one layer, and it starts to fade
/// when the page is there to be seen, not when the press landed.
struct FilmLabModeVeil: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var lifted = false
    /// How dark the veil starts. Not opaque: the page is made in one long step and the main thread is often busy again
    /// straight after its first frame (the develop opening), and an opaque veil stood there as a black window for that
    /// time (seen 2026-11-26 in a run of fast switches). At this depth the page is there to be read at once, dimmed, and
    /// comes up to full.
    private static let depth = 0.45
    /// Faded and taken away: nothing is left over the picture.
    @State private var gone = false

    var body: some View {
        if !gone && !FilmLabColumnEntrance.ownsPageVeil {
            Theme.background
                .opacity(lifted ? 0 : Self.depth)
                // Here, under `ShellContent`'s cleared transaction.
                .animation(FilmLabSpring.fade(reduce: reduce), value: lifted)
                .onAppear { lifted = true }
                .task {
                    try? await Task.sleep(for: .seconds(FilmLabSpring.reduced(reduce) ? 0.2 : FilmLabSpring.settlingTime))
                    guard !Task.isCancelled else { return }
                    gone = true
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - a check's launch

/// `--filmlab-mode-probe WAIT [--filmlab-mode-walk a,b,c] [--filmlab-mode-gap S]`: after WAIT seconds the modes are
/// walked by the bar's own paths (the develop page's `chooseSurface`, `router.toLibrary`, `MacLibraryGo.choose`), one
/// every S seconds (1.2), and for each switch the gaps between display callbacks in `--filmlab-mode-window S`
/// seconds (0.6, capped at the step gap) are written to
/// `~/Library/Logs/FilmLab-mode.txt`: the longest (the main thread busy with the switch), when the last late frame
/// ended ("busy until"), and how many frames came. The walk's names are the modes' (`library`, `develop`, `edit`,
/// `personalize`, `export`); the default goes through every neighbour and a few jumps. Nothing in the library or the
/// settings is changed: a mode is not kept.
@MainActor
final class FilmLabModeProbe: NSObject {
    private static var running: FilmLabModeProbe?
    private static var proRunning: FilmLabModeProbe?
    private static var edgeFilterStarted = false

    /// Check only: `--filmlab-pro-flip WAIT[,GAP[,COUNT]]`. Share the display link, CPU window and log formatter
    /// with the mode walk; the only action is the same setPro call as ProModeSwitch (including its persistence).
    static func startProIfAsked(model: AppServices) {
        guard proRunning == nil, let raw = FilmLabCheckArgs.value("--filmlab-pro-flip"),
              let flip = ProFlip(raw) else { return }
        let probe = FilmLabModeProbe(model: model, pro: flip)
        proRunning = probe
        probe.start(wait: flip.wait)
    }

    private struct ProFlip {
        let wait: Double
        let gap: Double
        let count: Int
        init?(_ raw: String) {
            let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            guard (1...3).contains(parts.count), let wait = Double(parts[0]), wait.isFinite, wait >= 0,
                  let gap = parts.count > 1 ? Double(parts[1]) : 2, gap.isFinite, gap > 0,
                  let count = parts.count > 2 ? Int(parts[2]) : 4, count > 0 else { return nil }
            self.wait = wait; self.gap = max(0.05, gap); self.count = count
        }
    }

    static var columnPress: CFTimeInterval? {
        guard let probe = running, probe.from == "library→develop", probe.began > 0 else { return nil }
        return probe.began
    }

    static func startIfAsked(model: AppServices) {
        // MainWindowLayout calls this even for a direct --develop launch, without --filmlab-mode-probe.
        startEdgeFilterIfAsked()
        guard running == nil, let wait = FilmLabCheckArgs.value("--filmlab-mode-probe").flatMap(Double.init) else { return }
        let probe = FilmLabModeProbe(model: model)
        running = probe
        probe.start(wait: wait)
    }

    /// Check only: one pass through exactly the categories the personalization row offers, All first.
    /// Match that row's binding transaction; its SegmentedSwitch still owns the thumb's local spring.
    private static func startEdgeFilterIfAsked() {
        guard !edgeFilterStarted, let raw = FilmLabCheckArgs.value("--filmlab-edge-filter-walk") else { return }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let wait = Double(parts[0]), wait.isFinite, wait >= 0,
              let gap = parts.count > 1 ? Double(parts[1]) : 1.5, gap.isFinite, gap > 0 else { return }
        edgeFilterStarted = true
        Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(wait))
                let filters = FilmEdgeFormat.Filter.offered()
                for (index, filter) in filters.enumerated() {
                    try Task.checkCancellation()
                    withAnimation(.easeOut(duration: 0.18)) { DevelopPanelPrefs.shared.filmEdgeFilter = filter }
                    if index + 1 < filters.count { try await Task.sleep(for: .seconds(gap)) }
                }
            } catch { return }
        }
    }

    private let model: AppServices
    private let steps: [WorkspaceMode]
    private let repeats: Int
    private let gap: Double
    private let window: Double
    private let proFlips: Bool
    private var step = 0
    private let cpu = MainThreadCPU()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var began: CFTimeInterval = 0
    private var ends: CFTimeInterval = 0
    private var gaps: [(at: Double, gap: Double)] = []
    private var from = "?"

    private init(model: AppServices, pro: ProFlip? = nil) {
        self.model = model
        proFlips = pro != nil
        let resolvedGap: Double
        if let pro {
            steps = []; repeats = pro.count; resolvedGap = pro.gap
        } else {
            let names = FilmLabCheckArgs.value("--filmlab-mode-walk")?.split(separator: ",").map(String.init)
                ?? ["develop", "edit", "personalize", "export", "personalize", "edit", "develop", "export", "develop",
                    "library", "develop", "library", "export", "library"]
            steps = names.compactMap { WorkspaceMode(rawValue: $0) }.filter { WorkspaceMode.shown.contains($0) }
            repeats = max(1, FilmLabCheckArgs.value("--filmlab-mode-repeat").flatMap(Int.init) ?? 1)
            let askedGap = FilmLabCheckArgs.value("--filmlab-mode-gap").flatMap(Double.init) ?? 1.2
            resolvedGap = askedGap.isFinite ? max(0.05, askedGap) : 1.2
        }
        gap = resolvedGap
        let askedWindow = FilmLabCheckArgs.value("--filmlab-mode-window").flatMap(Double.init) ?? 0.6
        window = askedWindow.isFinite ? min(max(0.05, askedWindow), resolvedGap) : min(0.6, resolvedGap)
    }

    private var current: WorkspaceMode {
        MacShellPath.develop(model.router.path) == nil ? .library : (MacShellBar.shared.develop?.surface ?? .develop)
    }

    private func start(wait: Double) {
        if !proFlips { FilmLabColumnProbe.startIfAsked() }
        appendLog("\(ISO8601DateFormatter().string(from: Date()))  args \(CommandLine.arguments.dropFirst().joined(separator: " "))\n")
        NSLog("[filmlab-%@] log %@", proFlips ? "pro" : "mode", logURL.path)
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        last = CACurrentMediaTime()
        // Warm the link before the first (possibly same-mode) press, rather than charging its startup to that press.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(wait.isFinite ? wait : 0, 0.2)) { [self] in next() }
    }

    private func next() {
        guard (proFlips ? step < repeats : (!steps.isEmpty && step / steps.count < repeats)) else { finish(); return }
        let mode: WorkspaceMode? = proFlips ? nil : steps[step % steps.count]
        let round = proFlips ? step + 1 : step / steps.count + 1
        let turnProOn = !ProMode.shared.on
        step += 1
        from = mode.map { current.rawValue + "→" + $0.rawValue } ?? (turnProOn ? "普通→专业" : "专业→普通")
        gaps = []
        began = CACurrentMediaTime()
        ends = began + window
        let nextAt = began + gap
        let end = ends
        let startCPU = cpu.milliseconds()
        let meter = cpu
        // Both deadlines originate before go(). Read the main thread's CPU counter off-main: a blocked main queue
        // must not extend the CPU window just because record() itself could not run at its deadline.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0, end - CACurrentMediaTime())) {
            let endCPU = meter.milliseconds()
            let sampledAt = CACurrentMediaTime()
            DispatchQueue.main.async { [self] in
                record(round: round, cpuMS: startCPU.flatMap { start in endCPU.map { max(0, $0 - start) } },
                       cpuEndLate: max(0, sampledAt - end) * 1000)
                began = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, nextAt - CACurrentMediaTime())) { [self] in next() }
            }
        }
        if let mode {
            FilmLabColumnProbe.press(from, at: began, round: round)
            Self.go(mode, model: model)
        } else { FilmLabHome.shared.setPro(turnProOn) }
        NSLog("[filmlab-%@] %@", proFlips ? "pro" : "mode", from)
    }

    /// A mode, as the bar's switch and ⌘1–⌘5 ask for it (`MainWindowLayout.modeSwitch`).
    static func go(_ mode: WorkspaceMode, model: AppServices) {
        let browser = MacLibraryBrowser.shared
        if MacShellPath.develop(model.router.path) != nil, let dev = MacShellBar.shared.develop {
            if mode == .library { FilmLabMotionFlight.toLibrary(model: model) } else { browser.fullGrid = false; dev.chooseSurface(mode) }
        } else if mode != .library {
            browser.fullGrid = false
            MacLibraryGo.choose(mode, rows: MacLibraryUI.store(model).images, model: model)
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        if began > 0, now <= ends {
            gaps.append((at: (now - began) * 1000, gap: (now - max(last, began)) * 1000))
        }
        last = now
    }

    private func record(round: Int, cpuMS: Double?, cpuEndLate: Double) {
        let seen = gaps
        let duration = (ends - began) * 1000
        // Include the unfinished interval, even if the main queue never delivered a single callback in the window.
        let tail = max(0, duration - (seen.last?.at ?? 0))
        let intervals = seen + [(at: duration, gap: tail)]
        let longest = intervals.map(\.gap).max() ?? duration
        let busyUntil = intervals.last(where: { $0.gap > 25 })?.at ?? seen.first?.at ?? 0
        appendLog(String(format: "  %@  frames %d  first %.0f ms  longest gap %.0f ms  busy until %.0f ms  late(>25ms) %d",
                            from.padding(toLength: 22, withPad: " ", startingAt: 0), seen.count, seen.first?.at ?? 0, longest,
                            busyUntil, intervals.filter { $0.gap > 25 }.count)
                     + String(format: "  round %d/%d  window %.0f ms  gaps(>33ms) %d  open gap >=%.0f ms  main CPU %@ ms  CPU end late %.1f ms",
                              round, repeats, duration, intervals.filter { $0.gap > 33 }.count, tail,
                              cpuMS.map { String(format: "%.1f", $0) } ?? "n/a", cpuEndLate)
                     + (seen.isEmpty ? String(format: "  NO FRAME >=%.0f ms", duration) : "") + "\n")
    }

    private var logURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(proFlips ? "Library/Logs/FilmLab-pro.txt" : "Library/Logs/FilmLab-mode.txt")
    }

    /// Close and sync every completed window, so killing a check before finish() keeps all measured flips.
    private func appendLog(_ text: String) {
        let url = logURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                try Data().write(to: url)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.synchronize()
        } catch {
            NSLog("[filmlab-probe] cannot append %@: %@", url.path, error.localizedDescription)
        }
    }

    /// A sendable handle to this main thread, retained until the probe finishes. No process-wide CPU attribution.
    private final class MainThreadCPU: @unchecked Sendable {
        private let thread = mach_thread_self()
        deinit { mach_port_deallocate(mach_task_self_, thread) }

        func milliseconds() -> Double? {
            var info = thread_basic_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            guard result == KERN_SUCCESS else { return nil }
            return (Double(info.user_time.seconds) + Double(info.system_time.seconds)) * 1000
                + (Double(info.user_time.microseconds) + Double(info.system_time.microseconds)) / 1000
        }
    }

    private func finish() {
        if !proFlips { FilmLabColumnProbe.finishWalk() }
        link?.invalidate(); link = nil
        if proFlips { Self.proRunning = nil } else { Self.running = nil }
    }
}
