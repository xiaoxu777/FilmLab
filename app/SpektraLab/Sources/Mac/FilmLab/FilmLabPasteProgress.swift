import SwiftUI

/// A bounded preview queue cannot use the scheduler's count as its batch's remaining work.
@MainActor @Observable
final class FilmLabPasteBatch {
    let id = UUID()
    let total: Int
    let began = Date()
    var applied = 0
    var showingDone = false
    var demoFraction: Double?
    var isDemo: Bool { demoFraction != nil }
    var editsSaved = false
    // Keep the last application unit pending until the serial writer acknowledges the paste.
    var frames: Int { min(applied, max(0, total - (editsSaved ? 0 : 1))) }
    var finished = 0
    private(set) var previewBegan: Date?
    private var estimateState = FilmLabRateEstimate()
    private var pending: Set<UUID> = []
    private var completed: Set<UUID> = []
    init(total: Int) { self.total = total }
    func register(_ ids: [UUID]) {
        if !ids.isEmpty, previewBegan == nil { previewBegan = Date() }
        pending.formUnion(ids.filter { !completed.contains($0) })
    }
    func owes(_ id: UUID) -> Bool { pending.contains(id) }
    var previewsPending: Int { pending.count }
    var isFinished: Bool { editsSaved && pending.isEmpty }
    func complete(_ id: UUID) {
        guard pending.remove(id) != nil, completed.insert(id).inserted else { return }
        finished += 1
        updateEstimate()
    }
    func updateEstimate() {
        guard let previewBegan else { return }
        estimateState.sample(remaining: remaining, completed: finished, elapsed: Date().timeIntervalSince(previewBegan))
    }
    var remaining: Int { max(0, total - frames) + pending.count }
    var fraction: Double {
        if let demoFraction { return demoFraction }
        return 0.15 * min(1, Double(frames) / Double(max(total, 1))) +
        0.85 * (pending.isEmpty ? (frames >= total ? 1 : 0) : Double(finished) / Double(max(1, finished + remaining)))
    }
    var estimate: String { FilmLabRemainingTime.words(seconds: estimateState.seconds) }
}

/// Shared by paste and import. Overall throughput carries 90% of the estimate; a slow
/// short stretch cannot erase the work already measured. Sample every five seconds; admit only sustained, substantial rises.
struct FilmLabRateEstimate: Equatable, Sendable {
    private(set) var seconds: Double?
    private var lastElapsed = 0.0, lastCount = 0, recent = 0.0
    private var higherSince: Double?, higherFloor: Double?
    mutating func sample(remaining: Int, completed: Int, elapsed: Double) {
        guard elapsed >= 5, completed >= 3, elapsed - lastElapsed >= 5 else { return }
        let measured = Double(max(0, completed - lastCount)) / max(0.001, elapsed - lastElapsed)
        recent = recent == 0 ? measured : 0.25 * measured + 0.75 * recent
        let overall = Double(completed) / max(0.001, elapsed)
        let candidate = Double(max(0, remaining)) / max(0.001, 0.9 * overall + 0.1 * recent)
        // Ignore modest fluctuations entirely. A 20% increase must persist for a full minute;
        // then accept the supported estimate once, rather than climbing at every sample.
        if let shown = seconds, candidate >= shown * 1.2, candidate > shown {
            if higherSince == nil { higherSince = elapsed; higherFloor = candidate }
            higherFloor = min(higherFloor ?? candidate, candidate)
            if elapsed - (higherSince ?? elapsed) >= 60 {
                seconds = higherFloor ?? candidate
                higherSince = nil; higherFloor = nil
            }
        } else {
            if seconds == nil || candidate < (seconds ?? candidate) { seconds = candidate }
            higherSince = nil; higherFloor = nil
        }
        lastElapsed = elapsed; lastCount = completed
    }
}

@MainActor enum FilmLabRemainingTime {
    nonisolated static func words(seconds: Double?) -> String {
        guard let seconds, seconds.isFinite else { return L("Estimating…") }
        if seconds < 60 { return L("Less than 1 minute left") }
        return L("About \(Int(ceil(seconds / 60))) minutes left")
    }
    static func animation(reduce: Bool) -> Animation {
        reduce ? .easeOut(duration: 0.18) : .spring(response: 0.42, dampingFraction: 0.78)
    }
    static func transition(reduce: Bool) -> AnyTransition {
        let insertion: AnyTransition = reduce ? AnyTransition.opacity : AnyTransition.scale(scale: 0.92).combined(with: .opacity)
        let removal: AnyTransition = reduce ? AnyTransition.opacity : AnyTransition.scale(scale: 0.98).combined(with: .opacity)
        return .asymmetric(insertion: insertion, removal: removal.animation(.easeOut(duration: 0.14)))
    }
}

