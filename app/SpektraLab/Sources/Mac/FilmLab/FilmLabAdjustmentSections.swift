// Column-only disclosure chrome. Keep the shared controls and other pages' FoldHeader untouched.
import SwiftUI

@MainActor
enum FilmLabSectionMotion {
    static func animation(_ reduce: Bool) -> Animation {
        reduce || FilmLabModeMotion.calmCheck ? .easeOut(duration: 0.18)
            : .spring(response: 0.42, dampingFraction: 0.86)
    }
}

/// Restore the column's layout animation as well as each body's reveal after ShellContent clears it.
/// Only disclosure values belong here: a reorder's live pointer offset must remain immediate.
private struct FilmLabFoldAnimation<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            // Reduced motion leaves geometry immediate; each body still owns its opacity fade.
            .animation(reduce || FilmLabModeMotion.calmCheck ? nil : FilmLabSectionMotion.animation(false), value: value)
            .transaction { $0.disablesAnimations = false }
    }
}

extension View {
    func filmLabFoldAnimation<Value: Equatable>(value: Value) -> some View {
        modifier(FilmLabFoldAnimation(value: value))
    }
}

/// Measure the content at its natural height, then reveal that height from the header down.
/// This layout stays in the stack while closing. A removal transition's outgoing drawing no longer
/// reserves a place there, even when its modifier is animating a layout inside that drawing.
private struct FilmLabRevealLayout: Layout {
    var progress: CGFloat
    var fadeOnly: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width,
                      height: size.height * (fadeOnly ? 1 : max(0, min(1, progress))))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                             proposal: .init(width: bounds.width, height: nil))
    }
}

struct FilmLabFoldBody<Content: View>: View {
    let open: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var mounted: Bool
    @State private var progress: CGFloat
    @State private var visit = 0

    init(open: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.open = open; self.content = content
        _mounted = State(initialValue: open)
        _progress = State(initialValue: open ? 1 : 0)
    }

    private var fadeOnly: Bool { reduce || FilmLabModeMotion.calmCheck }

    var body: some View {
        FilmLabRevealLayout(progress: progress, fadeOnly: fadeOnly) {
            if mounted {
                VStack(spacing: 0, content: content)
                    // Keep controls at their natural height; only the outer layout and clip fold.
                    .transaction { $0.animation = nil }
                    .geometryGroup()
                    .transition(.identity)
            }
        }
        .clipped()
        .opacity(Double(max(0, min(1, progress))))
        .allowsHitTesting(open)
        .accessibilityHidden(!open)
        .animation(FilmLabSectionMotion.animation(reduce), value: progress)
        // The kept stock panel disables inherited animations. Restore only this value-scoped disclosure.
        .transaction { $0.disablesAnimations = false }
        .onChange(of: open) { _, next in reveal(next) }
        .onChange(of: fadeOnly) { _, _ in reveal(open) }
    }

    private func reveal(_ next: Bool) {
        visit += 1
        let closingVisit = visit
        // Mount before animating, without an insertion transition. The retained layout already has
        // progress zero, so it can measure the new content at full height without exposing it.
        if next {
            var immediate = Transaction(animation: nil)
            immediate.disablesAnimations = true
            withTransaction(immediate) { mounted = true }
        }
        withAnimation(FilmLabSectionMotion.animation(reduce), completionCriteria: .removed) {
            progress = next ? 1 : 0
        } completion: {
            // A close reversed halfway must never unmount the reopened controls. Use the animation's
            // actual completion, not a timer, and invalidate old completions on every new target.
            guard !next, visit == closingVisit, progress == 0 else { return }
            var immediate = Transaction(animation: nil)
            immediate.disablesAnimations = true
            withTransaction(immediate) { mounted = false }
        }
    }
}

/// Stock grids own a viewport and demand-only images. Removing one, or proposing zero height to it,
/// changes that demand before the outgoing drawing is gone. Keep its full viewport mounted; only
/// the outer clip folds. The next card follows that clip's height, not an outgoing transition's bounds.
struct FilmLabStockFoldBody<Content: View>: View {
    let open: Bool
    let height: CGFloat
    let didClose: () -> Void
    @ViewBuilder var content: (CGFloat) -> Content
    @State private var viewportHeight: CGFloat
    private struct Target: Equatable { let open: Bool; let height: CGFloat }

