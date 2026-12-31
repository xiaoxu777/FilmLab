// Disclosure motion shared by the Develop, Grade, Personalize and Export columns.
import SwiftUI
import UIKit

/// The stack receives the visible height. Controls always receive their full-width, natural-height proposal.
/// A stock grid has an explicit clip height as its open neighbour can take some of its room.
private struct FilmLabFoldLayout: Layout {
    var open: Bool
    var fraction: CGFloat
    var expandedHeight: CGFloat?
    var fadeOnlyOccupied: Bool?
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(fraction, expandedHeight ?? 0) }
        set {
            fraction = newValue.first
            if expandedHeight != nil { expandedHeight = newValue.second }
        }
    }

    struct Cache {
        var openSize: CGSize?
    }
    func makeCache(subviews: Subviews) -> Cache { Cache() }
    // A switch can hide some controls as it turns off (e.g. watermark placement). Its last
    // occupied height still belongs to the closing fold, even if the subviews changed.
    func updateCache(_ cache: inout Cache, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let visible = fadeOnlyOccupied.map { $0 ? 1.0 : 0.0 } ?? min(1, max(0, fraction))
        if let width = proposal.width, let expandedHeight {
            return CGSize(width: width, height: max(0, expandedHeight) * visible)
        }
        if !open, let size = cache.openSize, size.width == proposal.width {
            return CGSize(width: size.width, height: size.height * visible)
        }
        if !open, visible == 0, let width = proposal.width {
            return CGSize(width: width, height: 0)
        }
        let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width,
                      height: max(0, expandedHeight ?? size.height) * visible)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let full = ProposedViewSize(width: bounds.width, height: nil)
        guard let child = subviews.first else { return }
        if open, expandedHeight == nil {
            cache.openSize = CGSize(width: bounds.width, height: child.sizeThatFits(full).height)
        }
        child.place(at: bounds.origin, anchor: .topLeading, proposal: full)
    }
}

struct FilmLabFold<Content: View>: View {
    let open: Bool
    let height: CGFloat?
    let keepMounted: Bool
    let didClose: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var mounted: Bool
    @State private var progress: CGFloat
    @State private var visit = 0

    init(open: Bool, height: CGFloat? = nil, keepMounted: Bool = false, didClose: @escaping () -> Void = {},
         @ViewBuilder content: @escaping () -> Content) {
        self.open = open
        self.height = height
        self.keepMounted = keepMounted
        self.didClose = didClose
        self.content = content
        _mounted = State(initialValue: open)
        _progress = State(initialValue: open ? 1 : 0)
    }

    private var fadeOnly: Bool { reduce || FilmLabModeMotion.calmCheck }

    var body: some View {
        // The layout exists even before the first open. Mount into its zero-height clip first.
        // In Reduce Motion, reserve the full space through the fade, then release it without motion.
        let occupied = open || mounted
        FilmLabFoldLayout(open: open, fraction: progress, expandedHeight: height,
                          fadeOnlyOccupied: fadeOnly ? occupied : nil) {
            if occupied || keepMounted {
                VStack(spacing: 0, content: content)
                    .transaction { $0.animation = nil }
                    .geometryGroup()
                    .transition(.identity)
            }
        }
        .clipped()
        .opacity(Double(progress))
        .allowsHitTesting(open)
        .accessibilityHidden(!open)
        .animation(FilmLabSectionMotion.animation(reduce), value: progress)
        // The kept stock panel clears inherited animations. Re-enable the disclosure at its source.
        .transaction { $0.disablesAnimations = false }
        .onChange(of: open) { _, next in reveal(next) }
    }

    private func reveal(_ next: Bool) {
        visit += 1
        let current = visit
        if next { mounted = true }
        withAnimation(FilmLabSectionMotion.animation(reduce), completionCriteria: .removed) {
            progress = next ? 1 : 0
        } completion: {
            guard !next, current == visit, progress == 0 else { return }
            var settled = Transaction(animation: nil)
            settled.disablesAnimations = true
            withTransaction(settled) {
                mounted = false
                didClose()
            }
        }
    }
}

/// The stack receives the height of a window onto its one child: the whole child while open, `row` of it while closed.
/// Between the two the window's top edge leaves the row for the child's own top as its foot leaves the row for the
/// child's foot, so the row stays in it throughout and only ever moves one way.
private struct FilmLabRowFoldLayout: Layout {
    var fraction: CGFloat
    /// The row's place in the child, from the child's top.
    let row: (top: CGFloat, height: CGFloat)
    /// Reduce Motion: the window as it is at one end or the other, never between.
    let settled: Bool?
    var animatableData: CGFloat { get { fraction } set { fraction = newValue } }

    /// 0…1: a spring's overshoot opens the window no further than the child, and closes it no smaller than the row.
    private var shown: CGFloat { settled.map { $0 ? 1 : 0 } ?? min(1, max(0, fraction)) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let whole = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? whole.width, height: row.height + max(0, whole.height - row.height) * shown)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.minY - row.top * (1 - shown)), anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// A fold whose closed state is one row of its content, not nothing: opened, the content unfolds from that row — what
