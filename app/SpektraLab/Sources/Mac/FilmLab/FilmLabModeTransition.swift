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
//  The requested tab is immediate; editing-mode navigation waits for the next display opportunity. The return to
//  图库 prepares its flight in the press's turn, before any page update. Card clocks belong
//  to their composited drawings, below the shell's layout-animation firewall. Reduce Motion: short fades only.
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
    /// When the 蒙版 page was last entered or left (`step`).
    private static var steppedAt: CFTimeInterval = -.infinity
    /// The last move was a step, not a change of mode, and is still running: a part kept for its mode arrives for it too
    /// (`FilmLabKeptStockPanel.Memory.modeArrival`).
    static var stepping: Bool { steppedAt == switchedAt && switching }
    /// **A step inside a mode**: into the 蒙版 page and back (`LayersStage`). The column moves as it does between two modes,
    /// in from the right and out to the right, so where 返回 leads can be seen.
    static func step(forward: Bool) {
        direction = forward ? 1 : -1
        switchedAt = CACurrentMediaTime()
        steppedAt = switchedAt
    }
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
        still ? nil : FilmLabSpring.reduced(reduce) ? .easeOut(duration: 0.15 * slow) : animation(reduce: false)
    }


}

/// Position and opacity have independent clocks; delay is derived from the card's laid-out Y, never an index.
private struct FilmLabModeClock: CustomAnimation {
    let position: Animation
    let leaving: Bool
    let slow: Double
    var delay: Double = 0
    var calm = false

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        guard let delta = value as? AnimatablePair<CGFloat, CGFloat> else { return nil }
        let duration = (calm ? 0.15 : leaving ? 0.20 : 0.22) * slow
        let elapsed = max(0, time - delay)
        let end = delay + (calm || leaving ? duration : 0.40 * slow)
        guard time < end else { return nil }
        context.isLogicallyComplete = false
        let t = min(elapsed / duration, 1)
        let fade = leaving ? t * t : t * t * (3 - 2 * t)
        let x: CGFloat
        if time < delay { x = 0 }
        else if calm { x = CGFloat(t) * delta.first }
        else if leaving { x = CGFloat(t * t) * delta.first }
        else { x = (position.animate(value: value, time: elapsed, context: &context)
                    as? AnimatablePair<CGFloat, CGFloat>)?.first ?? delta.first }
        return AnimatablePair(x, delta.second * CGFloat(fade)) as? V
    }
}

/// The press owns the first pill transaction. Commit after a display opportunity, outside the display callback,
/// so a synchronous export-column build cannot consume that first opportunity. 图库 captures the departing page
/// synchronously; toLibrary already flushes that flight before deferring navigation. A newer press cancels the old one.
@MainActor @Observable
final class FilmLabModeRequest: NSObject {
    static let shared = FilmLabModeRequest()
    var mode: WorkspaceMode?
    private var generation = 0
    private var link: CADisplayLink?
    private var commit: (() -> Void)?

    func ask(_ mode: WorkspaceMode, reduce: Bool, commit: @escaping () -> Void) {
        let perf = FilmLabPerfTour.begin("mode request")
        defer { FilmLabPerfTour.end(perf) }
        generation += 1
        let token = generation
        link?.invalidate()
        link = nil; self.commit = nil
        FilmLabMotionFlightProbe.pressed()
        withAnimation(FilmLabModeMotion.pill(reduce: reduce)) { self.mode = mode }
        if mode == .library || FilmLabMotionFlight.current?.atLibrary == true {
            // Snapshot the still-visible Develop page in this turn. Do not put the flight behind the request's
            // display-link/flush/async chain; its own flush presents the pill and the prepared layers together.
            commit()
        } else {
            self.commit = commit
            let display = CADisplayLink(target: self, selector: #selector(presented(_:)))
            display.add(to: .main, forMode: .common)
            link = display
        }
        // A refused request has no new published surface to reconcile. Return to that surface after settling.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 * FilmLabModeMotion.slow) { [weak self] in
            guard let self, self.generation == token else { return }
            withAnimation(FilmLabModeMotion.pill(reduce: reduce)) { self.mode = nil }
        }
    }

    func reconcile(_ surface: WorkspaceMode) {
        if mode == surface { mode = nil }
    }

