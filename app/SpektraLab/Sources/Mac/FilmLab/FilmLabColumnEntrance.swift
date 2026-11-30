// 图库 → an editing workspace. One plain plate guards incomplete geometry; the actual cards rise,
// rather than revealing stationary content through fading covers. Drawing transforms never alter the photo gate.
import SwiftUI
import UIKit

@MainActor
enum FilmLabColumnEntrance {
    static let off = CommandLine.arguments.contains("--filmlab-column-entrance-off")
    static let slow: Double = {
        let n = FilmLabCheckArgs.value("--filmlab-column-entrance-slow").flatMap(Double.init) ?? 1
        return n.isFinite ? max(0.1, n) : 1
    }()
    static var pending: Ticket?
    static var ownsPageVeil = false
    @MainActor @Observable final class Ticket {
        let press = FilmLabModeProbe.columnPress ?? CACurrentMediaTime()
        let frame: LibraryFrame.ID?
        var appeared: CFTimeInterval?
        @ObservationIgnored var finished = false
        var ready = false
        var mode: WorkspaceMode = .develop
        @ObservationIgnored weak var view: FilmLabColumnVeils?
        init(frame: LibraryFrame.ID?) { self.frame = frame }
        func log(_ text: String) { FilmLabColumnProbe.entrance(text, press: press) }
    }
    /// Before flight preparation (also before its cache-miss exit); launch/develop and photo switches never arm it.
    static func arm(frame: LibraryFrame.ID?, inLibrary: Bool) {
        pending = nil; ownsPageVeil = false
        guard !off, !FilmLabModeMotion.still, inLibrary else { return }
        pending = Ticket(frame: frame)
    }
    @MainActor final class Visit {
        private var checked = false
        private var ticket: Ticket?
        private var frame: LibraryFrame.ID?
        func take(frame: LibraryFrame.ID, mode: WorkspaceMode) -> Ticket? {
            if !checked {
                checked = true; self.frame = frame
                if let asked = pending, asked.frame == nil || asked.frame == frame {
                    pending = nil
                    if mode != .library { asked.mode = mode; ticket = asked; ownsPageVeil = true }
                }
            }
            return self.frame == frame && mode == ticket?.mode && ticket?.finished == false ? ticket : nil
        }
    }
    enum Section: Int, CaseIterable { case histogram, layers, film, paper, decode, grain, viewport, fallback }
    struct Bounds: PreferenceKey {
        static var defaultValue: [Section: [Anchor<CGRect>]] { [:] }
        static func reduce(value: inout [Section: [Anchor<CGRect>]], nextValue: () -> [Section: [Anchor<CGRect>]]) {
            value.merge(nextValue(), uniquingKeysWith: +)
        }
    }
}

extension View {
    func filmLabColumnSection(_ section: FilmLabColumnEntrance.Section) -> some View {
        // A viewport contains the film/paper/decode anchors. A fresh anchorPreference value here replaced that
        // entire subtree's dictionary with just .viewport; transform the accumulated value instead.
        modifier(FilmLabColumnSectionCard(section: section))
        .environment(\.filmLabColumnRiseIndex, section == .viewport ? FilmLabColumnEntrance.Section.film.rawValue
                     : section == .fallback ? nil : section.rawValue)
        .transformAnchorPreference(key: FilmLabColumnEntrance.Bounds.self, value: .bounds) { value, anchor in
            value[section, default: []].append(anchor)
        }
    }
    func filmLabColumnEntrance(_ visit: FilmLabColumnEntrance.Visit, frame: LibraryFrame.ID,
                               mode: WorkspaceMode, stock: Bool, layers: Bool, grain: Bool) -> some View {
        modifier(FilmLabColumnEntranceHost(ticket: visit.take(frame: frame, mode: mode), stock: stock, layers: layers, grain: grain))
    }
}

