// Column-only disclosure chrome. Keep the shared controls and other pages' FoldHeader untouched.
import SwiftUI

@MainActor
enum FilmLabSectionMotion {
    static func animation(_ reduce: Bool) -> Animation {
        reduce || FilmLabModeMotion.calmCheck ? .easeOut(duration: 0.18)
            : .spring(response: 0.42 * FilmLabSpring.slow, dampingFraction: 0.86) // 1 but for a check's `--filmlab-mode-slow`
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

// Existing section bodies use the column's single disclosure implementation.
typealias FilmLabFoldBody<Content: View> = FilmLabFold<Content>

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
        let viewport = max(height, viewportHeight)
        FilmLabFold(open: open, height: height, keepMounted: true, didClose: didClose) {
            content(viewport)
                .transaction { $0.animation = nil; $0.disablesAnimations = true }
        }
        .onChange(of: Target(open: open, height: height)) { old, next in
            guard old.open || next.open else { return }
            viewportHeight = max(viewportHeight, next.height)
        }
        .task(id: Target(open: open, height: height)) {
            // The grid may shrink to the new split once the visible clip has settled.
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            viewportHeight = height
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
            FilmLabFoldChevron(open: open).font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 12)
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
        // 导出's sections, each its own (the owner, 2026-12-26: 「把小图标改成对应的，而不是全删掉」 — all of them wore
        // the sliders below, which said nothing): where it goes, the border, the mark's QR code, the camera, the folder.
        // 用在哪儿 is a signpost, not the paper plane: that one is 发给朋友's in the list under it, and one glyph twice
        // on a page is the repetition this pass removes.
        case "export.presets": "signpost.right"
        case "export.file": "doc"
        case "export.credit": "signature"
        case "export.frame": "square.inset.filled"
        case "export.creditMark": "qrcode"
        case "export.cameraCaption": "camera"
        case "export.save": "folder"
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
        // The perf tour presses a header by the closure its own tap runs (`FilmLabPerfTour`'s `menu:fold:`).
        if FilmLabPerfTour.enabled { FilmLabTourHooks.folds[id] = (open, toggle) }
        return content.task {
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

/// What the perf tour presses (`menu:` steps): each section header's own fold closure, and 个性化's switches' bindings.
@MainActor
enum FilmLabTourHooks {
    static var folds: [String: (open: Bool, toggle: () -> Void)] = [:]
    static var switches: [String: Binding<Bool>] = [:]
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