    @objc private func presented(_ display: CADisplayLink) {
        display.invalidate(); link = nil
        let action = commit; commit = nil
        let token = generation
        // Flush the pill's already submitted drawing, never any photo-flight transaction.
        FilmLabPerfTour.mark("flush mode transaction") { CATransaction.flush() }
        DispatchQueue.main.async { [weak self] in
            guard self?.generation == token else { return }
            FilmLabPerfTour.mark("commit mode") { action?() }
        }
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

/// One immutable switch description flows through the column, including into the retained stock drawing.
struct FilmLabColumnSwitch: Equatable {
    var mode: WorkspaceMode = .develop
    var started: CFTimeInterval = -.infinity
    var direction: CGFloat = 1
    var calm = false
}
private struct FilmLabColumnSwitchKey: EnvironmentKey {
    static var defaultValue: FilmLabColumnSwitch { .init() }
}
extension EnvironmentValues {
    var filmLabColumnSwitch: FilmLabColumnSwitch {
        get { self[FilmLabColumnSwitchKey.self] }
        set { self[FilmLabColumnSwitchKey.self] = newValue }
    }
}

/// Where a card stands. A card inside a card does nothing (the shared card wrappers, `filmLabAdjustmentCard` and
/// 个性化's sections, carry the hook too, and their cards often sit inside a part that already moves). A card inside a
/// mode's block (`filmLabModeBlock`) arrives on its own clock; the block takes it away as one.
enum FilmLabColumnCardRole { case none, card, block }
private struct FilmLabColumnOuterKey: EnvironmentKey {
    static let defaultValue = FilmLabColumnCardRole.none
}
/// True when a block holds cards of its own: the block then leaves the arrival to them.
private struct FilmLabColumnHasCards: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
extension EnvironmentValues {
    var filmLabColumnOuter: FilmLabColumnCardRole {
        get { self[FilmLabColumnOuterKey.self] }
        set { self[FilmLabColumnOuterKey.self] = newValue }
    }
}

private struct FilmLabColumnCard: ViewModifier {
    let probeTag: String?
    var block = false
    @Environment(\.filmLabColumnOuter) private var outer
    func body(content: Content) -> some View {
        // The environment may settle after mounting. A role changes values, never the content's branch/identity.
        let role: FilmLabColumnCardRole = outer == .none && block ? .block : .card
        FilmLabColumnCardMotion(content: content, probeTag: probeTag, role: role, active: outer != .card)
            .transformPreference(FilmLabColumnHasCards.self) { if outer == .block { $0 = true } }
    }
}

/// Drawing only: geometry observes layout, never the animated visual offset. At rest there is no running clock.
private struct FilmLabColumnCardMotion<Body: View>: View {
    let content: Body
    let probeTag: String?
    let role: FilmLabColumnCardRole
    let active: Bool
    @Environment(\.filmLabColumnSwitch) private var change
    @Environment(\.filmLabPersonalizeParked) private var parked
    @Environment(\.filmLabColumnEntranceTicket) private var entrance
    @State private var y: CGFloat = 0
    @State private var gone: CGFloat = FilmLabModeMotion.switching && !FilmLabModeMotion.still ? 1 : 0
    @State private var hasCards = false

    private var row: Double { Double(min(max(y / 80, 0), 5)) }
    private func animation() -> Animation? {
        guard !FilmLabModeMotion.still else { return nil }
        let delay = change.calm ? 0 : (0.12 + row * 0.045) * FilmLabModeMotion.slow
        return Animation(FilmLabModeClock(position: FilmLabSpring.slide(reduce: false) ?? .linear(duration: 0),
                                         leaving: false, slow: FilmLabModeMotion.slow, delay: delay, calm: change.calm))
    }
    /// A block whose cards arrive on their own is simply there; it still takes them away as one.
    private var own: CGFloat { !active || (role == .block && hasCards) ? 0 : gone }
    private var arriving: Bool { active && entrance == nil && change.started.isFinite && FilmLabModeMotion.switching }
    var body: some View {
        content
            .environment(\.filmLabColumnOuter, role)
            .onPreferenceChange(FilmLabColumnHasCards.self) { has in if role == .block { hasCards = has } }
            .transformPreference(FilmLabColumnHasCards.self) { if active { $0 = false } }
            .modifier(FilmLabProLayout())
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("FilmLab.column")).minY } action: { y = $0 }
            .compositingGroup()
            .modifier(FilmLabModePartEffect(position: own, fade: own, leaving: false, probeTag: active ? probeTag : nil))
            // ShellContent and ModeColumn clear incoming animations. Reapply at the drawing that owns `gone`,
            // as the old arrival did; withAnimation in onAppear alone cannot cross those firewalls.
            .animation(arriving && parked != true ? animation() : nil, value: gone)
            .onChange(of: parked) { _, next in
                if active, let next { gone = next ? 1 : 0 }
            }
            .onAppear {
                // Library arrivals have their own rise. A newly opened/photo-switched idle column is simply there.
                if FilmLabColumnProbe.enabled {
                    FilmLabColumnProbe.entrance("mode-card tag=\(probeTag ?? "untagged") role=\(role) mode=\(change.mode.rawValue) started=\(change.started) switching=\(FilmLabModeMotion.switching) ticket=\(entrance != nil) arriving=\(arriving) gone=\(gone)",
                                                press: change.started.isFinite ? change.started : CACurrentMediaTime())
                }
                gone = parked == true ? 1 : 0
            }
            .modifier(FilmLabColumnRise(active: active && !(role == .block && hasCards)))
            // Restore animation only at this drawing boundary; PartEffect clears layout animation again before
            // it can reach a grid or a measurement.
            .transaction { $0.disablesAnimations = false }
    }
}