private struct FilmLabColumnEntranceHost: ViewModifier {
    let ticket: FilmLabColumnEntrance.Ticket?
    let stock: Bool, layers: Bool, grain: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var done = false
    func body(content: Content) -> some View {
        content
        .environment(\.filmLabColumnEntranceTicket, ticket)
        .overlayPreferenceValue(FilmLabColumnEntrance.Bounds.self) { anchors in
            if let ticket, !done {
                GeometryReader { room in
                    let frames = anchors.mapValues { $0.map { room[$0] }.reduce(CGRect.null) { $0.union($1) } }
                    let required: Set<FilmLabColumnEntrance.Section> = ticket.mode == .develop || ticket.mode == .edit
                        ? Set([.histogram]).union(stock ? [.film, .paper, .decode, .viewport] : [])
                            .union(layers ? [.layers] : []).union(grain ? [.grain] : [])
                        : [.fallback]
                    FilmLabColumnVeilPlate(ticket: ticket, frames: frames, required: required,
                                           reduce: reduce || FilmLabModeMotion.calmCheck, done: { done = true })
                        .frame(width: room.size.width, height: room.size.height)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
                .onAppear {
                    if ticket.appeared == nil { ticket.appeared = CACurrentMediaTime() }
                    ticket.view?.start()
                }
            }
        }
    }
}

private struct FilmLabColumnVeilPlate: UIViewRepresentable {
    let ticket: FilmLabColumnEntrance.Ticket
    let frames: [FilmLabColumnEntrance.Section: CGRect]
    let required: Set<FilmLabColumnEntrance.Section>
    let reduce: Bool
    let done: () -> Void
    func makeUIView(context: Context) -> FilmLabColumnVeils { FilmLabColumnVeils(ticket: ticket, done: done) }
    func updateUIView(_ view: FilmLabColumnVeils, context: Context) {
        view.frames = frames; view.required = required; view.reduce = reduce; view.start()
    }
    static func dismantleUIView(_ view: FilmLabColumnVeils, coordinator: ()) { view.finish("unmounted") }
}

@MainActor
final class FilmLabColumnVeils: UIView {
    private let ticket: FilmLabColumnEntrance.Ticket
    private var done: (() -> Void)?
    var frames: [FilmLabColumnEntrance.Section: CGRect] = [:]
    var required: Set<FilmLabColumnEntrance.Section> = []
    var reduce = false
    private var installed = false
    private var initialSize = CGSize.zero
    private var link: CADisplayLink?
    private var ticked = false
    private var lifted = false
    private var attempts = 0
    private var fallback = false
    private var overdue = false
    init(ticket: FilmLabColumnEntrance.Ticket, done: @escaping () -> Void) {
        self.ticket = ticket; self.done = done
        super.init(frame: .zero)
        isUserInteractionEnabled = false; accessibilityElementsHidden = true; clipsToBounds = true
        // Covers the first frame even if the stock GeometryReader's anchors reach the host one update later.
        backgroundColor = UIColor(Theme.background)
        ticket.view = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, link == nil, !ticked, !ticket.finished {
            let l = CADisplayLink(target: self, selector: #selector(firstTick(_:)))
            l.add(to: .main, forMode: .common); link = l
            start()
            // A section that never reports its geometry must not keep the column hidden: after this, rise anyway.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, !self.installed, !self.ticket.finished else { return }
                self.overdue = true; self.start()
            }
        }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if installed, bounds.size != initialSize { finish("resize") } else { start() }
    }
    func start() {
        attempts += 1
        let missing = required.filter { frames[$0] == nil }.sorted { $0.rawValue < $1.rawValue }
        let invalid = required.filter { frames[$0] != nil && !valid(frames[$0]) }.sorted { $0.rawValue < $1.rawValue }
        let complete = !required.isEmpty && missing.isEmpty && invalid.isEmpty
        if FilmLabColumnProbe.enabled {
            let names = required.sorted { $0.rawValue < $1.rawValue }
            let have = names.filter { valid(frames[$0]) }
            let geometry = frames.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key):\($0.value)" }.joined(separator: ";")
            ticket.log("start attempt=\(attempts) bounds=\(bounds) window=\(window != nil) appearedMedia=\(ticket.appeared ?? 0) installed=\(installed) ticked=\(ticked) finished=\(ticket.finished) required=\(names) have=\(have) missing=\(missing) invalid=\(invalid) frames=[\(geometry)]")
        }
        guard !ticket.finished, !installed, window != nil, valid(bounds),
              ticket.appeared != nil || ticked || overdue, complete || overdue else { return }
        installed = true; initialSize = bounds.size
        fallback = !complete
        // Keep the plain cover until the required sections have geometry. The first display callback may precede
        // the stock anchors; it is a probe sample, not permission to reveal an incomplete layout.
        ticket.log("geometry-ready fallback=\(fallback) missing=\(missing) invalid=\(invalid)")
        lift()
    }

    private func lift() {
        guard installed, !lifted, !ticket.finished else { return }
        lifted = true
        let scale = FilmLabColumnEntrance.slow * FilmLabModeMotion.slow
        // Publish outside UIViewRepresentable's update/layout. Cards start from opacity 0, so this plain plate
        // can disappear without a cover fade. The first visible movement is their own 14 pt rise.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.ticket.finished else { return }
            self.ticket.ready = true
            self.backgroundColor = .clear
            self.ticket.log("rise ready media=\(CACurrentMediaTime()) scale=\(scale) reduce=\(self.reduce)")
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.reduce ? 0.25 : 0.95) * scale) { [weak self] in
                self?.finish("completed-rise")
            }
        }
    }
    private func valid(_ rect: CGRect?) -> Bool {
        rect.map { !$0.isNull && !$0.isInfinite && $0.width > 0 && $0.height > 0 } ?? false
    }
    @objc private func firstTick(_ display: CADisplayLink) {
        ticked = true; link?.invalidate(); link = nil
        ticket.log("first-display media=\(CACurrentMediaTime()) displayTimestamp=\(display.timestamp) appearedMedia=\(ticket.appeared ?? 0)")
        if !installed { start() }
    }
    func finish(_ reason: String) {
        guard !ticket.finished else { return }
        ticket.finished = true; link?.invalidate(); link = nil
        // Cards wait for `ready` at opacity 0: every way out (a resize, an unmount) lets them come.
        if !ticket.ready { DispatchQueue.main.async { [ticket] in ticket.ready = true } }
        ticket.log("rise finished reason=\(reason) media=\(CACurrentMediaTime())")
        isHidden = true
        let completion = done; done = nil
        // Dismantling already removes the hierarchy; don't write SwiftUI state from dismantleUIView.
        if reason != "unmounted" { DispatchQueue.main.async { completion?() } }
    }
}

