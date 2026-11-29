import SwiftUI

/// The choice belongs to the process, so returning home keeps the same line within a context.
@MainActor
@Observable
private final class FilmLabHomeLineState {
    static let shared = FilmLabHomeLineState()
    private static let recentKey = "filmlab.homeline.recent"
    private let fakeNow: Date?
    private let forcedIndex: Int?
    private let checking: Bool
    private var recent: [Int]
    @ObservationIgnored private var rememberedContext: FilmLabHomeLines.Context?
    private(set) var index = 0
    private(set) var context: FilmLabHomeLines.Context?

    private init() {
        let nowArgument = FilmLabCheckArgs.value("--filmlab-now")
        let indexArgument = FilmLabCheckArgs.value("--filmlab-home-line")
        // Even a malformed check argument must never change the user's history.
        checking = nowArgument != nil || indexArgument != nil
            || CommandLine.arguments.contains("--filmlab-now") || CommandLine.arguments.contains("--filmlab-home-line")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        formatter.isLenient = false
        fakeNow = nowArgument.flatMap { formatter.date(from: $0) }
        forcedIndex = indexArgument.flatMap(Int.init).flatMap { FilmLabHomeLines.all.indices.contains($0) ? $0 : nil }
        recent = checking ? [] : (UserDefaults.standard.array(forKey: Self.recentKey) as? [Int] ?? [])
        refresh()
    }

    var line: FilmLabHomeLine { FilmLabHomeLines.all[index] }

    func refresh() {
        let date = fakeNow ?? Date()
        let calendar = Calendar.current
        let next = FilmLabHomeLines.context(for: date, calendar: calendar)
        guard context != next else { return }
        var rng = SystemRandomNumberGenerator()
        index = forcedIndex ?? FilmLabHomeLines.select(date: date, calendar: calendar, recentlyShown: recent, using: &rng)
        context = next
        if checking {
            let message = "FilmLabHomeLine: index=\(index) slot=\(next.slot.rawValue) day=\(next.weekday.name) season=\(next.season.rawValue) text=\(text)\n"
            FileHandle.standardError.write(Data(message.utf8))
        }
    }

    func rememberShown() {
        // Sitting behind the welcome tour is not a showing.
        guard !checking, let context, context != rememberedContext else { return }
        rememberedContext = context
        recent = Array((recent.filter { $0 != index } + [index]).suffix(12))
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    var text: String {
        switch Language.shared.current {
        case .english: line.en
        case .simplified: line.zhHans
        case .traditional: line.zhHant
        case .japanese: line.ja
        }
    }

    var symbol: String {
        switch context?.slot ?? .lateNight {
        case .lateNight: "moon.stars"
        case .earlyMorning: "sunrise"
        case .morning: "sun.max"
        case .noon: "sun.max.fill"
        case .afternoon: "sun.horizon"
        case .evening: "sunset"
        case .night: "moon"
        }
    }
}

@MainActor
struct FilmLabHomeLineView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var state = FilmLabHomeLineState.shared
    @State private var revealed = false

    private var visible: Bool { FilmLabHome.shared.shown && !FilmLabHome.shared.welcome }
    private var calm: Bool { reduceMotion || FilmLabModeMotion.calmCheck }

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(alignment: .firstTextBaseline, spacing: MacMetric.pt(6)) {
                Image(systemName: state.symbol)
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(state.text)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(MacMetric.font(12.5, .medium))
            .id("\(state.index)-\(state.symbol)")
            .transition(.opacity)
        }
        .frame(minHeight: MacMetric.pt(18), alignment: .trailing)
        // Opacity and offset leave the chosen text's full layout space in place from the first frame.
        .opacity(revealed && visible ? 1 : 0)
        .offset(y: revealed || calm ? 0 : MacMetric.pt(4))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.text)
        .accessibilityIdentifier("filmlab.home.line")
        .accessibilityHidden(!revealed || !visible)
        .task(id: visible) {
            revealed = false
            guard visible else { return }
            state.refresh()
            do {
                try await Task.sleep(for: .milliseconds(450))
                try Task.checkCancellation()
                withAnimation(calm ? .easeOut(duration: 0.6) : .spring(duration: 0.6, bounce: 0.3)) {
                    revealed = true
                }
                state.rememberShown()
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(60))
                    try Task.checkCancellation()
                    refresh()
                }
            } catch { /* Disappearing, or the tour covering home, cancels this visit's clock. */ }
        }
        .onChange(of: phase) { _, phase in
            if phase == .active && visible { refresh() }
        }
    }

    private func refresh() {
        withAnimation(.easeInOut(duration: 0.3)) { state.refresh() }
        if revealed { state.rememberShown() }
    }
}