private struct FilmLabModePartEffect: ViewModifier, Animatable {
    var position: CGFloat
    var fade: CGFloat
    let leaving: Bool
    let probeTag: String?
    // Removal lives outside the card modifier, where this is the parent's role. Arrival deliberately ignores it.
    var topLevelOnly = false
    @Environment(\.filmLabColumnOuter) private var outer
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(position, fade) }
        set { position = newValue.first; fade = newValue.second }
    }
    func body(content: Content) -> some View {
        let active = !topLevelOnly || outer == .none
        let reach: CGFloat = FilmLabModeMotion.calm || FilmLabModeMotion.still ? 0 : 36
        let shift = (leaving ? -1 : 1) * FilmLabModeMotion.direction * reach
        let shown: CGFloat = active ? min(max(1 - fade, 0), 1) : 1
        content.opacity(shown)
            // The probe's optional tag branches internally. Keep that branch on a marker, away from live content.
            .background {
                Color.clear
                    .filmLabColumnTag(active ? probeTag : nil, motion: .init(gone: position, opacity: shown, phase: leaving ? "leaving" : "arriving"))
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .visualEffect { [x = active ? shift * position : 0] effect, _ in effect.offset(x: x) }
            .transaction { $0.animation = nil }
    }
}

/// A transition must be attached to the conditional's result, not buried in the card modifier's internal View.
@MainActor
private enum FilmLabModeSlide {
    static func removalAnimation() -> Animation? {
        // Moving from its first frame (the owner: the old column must not sit still, then go): CSS "ease", not ease-in.
        FilmLabModeMotion.still ? nil : .timingCurve(0.25, 0.1, 0.25, 1, duration: (FilmLabModeMotion.calm ? 0.15 : 0.20) * FilmLabModeMotion.slow)
    }

    static func transition(probeTag: String?) -> AnyTransition {
        guard !FilmLabModeMotion.still else { return .identity }
        let removal = AnyTransition.modifier(
            active: FilmLabModePartEffect(position: 1, fade: 1, leaving: true, probeTag: probeTag, topLevelOnly: true),
            identity: FilmLabModePartEffect(position: 0, fade: 0, leaving: true, probeTag: probeTag, topLevelOnly: true))
            .animation(removalAnimation())
        return .asymmetric(insertion: .identity, removal: removal)
    }
}