/// stands over the row comes down from under the heading, what stands under it is uncovered below — and the row itself
/// goes to its own place in it; closed, the same back. One copy of the content, so nothing in it is ever there twice.
/// `content` is given whether the rest of it (all but the row) is wanted at all, and the end it is on its way to (1 shown,
/// 0 not), for that rest to fade by with an animation of its own (`FilmLabBesideRow`); the row does not fade.
struct FilmLabRowFold<Content: View>: View {
    let open: Bool
    let rowTop: CGFloat
    let rowHeight: CGFloat
    @ViewBuilder let content: (_ mounted: Bool, _ shown: CGFloat) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var mounted: Bool
    @State private var progress: CGFloat
    @State private var visit = 0

    init(open: Bool, rowTop: CGFloat, rowHeight: CGFloat, @ViewBuilder content: @escaping (Bool, CGFloat) -> Content) {
        self.open = open; self.rowTop = rowTop; self.rowHeight = rowHeight; self.content = content
        _mounted = State(initialValue: open)
        _progress = State(initialValue: open ? 1 : 0)
    }

    private var fadeOnly: Bool { reduce || FilmLabModeMotion.calmCheck }

    var body: some View {
        // In Reduce Motion the whole room is there from the press to the end of the fade, as `FilmLabFold`'s is.
        let occupied = open || mounted
        FilmLabRowFoldLayout(fraction: progress, row: (rowTop, rowHeight), settled: fadeOnly ? occupied : nil) {
            VStack(spacing: 0) { content(occupied, progress) }
                .transaction { $0.animation = nil }
                .geometryGroup()
        }
        .clipped()
        .contentShape(Rectangle())
        .animation(FilmLabSectionMotion.animation(reduce), value: progress)
        .transaction { $0.disablesAnimations = false }
        .onChange(of: open) { _, next in reveal(next) }
    }

    private func reveal(_ next: Bool) {
        visit += 1
        let current = visit
        if next { mounted = true }
        withAnimation(FilmLabSectionMotion.animation(reduce), completionCriteria: .removed) {
            progress = next ? 1 : 0
        } completion: {
            guard !next, current == visit, progress == 0 else { return }
            var settled = Transaction(animation: nil)
            settled.disablesAnimations = true
            withTransaction(settled) { mounted = false }
        }
    }
}

struct FilmLabFoldChevron: View {
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let fadeOnly = reduce || FilmLabModeMotion.calmCheck
        Image(systemName: fadeOnly && open ? "chevron.down" : "chevron.right")
            .rotationEffect(.degrees(!fadeOnly && open ? 90 : 0))
            .contentTransition(.opacity)
            .animation(FilmLabSectionMotion.animation(reduce), value: open)
            .transaction { $0.disablesAnimations = false }
            .accessibilityHidden(true)
    }
}

// The marker covers the whole section, including its header. Sample its window-space presentation
// rectangle, so both section height and unintended motion of the header are visible in the trace.
extension View {
    func filmLabFoldCheck(_ page: String, section: String, enabled: Bool = true,
                          open: Bool, toggle: @escaping () -> Void) -> some View {
        background {
            if FilmLabFoldProbe.requested == page, enabled {
                FilmLabFoldProbe(page: page, section: section, open: open, toggle: toggle)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

private struct FilmLabFoldProbe: UIViewRepresentable {
    static let requested = FilmLabCheckArgs.value("--filmlab-fold-check")
    let page: String
    let section: String
    let open: Bool
    let toggle: () -> Void

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }
    func updateUIView(_ view: Marker, context: Context) { view.probe = self }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Marker, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Marker: UIView {
        var probe: FilmLabFoldProbe?
        private var run: Task<Void, Never>?
        private var finished = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            run?.cancel()
            guard window != nil, !finished else { return }
            run = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: .seconds(3))
                    guard let self, let first = self.probe else { return }
                    for n in 1...4 {
                        try Task.checkCancellation()
                        guard let current = self.probe else { return }
                        let began = CACurrentMediaTime()
                        self.sample(n)
                        self.log("toggle n=\(n) targetOpen=\(!current.open)")
                        current.toggle()
                        repeat {
                            try await Task.sleep(for: .milliseconds(33))
                            self.sample(n)
                        } while CACurrentMediaTime() - began < 0.85
                        if n < 4 {
                            try await Task.sleep(for: .seconds(max(0, 1.5 - (CACurrentMediaTime() - began))))
                        }
                    }
                    self.log("done restored=\(self.probe?.open == first.open)")
                    self.finished = true
                } catch { /* The section left the window. */ }
            }
        }

        private func sample(_ n: Int) {
            guard let window, let probe else { return }
            let rect: CGRect
            let source: String
            if let layer = layer.presentation(), let target = window.layer.presentation() {
                rect = layer.convert(layer.bounds, to: target)
                source = "presentation"
            } else {
                rect = convert(bounds, to: window)
                source = "layout"
            }
            log(String(format: "sample n=%d open=%@ y=%.2f height=%.2f source=%@",
                       n, String(probe.open), rect.minY, rect.height, source))
        }

        private func log(_ event: String) {
            guard let probe else { return }
            let time = String(format: "%.6f", CACurrentMediaTime())
            let line = "[filmlab-fold] t=\(time) page=\(probe.page) section=\(probe.section) \(event)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }
}