struct FilmLabPasteProgress: View {
    var cardWidth = MacMetric.pt(300)
    @Environment(AppServices.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let batch = MacLibraryActions.shared.pasteProgress
        VStack {
            if let batch {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    VStack(alignment: .leading, spacing: MacMetric.pt(10)) {
                        if batch.showingDone {
                            Label(L("Applied to \(batch.applied.formatted()) photos"), systemImage: "checkmark.circle.fill")
                                .font(MacMetric.font(14, .semibold)).foregroundStyle(Theme.labelGreen)
                                .fixedSize(horizontal: false, vertical: true).transition(.opacity.animation(.easeOut(duration: 0.18)))
                        } else {
                            Text(L("Pasting settings onto \(batch.total.formatted()) photos"))
                                .font(MacMetric.font(14, .semibold)).fixedSize(horizontal: false, vertical: true)
                            GeometryReader { line in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Theme.field)
                                    Capsule().fill(Theme.accent).frame(width: line.size.width * batch.fraction.clamped(to: 0...1))
                                }
                            }
                            .frame(height: MacMetric.pt(3))
                            .animation(reduce ? nil : .easeOut(duration: 0.25), value: batch.fraction)
                            HStack {
                                Text(batch.estimate).foregroundStyle(Theme.secondaryText)
                                Spacer()
                                Button(L("Stop")) {
                                    if batch.isDemo { MacLibraryActions.shared.stopPasteDemo() }
                                    else { MacLibraryActions.shared.stopPreviews(model: model) }
                                }.buttonStyle(.plain)
                            }
                            .font(MacMetric.font(11.5))
                        }
                    }
                    .padding(MacMetric.pt(14)).frame(width: cardWidth)
                    .foregroundStyle(Theme.text)
                    .background(Theme.popover, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.rule, lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 5)
                    .onChange(of: clock.date, initial: true) { _, _ in batch.updateEstimate() }
                    .animation(reduce ? nil : FilmLabRemainingTime.animation(reduce: false), value: batch.showingDone)
                }
                .onAppear { MacPerfProbe.shared?.pasteProgressEvent("pasteCardShown", batch: batch) }
                .onDisappear { MacPerfProbe.shared?.pasteProgressEvent("pasteCardHidden", batch: batch) }
                .transition(FilmLabRemainingTime.transition(reduce: reduce))
            }
        }
        .animation(FilmLabRemainingTime.animation(reduce: reduce), value: batch?.id)
    }
}

/// Hidden library and develop pages stay mounted together. Keep their strip reports separate;
/// the router chooses which report belongs to the picture in front.
@MainActor @Observable final class FilmLabPhotosArea {
    static let shared = FilmLabPhotosArea()
    private(set) var grid: CGRect?
    private(set) var preview: CGRect?
    private(set) var libraryStrip: CGRect?
    private(set) var developStrip: CGRect?
    private(set) var libraryFoot: CGRect?
    var rect: CGRect? {
        guard let grid else { return preview }
        return preview.map { grid.union($0) } ?? grid
    }
    func set(_ rect: CGRect?, preview: Bool = false) {
        guard rect.map(Self.valid) != false else { return }
        if preview { if self.preview != rect { self.preview = rect } }
        else if grid != rect { grid = rect }
    }
    func setStrip(_ rect: CGRect?, develop: Bool) {
        guard rect.map(Self.valid) != false else { return }
        if develop { if developStrip != rect { developStrip = rect } }
        else if libraryStrip != rect { libraryStrip = rect }
    }
    func setLibraryFoot(_ rect: CGRect?) {
        guard rect.map(Self.valid) != false else { return }
        if libraryFoot != rect { libraryFoot = rect }
    }
    private static func valid(_ rect: CGRect) -> Bool {
        rect.width > 1 && rect.height > 1 && rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
    }
}