    init(open: Bool, height: CGFloat, didClose: @escaping () -> Void,
         @ViewBuilder content: @escaping (CGFloat) -> Content) {
        self.open = open; self.height = height; self.didClose = didClose; self.content = content
        _viewportHeight = State(initialValue: height)
    }

    var body: some View {
        VStack(spacing: 0) { content(max(height, viewportHeight)) }
            .frame(height: max(height, viewportHeight), alignment: .top)
            // A fold/redistribution changes the clip, never the grid's viewport at each animation step.
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            // A strip below the folding one rides with its card: without this its rows jump to the end place at once.
            .geometryGroup()
            // Change in the fold's update, under the panel's value-scoped animation. A grip's
            // height-only update stays immediate; no animation is introduced by this body.
            .frame(height: open ? height : 0, alignment: .top)
            .clipped()
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
            .onChange(of: Target(open: open, height: height)) { old, next in
                // Hidden size changes must not complete an in-flight close early.
                guard old.open || next.open else { return }
                viewportHeight = max(viewportHeight, next.height)
            }
            .task(id: Target(open: open, height: height)) {
                // Keep the larger viewport and its images until the clip settles. Reopening or
                // resizing cancels this visit, so an old close cannot release a live strip.
                do { try await Task.sleep(for: .milliseconds(600)) }
                catch { return }
                guard !Task.isCancelled else { return }
                viewportHeight = height
                if !open { didClose() }
            }
    }
}

private struct FilmLabAdjustmentCard: ViewModifier {
    var nested: Bool
    func body(content: Content) -> some View {
        content
            // Faint enough that the controls' own fills still stand out; the border does the separating.
            .background(nested ? Theme.panel.opacity(0.6) : Theme.card.opacity(0.4),
                        in: RoundedRectangle(cornerRadius: nested ? 7 : 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: nested ? 7 : 10, style: .continuous)
                    .strokeBorder(Theme.field, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .leading) {
                if nested { Capsule().fill(Theme.rule).frame(width: 2).padding(.vertical, 8).allowsHitTesting(false) }
            }
            // A background, never a clip: controls retain their hit areas and shadows.
            .padding(.leading, nested ? 12 : 4).padding(.trailing, 4).padding(.vertical, 3)
            // switch6's per-card entrance when the column changes mode; inert otherwise.
            .filmLabColumnCard()
    }
}

extension View {
    func filmLabAdjustmentCard(nested: Bool = false) -> some View { modifier(FilmLabAdjustmentCard(nested: nested)) }
}

struct FilmLabSectionTitle: View {
    let text: String
    let open: Bool
    init(_ text: String, open: Bool) { self.text = text; self.open = open }
    var body: some View {
        Text(text).font(Theme.Font.ui(13.5, .semibold))
            .foregroundStyle(open ? Theme.text : Theme.secondaryText).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(open ? L("Open") : L("Closed"))
    }
}

struct FilmLabAdjustmentHeader<Label: View, Accessory: View>: View {
    let open: Bool
    let symbol: String
    var indent: CGFloat = 0
    let toggle: () -> Void
    @ViewBuilder var label: () -> Label
    @ViewBuilder var accessory: () -> Accessory
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: (reduce || FilmLabModeMotion.calmCheck) && open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.secondaryText)
                .rotationEffect(.degrees(reduce || FilmLabModeMotion.calmCheck ? 0 : open ? 90 : 0))
                .contentTransition(.opacity)
                .frame(width: 12).accessibilityHidden(true)
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(open ? Theme.text : Theme.secondaryText)
                .frame(width: 22, height: 22)
                .background(Theme.field.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            label().layoutPriority(1)
            Spacer(minLength: 0)
            accessory()
        }
        .padding(.leading, 10 + indent).padding(.trailing, 12)
        .frame(height: 32)
        .background(hovering ? Theme.field.opacity(0.4) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { withAnimation(FilmLabSectionMotion.animation(reduce), toggle) }
        .animation(FilmLabSectionMotion.animation(reduce), value: open)
        // The kept stock panel disables inherited animations. Restore only this value-scoped disclosure.
        .transaction { $0.disablesAnimations = false }
    }
}

extension FilmLabAdjustmentHeader where Accessory == EmptyView {
    init(open: Bool, symbol: String, indent: CGFloat = 0, toggle: @escaping () -> Void,
         @ViewBuilder label: @escaping () -> Label) {
        self.init(open: open, symbol: symbol, indent: indent, toggle: toggle, label: label) { EmptyView() }
    }
}

