import SwiftUI
import QuartzCore

/// Kept here, below the shell's resize reader. A page first appears at its saved endpoints.
struct FilmLabChromeAxes: Equatable {
    var column: Bool
    var band: Bool
}

struct FilmLabChromePhase {
    var target: FilmLabChromeAxes
    var mounted: FilmLabChromeAxes
    var kept: FilmLabChromeAxes
    var moving: Bool
    var fadeOnly: Bool
    var column: CGFloat { target.column ? 1 : 0 }
    var band: CGFloat { target.band ? 1 : 0 }
}

struct FilmLabChromeFold<Content: View>: View {
    let shown: FilmLabChromeAxes
    let keepContents: Bool
    let willChange: (FilmLabChromeAxes, FilmLabChromeAxes) -> Void
    @ViewBuilder let content: (FilmLabChromePhase) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var target: FilmLabChromeAxes
    @State private var mounted: FilmLabChromeAxes
    @State private var kept: FilmLabChromeAxes
    @State private var clock = FilmLabFoldClock()
    @State private var playing = false
    @State private var moving = false
    @State private var visit = 0

    init(column: Bool, band: Bool, keepContents: Bool = false,
         willChange: @escaping (FilmLabChromeAxes, FilmLabChromeAxes) -> Void = { _, _ in },
         @ViewBuilder content: @escaping (FilmLabChromePhase) -> Content) {
        let axes = FilmLabChromeAxes(column: column, band: band)
        shown = axes
        self.keepContents = keepContents
        _kept = State(initialValue: axes)
        self.content = content
        self.willChange = willChange
        _target = State(initialValue: axes)
        _mounted = State(initialValue: axes)
    }

    var body: some View {
        let fade = FilmLabSpring.reduced(reduce)
        let motion = (fade ? Animation.easeInOut(duration: 0.18) :
                        Animation.spring(response: 0.4, dampingFraction: 0.86)).speed(1 / FilmLabChromeOptions.slow)
        content(FilmLabChromePhase(target: target, mounted: mounted, kept: keepContents ? kept : mounted,
                                   moving: moving, fadeOnly: fade))
            .transaction(value: target) { transaction in
                // The shell clears upstream animations. Register completion on the transaction that
                // actually moves these regions, including when a second press interrupts it.
                guard moving else { return }
                let ticket = visit, next = target
                transaction.animation = Animation(FilmLabPresentedFold(motion: motion))
                transaction.addAnimationCompletion(criteria: .removed) {
                    guard ticket == visit else { return }
                    playing = false
                    if !clock.pending { settle(next) }
                }
            }
            .onChange(of: shown) { _, next in
                if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.mark("receiver") }
                willChange(target, next)
                if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.mark("drawingsPrepared") }
                moving = true
                mounted = .init(column: mounted.column || next.column, band: mounted.band || next.band)
                if keepContents { kept = .init(column: kept.column || next.column, band: kept.band || next.band) }
                clock.onFrame {
                    // Two presses before presentation can cancel each other, even mid-spring.
                    guard next != target else {
                        if !playing { settle(next) }
                        return
                    }
                    visit += 1
                    playing = true
                    target = next
                }
            }
            .onDisappear {
                visit += 1
                clock.stop()
                playing = false
                target = shown
                mounted = shown
                moving = false
            }
    }

    private func settle(_ next: FilmLabChromeAxes) {
        if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.mark("foldComplete") }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            mounted = next
            moving = false
        }
    }
}

/// Mount incoming controls first. Start or retarget the spring on the next display callback.
@MainActor private final class FilmLabFoldClock: NSObject {
    private var link: CADisplayLink?
    private var action: (() -> Void)?
    var pending: Bool { action != nil }

    func onFrame(_ action: @escaping () -> Void) {
        self.action = action
        guard link == nil else { return }
        let display = CADisplayLink(target: self, selector: #selector(tick(_:)))
        display.add(to: .main, forMode: .common)
        link = display
    }

    @objc private func tick(_ display: CADisplayLink) {
        let commit = action
        stop()
        if FilmLabChromeFoldProbe.enabled { FilmLabChromeFoldProbe.mark("firstDisplayTick") }
        commit?()
    }

    func stop() {
        link?.invalidate()
        link = nil
        action = nil
    }
}

private struct FilmLabPresentedFold: CustomAnimation {
    let motion: Animation

    private enum Sample: AnimationStateKey {
        static let defaultValue: (last: TimeInterval?, elapsed: TimeInterval) = (nil, 0)
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        var sample = context.state[Sample.self]
        // Start at the first actual sample. Missed draw opportunities must not consume the spring.
        if let last = sample.last { sample.elapsed += min(1.0 / 30, max(0, time - last)) }
        sample.last = time
        context.state[Sample.self] = sample
        return motion.animate(value: value, time: sample.elapsed, context: &context)
    }
}

enum FilmLabChromeOptions {
    static func value(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    static let slow: Double = {
        guard let value = value("--filmlab-fold-slow").flatMap(Double.init), value.isFinite, value >= 1 else { return 1 }
        return value
    }()
}

private struct FilmLabChromeMovingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var filmLabChromeMoving: Bool {
        get { self[FilmLabChromeMovingKey.self] }
        set { self[FilmLabChromeMovingKey.self] = newValue }
    }
}

/// Geometry may change each tick. The pixels/Layer 2 pass keep the last settled proposal.
final class FilmLabChromeHold<Value> {
    private var last: Value?
    func reset() { last = nil }
    func proposal(_ value: Value, holding: Bool, valid: Bool = true) -> Value {
        if (!holding || last == nil), valid { last = value }
        return holding ? last ?? value : value
    }
}