struct FilmLabProgressOverlays: View {
    @Environment(AppRouter.self) private var router
    @State private var lastImportViewport: CGRect?
    var body: some View {
        GeometryReader { window in
            let origin = window.frame(in: .global).origin
            let room = CGRect(origin: .zero, size: window.size)
            let area = FilmLabPhotosArea.shared
            let developing = MacShellPath.develop(router.path) != nil
            let inLibrary = !developing && MacShellPath.split(router.path).stacked.isEmpty
            let strip = (developing ? area.developStrip : area.libraryStrip).map { $0.offsetBy(dx: -origin.x, dy: -origin.y).intersection(room) }
            let hasStrip = ShellFilmStrip.shown && strip.map { !$0.isNull && $0.width > 1 && $0.height > 1 } == true
            let candidate = (developing ? nil : area.rect).map { $0.offsetBy(dx: -origin.x, dy: -origin.y).intersection(room) }
            let content = candidate.flatMap { !$0.isNull && $0.width > 1 ? $0 : nil } ?? room
            let horizontal = developing && hasStrip ? (strip ?? content) : content
            let infoHeight = developing ? MacInfoStrip.height * InterfaceScale.current(.padPoints) : 0
            let stripBottom: CGFloat? = hasStrip ? max(0, (strip?.minY ?? room.maxY) - infoHeight - MacMetric.pt(14)) : nil
            let foot = (inLibrary ? area.libraryFoot : nil).map { $0.offsetBy(dx: -origin.x, dy: -origin.y).intersection(room) }
            let footBottom = foot.flatMap { rect -> CGFloat? in
                guard !rect.isNull, rect.width > 1, rect.height > 1 else { return nil }
                return max(0, rect.minY - MacMetric.pt(14))
            }
            // In 图库 the preview's foot can stand higher than the strip; protect both.
            let bottom = (inLibrary ? [stripBottom, footBottom].compactMap { $0 }.min() : stripBottom)
                ?? max(0, room.maxY - MacMetric.pt(20))
            // Import keeps its existing viewport and bottom placement.
            let importCandidate = area.grid.map { $0.offsetBy(dx: -origin.x, dy: -origin.y).intersection(room) }
            let importUsable = importCandidate.map { !$0.isNull && $0.width > 80 && $0.height > 100 } ?? false
            let importRect = importUsable ? (importCandidate ?? room) : ((lastImportViewport?.intersection(room)).flatMap { $0.isNull ? nil : $0 } ?? room)
            ZStack(alignment: .topLeading) {
                if let run = FilmLabImport.shared.run {
                    Color.black.opacity(0.35).ignoresSafeArea().transition(.opacity)
                    GeometryReader { page in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            ImportProgressCard(run: run, dimBackground: false, cardWidth: min(MacMetric.pt(400), max(1, page.size.width - MacMetric.pt(40))))
                                .padding(.bottom, MacLibraryActions.shared.pasteProgress == nil ? 0 : MacMetric.pt(120))
                                .transition(.opacity)
                        }
                        .padding(.bottom, MacMetric.pt(20))
                        .frame(width: page.size.width, height: page.size.height, alignment: .bottom)
                    }
                    .interfaceScaled(.macPoints)
                    .frame(width: importRect.width, height: importRect.height)
                    .position(x: importRect.midX, y: importRect.midY)
                }
                GeometryReader { page in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        FilmLabPasteProgress(cardWidth: min(MacMetric.pt(300), max(1, page.size.width - MacMetric.pt(24))))
                    }
                    .frame(width: page.size.width, height: page.size.height, alignment: .bottom)
                }
                .interfaceScaled(.macPoints)
                .frame(width: horizontal.width, height: bottom)
                .offset(x: horizontal.minX, y: 0)
                .animation(nil, value: content)
                .animation(nil, value: strip)
                .animation(nil, value: foot)
            }
            .frame(width: room.width, height: room.height, alignment: .topLeading)
            .clipped()
            .animation(.easeOut(duration: 0.14), value: FilmLabImport.shared.run != nil)
            .onChange(of: importCandidate, initial: true) { _, value in
                if importUsable, let value { lastImportViewport = value }
            }
        }
    }
}

struct FilmLabProgressCardMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var appeared = false
    func body(content: Content) -> some View {
        content.scaleEffect(reduce || appeared ? 1 : 0.92).opacity(appeared ? 1 : 0)
            .onAppear { withAnimation(FilmLabRemainingTime.animation(reduce: reduce)) { appeared = true } }
    }
}