/// Stock's existing cache owns its lifetime. Move its one outer layer; no switch state crosses the cached drawing.
struct FilmLabKeptStockArrival: ViewModifier {
    let shown: Bool
    let arriving: Bool
    @Environment(\.filmLabPersonalizeParked) private var parked
    @State private var lastTop: CGFloat?
    private var animation: Animation? {
        guard !FilmLabModeMotion.still else { return nil }
        guard shown else { return FilmLabModeSlide.removalAnimation() }
        guard arriving, parked != true else { return nil }
        return Animation(FilmLabModeClock(position: FilmLabSpring.slide(reduce: false) ?? .linear(duration: 0),
                                         leaving: false, slow: FilmLabModeMotion.slow,
                                         delay: FilmLabModeMotion.calm ? 0 : 0.12 * FilmLabModeMotion.slow,
                                         calm: FilmLabModeMotion.calm))
    }
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("FilmLab.column")).minY } action: {
                if shown { lastTop = $0 }
            }
            // Histogram removal changes the slot's top immediately. Hold the cached drawing's old origin on exit.
            .visualEffect { [shown, lastTop] effect, geometry in
                effect.offset(y: shown ? 0 : (lastTop ?? geometry.frame(in: .named("FilmLab.column")).minY)
                              - geometry.frame(in: .named("FilmLab.column")).minY)
            }
            .modifier(FilmLabModePartEffect(position: shown ? 0 : 1, fade: shown ? 0 : 1,
                                            leaving: !shown, probeTag: parked == nil ? "keptStock" : "keptPersonalize"))
            .animation(animation, value: shown)
    }
}

private struct FilmLabModeColumn: ViewModifier {
    let mode: WorkspaceMode
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        let calm = FilmLabSpring.reduced(reduce)
        let _ = { FilmLabModeMotion.calm = calm }()
        content
            .environment(\.filmLabColumnSwitch, FilmLabColumnSwitch(mode: mode, started: FilmLabModeMotion.switchedAt,
                                                                     direction: FilmLabModeMotion.direction, calm: calm))
            .coordinateSpace(name: "FilmLab.column")
            .animation(calm ? nil : FilmLabSpring.slide(reduce: false), value: ProMode.shared.on)
            .transaction { $0.animation = nil }
            .overlay { if calm { FilmLabEditionVeil().id(ProMode.shared.on) } }
            .clipped()
    }
}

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
    func filmLabModeColumn(_ mode: WorkspaceMode) -> some View { modifier(FilmLabModeColumn(mode: mode)) }
    /// On one block of a column (a section, a card): it leaves and arrives on its own clock, by its place in the column.
    func filmLabColumnCard() -> some View {
        modifier(FilmLabColumnCard(probeTag: nil)).transition(FilmLabModeSlide.transition(probeTag: nil))
    }
    /// On a mode's whole panel: it leaves as one; its cards (`filmLabColumnCard`) arrive one by one, or it arrives
    /// as one when it has none.
    func filmLabModeBlock(_ probeTag: String? = nil) -> some View {
        modifier(FilmLabColumnCard(probeTag: probeTag, block: true)).transition(FilmLabModeSlide.transition(probeTag: probeTag))
    }
    // Keep the existing call sites/check tags working while the remaining section owners adopt the card hook.
    func filmLabModePart(_ probeTag: String? = nil) -> some View {
        modifier(FilmLabColumnCard(probeTag: probeTag)).transition(FilmLabModeSlide.transition(probeTag: probeTag))
    }
    func filmLabModeHeavyPart() -> some View { modifier(FilmLabProLayout()).transition(.identity) }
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
        link = Self.frameClock { [weak self] now in self?.tick(now) }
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
        let inDevelop = MacShellPath.develop(model.router.path) != nil
        let dev = inDevelop ? MacShellBar.shared.develop : nil
        let rows = model.macLibrary.actionRows
        guard dev?.inCrop != true, inDevelop || mode == .library || !rows.isEmpty else { return }
        FilmLabModeRequest.shared.ask(mode, reduce: FilmLabModeMotion.calm) {
            MainWindowLayout.chooseMode(mode, rows: rows, dev: dev, inDevelop: inDevelop, model: model)
        }
    }

    // One display callback clock for both check drivers. Each owns its own sampling windows.
    @MainActor private final class ClockTarget: NSObject {
        let sample: (Double) -> Void
        init(_ sample: @escaping (Double) -> Void) { self.sample = sample }
        @objc func fired(_ link: CADisplayLink) { sample(CACurrentMediaTime()) }
    }
    static func frameClock(_ sample: @escaping (Double) -> Void) -> CADisplayLink {
        let link = CADisplayLink(target: ClockTarget(sample), selector: #selector(ClockTarget.fired(_:)))
        link.add(to: .main, forMode: .common)
        return link
    }

    private func tick(_ now: Double) {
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