/// Same signature as the old column header; used only by Develop / Grade adjustment sections.
struct FilmLabSectionHeader<Accessory: View>: View {
    let title: String
    let folded: Bool
    let id: String
    var rule = true
    var indent: CGFloat = 0
    var value: String? = nil
    let toggleFold: () -> Void
    @ViewBuilder var accessory: () -> Accessory
    static var height: CGFloat { 32.5 }

    var body: some View {
        FilmLabAdjustmentHeader(open: !folded, symbol: Self.symbol(id), indent: indent, toggle: toggleFold) {
            HStack(spacing: 5) {
                FilmLabSectionTitle(title, open: !folded).fixedSize(horizontal: true, vertical: false)
                if let value, !value.isEmpty {
                    Text(value).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                }
            }
        } accessory: { accessory() }
        .padding(.top, rule ? 0.5 : 0)
        .help(folded ? L("Show the controls") : L("Fold the controls away"))
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: folded ? L("Show the controls") : L("Fold the controls away"), toggleFold)
        .accessibilityIdentifier("v5.develop.fold." + id)
        .id("filmlab.section." + id)
        .modifier(FilmLabSectionCheck(id: id, open: !folded, toggle: toggleFold))
    }

    private static func symbol(_ id: String) -> String {
        switch id {
        case "histogram": "chart.bar.xaxis"
        case "film": "film"
        case "paper": "photo"
        case "decode": "sun.max"
        case "hdr": "sun.max.circle"
        case "effects": "circle.dotted"
        case "film-format", "film-size": "viewfinder"
        default: "slider.horizontal.3"
        }
    }
}

extension FilmLabSectionHeader where Accessory == EmptyView {
    init(title: String, folded: Bool, id: String, rule: Bool = true, indent: CGFloat = 0,
         value: String? = nil, toggleFold: @escaping () -> Void) {
        self.init(title: title, folded: folded, id: id, rule: rule, indent: indent, value: value,
                  toggleFold: toggleFold) { EmptyView() }
    }
}

/// Check-only, once per id per launch. Use a scratch user home when capturing persisted UI state.
struct FilmLabSectionCheck: ViewModifier {
    let id: String
    let open: Bool
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @MainActor private static var visited: Set<String> = []
    func body(content: Content) -> some View {
        content.task {
            guard Self.visited.insert(id).inserted else { return }
            let help = FilmLabCheckArgs.value("--filmlab-help")
            let helpOpen = (id == "decode" && ["enlarger", "edr"].contains(help ?? ""))
                || (id == "hdr" && help == "edr")
            @MainActor func contains(_ arg: String) -> Bool {
                FilmLabCheckArgs.value(arg)?.split(separator: ",").contains(Substring(id)) == true
            }
            let desired: Bool? = helpOpen || contains("--filmlab-section-open") ? true
                : contains("--filmlab-section-folded") ? false : nil
            if let desired, desired != open { toggle() }
            guard let spec = FilmLabCheckArgs.value("--filmlab-section-toggle")?.split(separator: ":"),
                  spec.count == 2, spec[0] == Substring(id), let delay = Double(spec[1]),
                  delay.isFinite, delay >= 0 else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            withAnimation(FilmLabSectionMotion.animation(reduce), toggle)
        }
    }
}

/// Launch-only navigation for captures; never stored as a new preference.
@MainActor
enum FilmLabSectionChecks {
    static var gradeTab: FilmLabGradeTab? {
        FilmLabCheckArgs.value("--filmlab-grade-tab").flatMap(FilmLabGradeTab.init(rawValue:))
    }
    static var focus: String? {
        if let id = FilmLabCheckArgs.value("--filmlab-section-focus") { return id }
        switch FilmLabCheckArgs.value("--filmlab-help") {
        case "edr": return "hdr"
        case "enlarger": return "enlarger"
        default: return nil
        }
    }
    @MainActor static func focus(in reader: ScrollViewProxy) async {
        guard let id = focus else { return }
        do { try await Task.sleep(for: .seconds(0.8)) } catch { return }
        // The containing Decode opens first; its child header now has a layout place to scroll to.
        reader.scrollTo("filmlab.section." + id, anchor: .top)
    }
}