private struct FilmLabColumnRiseIndexKey: EnvironmentKey {
    static let defaultValue: Int? = nil
}
private struct FilmLabColumnRisingKey: EnvironmentKey {
    static let defaultValue = false
}
private struct FilmLabColumnEntranceKey: EnvironmentKey {
    static var defaultValue: FilmLabColumnEntrance.Ticket? { nil }
}
extension EnvironmentValues {
    var filmLabColumnRising: Bool {
        get { self[FilmLabColumnRisingKey.self] }
        set { self[FilmLabColumnRisingKey.self] = newValue }
    }
    var filmLabColumnRiseIndex: Int? {
        get { self[FilmLabColumnRiseIndexKey.self] }
        set { self[FilmLabColumnRiseIndexKey.self] = newValue }
    }
    var filmLabColumnEntranceTicket: FilmLabColumnEntrance.Ticket? {
        get { self[FilmLabColumnEntranceKey.self] }
        set { self[FilmLabColumnEntranceKey.self] = newValue }
    }
}

/// Histogram/layers carry their switch card at the conditional call site. Stock's cached drawing switches as one
/// outer layer; the library rise carries its viewport (including film/paper/decode) as one, with grain separate.
private struct FilmLabColumnSectionCard: ViewModifier {
    let section: FilmLabColumnEntrance.Section
    func body(content: Content) -> some View {
        let active = section == .film || section == .paper || section == .decode || section == .grain || section == .viewport
        content.modifier(FilmLabColumnRise(active: active))
    }
}

struct FilmLabColumnRise: ViewModifier {
    var active = true
    @Environment(\.filmLabColumnEntranceTicket) private var ticket
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.filmLabColumnRiseIndex) private var index
    @Environment(\.filmLabColumnRising) private var rising
    @State private var gone: CGFloat = 1
    @State private var y: CGFloat = 0
    func body(content: Content) -> some View {
        let calm = FilmLabSpring.reduced(reduce)
        let ownsRise = active && !rising
        let amount: CGFloat = ownsRise && ticket != nil && !FilmLabModeMotion.still ? gone : 0
        let scale = FilmLabColumnEntrance.slow * FilmLabModeMotion.slow
        let row = index.map(Double.init) ?? min(max(Double(y / 80), 0), 5)
        let delay = calm ? 0 : row * 0.045 * scale
        let animation: Animation? = FilmLabModeMotion.still ? nil : calm
            ? .easeOut(duration: 0.15 * scale)
            : .spring(response: 0.38 * scale, dampingFraction: 0.80).delay(delay)
        // Keep the same content tree while the enclosing block discovers its cards.
        // Suppression changes drawing and the ready trigger, never content identity.
        content
            // An explicit section order needs no Y sample. Keep the measurement modifier installed either way:
            // a later index must not replace the subtree, including the export preview's onDisappear owner.
            .onGeometryChange(for: CGFloat?.self) { index == nil ? $0.frame(in: .named("FilmLab.column")).minY : nil } action: {
                if let y = $0 { self.y = y }
            }
            .environment(\.filmLabColumnRising, rising || active)
            .modifier(FilmLabColumnRiseEffect(gone: amount, calm: calm))
            .animation(animation, value: gone)
            .transaction { $0.disablesAnimations = false }
            .onChange(of: ticket?.ready == true && ownsRise, initial: true) { _, ready in
                guard ready else { return }
                ticket?.log("card y=\(y) rise=\(calm ? 0 : 14) delayMS=\(delay * 1000)")
                gone = 0
            }
    }
}

private struct FilmLabColumnRiseEffect: ViewModifier, Animatable {
    var gone: CGFloat
    let calm: Bool
    var animatableData: CGFloat {
        get { gone }
        set { gone = newValue }
    }
    func body(content: Content) -> some View {
        content.opacity(min(max(1 - gone, 0), 1))
            .visualEffect { [y = calm ? 0 : 14 * gone] effect, _ in effect.offset(y: y) }
            .transaction { $0.animation = nil }
    }
}
