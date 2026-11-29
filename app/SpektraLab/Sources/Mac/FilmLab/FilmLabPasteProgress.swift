import SwiftUI

/// A bounded preview queue cannot use the scheduler's count as its batch's remaining work.
@MainActor @Observable
final class FilmLabPasteBatch {
    let id = UUID()
    let total: Int
    let began = Date()
    var applied = 0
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
        0.15 * min(1, Double(frames) / Double(max(total, 1))) +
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
    var cardWidth = MacMetric.pt(330)
    @Environment(AppServices.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let batch = MacLibraryActions.shared.pasteProgress
        VStack {
            if let batch {
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    VStack(alignment: .leading, spacing: MacMetric.pt(10)) {
                        Text(L("Pasting settings onto \(batch.total.formatted()) photos")).font(MacMetric.font(14, .semibold))
                        ProgressView(value: batch.fraction).tint(Theme.accent)
                            .animation(reduce ? nil : .easeOut(duration: 0.25), value: batch.fraction)
                        HStack {
                            Text(batch.estimate).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
                            Spacer()
                            Button(L("Stop")) { MacLibraryActions.shared.stopPreviews(model: model) }.buttonStyle(.plain)
                        }
                    }
                    .padding(MacMetric.pt(16)).frame(width: cardWidth)
                    .foregroundStyle(Theme.text)
                    .background(Theme.popover, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.rule, lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 5)
                    .onChange(of: clock.date, initial: true) { _, _ in batch.updateEstimate() }
                }
                .onAppear { MacPerfProbe.shared?.pasteProgressEvent("pasteCardShown", batch: batch) }
                .onDisappear { MacPerfProbe.shared?.pasteProgressEvent("pasteCardHidden", batch: batch) }
                .transition(FilmLabRemainingTime.transition(reduce: reduce))
            }
        }
        .animation(FilmLabRemainingTime.animation(reduce: reduce), value: batch?.id)
    }
}

/// Publish only a changed viewport rectangle to the overlay's own observation scope, avoiding
/// live anchor preferences feeding scrolling geometry back through the whole window.
@MainActor @Observable final class FilmLabPhotosArea {
    static let shared = FilmLabPhotosArea()
    private(set) var rect: CGRect?
    func set(_ rect: CGRect) {
        // A hidden/reparented grid can briefly report zero geometry; keep its last real viewport.
        guard rect.width > 1, rect.height > 1, rect.minX.isFinite, rect.minY.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return }
        if self.rect != rect { self.rect = rect }
    }
}

struct FilmLabProgressOverlays: View {
    @State private var lastViewport: CGRect?
    var body: some View {
        GeometryReader { window in
            let origin = window.frame(in: .global).origin
            let room = CGRect(origin: .zero, size: window.size)
            let candidate = FilmLabPhotosArea.shared.rect.map { $0.offsetBy(dx: -origin.x, dy: -origin.y).intersection(room) }
            let usable = candidate.map { !$0.isNull && $0.width > 80 && $0.height > 100 } ?? false
            let rect = usable ? (candidate ?? room) : (lastViewport ?? room)
            ZStack(alignment: .topLeading) {
                if FilmLabImport.shared.run != nil { Color.black.opacity(0.35).ignoresSafeArea().transition(.opacity) }
                GeometryReader { page in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if let run = FilmLabImport.shared.run {
                            ImportProgressCard(run: run, dimBackground: false, cardWidth: min(MacMetric.pt(400), max(1, page.size.width - MacMetric.pt(40))))
                                .padding(.bottom, MacLibraryActions.shared.pasteProgress == nil ? 0 : MacMetric.pt(10))
                                .transition(.opacity)
                        }
                        // An import can run beside a paste; its card must not replace the paste's Stop/progress.
                        FilmLabPasteProgress(cardWidth: min(MacMetric.pt(330), max(1, page.size.width - MacMetric.pt(40))))
                    }
                    .padding(.bottom, MacMetric.pt(20))
                    .frame(width: page.size.width, height: page.size.height, alignment: .bottom)
                }
                .interfaceScaled(.macPoints)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            }
            .animation(.easeOut(duration: 0.14), value: FilmLabImport.shared.run != nil)
            .onChange(of: candidate, initial: true) { _, value in
                if usable, let value { lastViewport = value }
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
