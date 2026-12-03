//  FilmLabWhatsNew.swift — the release notes bundled with this copy of FilmLab.

import SwiftUI

@MainActor @Observable
final class FilmLabWhatsNew {
    static let shared = FilmLabWhatsNew()
    private static let seenKey = "filmlab.whatsNew.seenVersion"
    // Check copy only: set this string in the check copy's UserDefaults domain to simulate its last seen version.
    private static let checkSeenKey = "filmlab.whatsNew.checkSeenVersion"

    enum Request: Equatable {
        case automatic(FilmLabReleaseNote)
        case history
    }

    let history: [FilmLabReleaseNote]
    /// The host's notes sheet is up, or still going away.
    @ObservationIgnored var sheetUp = false
    /// A tour replay was asked for meanwhile: it starts when the sheet has gone, and no new notes go up before it.
    private(set) var replayPending = false
    /// Counts up while a replay waits too long: the host looks at what is presented and asks again.
    private(set) var dismissRetry = 0
    private var automaticEntry: FilmLabReleaseNote?
    private var historyRequested = false

    var request: Request? {
        if historyRequested { return .history }
        return automaticEntry.map(Request.automatic)
    }

    private init() {
        // The host is constructed with the launch root, before the tour can write its completion.
        let defaults = UserDefaults.standard
        let welcomed = defaults.bool(forKey: FilmLabHome.welcomedKey)
        let version = FilmLabUpdater.runningVersion
        let check = FilmLabCheckCopy.isOne
        let override = check ? defaults.string(forKey: Self.checkSeenKey) : nil
        let seen = override ?? defaults.string(forKey: Self.seenKey)
        history = Self.loadHistory()
        let current = history.first { $0.version == version }

        if check {
            switch FilmLabCheckArgs.value("--filmlab-whats-new") {
            case "auto":
                automaticEntry = current ?? history.first
                return
            case "history":
                showHistory()
                return
            default: break
            }
            // A check copy never records what it has shown, so without a pretended last version it would put
            // the sheet over every other check's window.
            if override == nil { return }
        }

        switch FilmLabWhatsNewDecision.atLaunch(running: version, seen: seen, welcomed: welcomed,
                                               hasEntry: current != nil) {
        case .none: break
        case .recordSilently:
            if !check { defaults.set(version, forKey: Self.seenKey) }
        case .show:
            automaticEntry = current
        }
    }

    /// True when a replay has to wait: the opening restyles the window, and a sheet over it would ride along.
    func holdReplay() -> Bool {
        guard sheetUp else { return false }
        guard !replayPending else { return true }
        replayPending = true
        // The timer never starts the replay itself, over a sheet that may still be up: it only asks the host again,
        // so that a dismissal that never reports cannot leave the tour asked for and never shown.
        Task { @MainActor [weak self] in
            while self?.replayPending == true {
                try? await Task.sleep(for: .seconds(1.5))
                if self?.replayPending == true { self?.dismissRetry += 1 }
            }
        }
        return true
    }

    func sheetGone() {
        sheetUp = false
        guard replayPending else { return }
        if FilmLabHome.shared.welcome { FilmLabOpening.shared.replay() }
        // After the replay has begun, so that no frame in between draws the in-window tour.
        replayPending = false
    }

    func showHistory() {
        if !history.isEmpty { historyRequested = true }
    }

    func didShow(_ shown: Request) {
        if shown == .history { historyRequested = false }
        guard let entry = automaticEntry else { return }
        automaticEntry = nil
        if !FilmLabCheckCopy.isOne {
            UserDefaults.standard.set(entry.version, forKey: Self.seenKey)
        }
    }

    private static func loadHistory() -> [FilmLabReleaseNote] {
        guard let url = Bundle.main.url(forResource: "ReleaseHistory", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let history = try? JSONDecoder().decode([FilmLabReleaseNote].self, from: data) else { return [] }
        return history
    }
}

struct FilmLabWhatsNewSheet: View {
    let request: FilmLabWhatsNew.Request
    let history: [FilmLabReleaseNote]
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    private var automaticEntry: FilmLabReleaseNote? {
        if case .automatic(let entry) = request { return entry }
        return nil
    }

    var body: some View {
        let reduced = FilmLabSpring.reduced(reduceMotion)
        VStack(alignment: .leading, spacing: MacMetric.pt(18)) {
            Text(request == .history ? L("Update History") : L("What's New"))
                .font(MacMetric.font(20, .semibold))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            if let automaticEntry { version(automaticEntry, large: true) }
            ScrollView {
                VStack(alignment: .leading, spacing: MacMetric.pt(20)) {
                    if let automaticEntry {
                        lines(automaticEntry)
                    } else {
                        ForEach(history) { entry in
                            VStack(alignment: .leading, spacing: MacMetric.pt(8)) {
                                version(entry, large: false)
                                lines(entry)
                            }
                            if entry.id != history.last?.id { Divider() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, MacMetric.pt(12))
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed || reduced ? 0 : MacMetric.pt(6))
            }
            HStack {
                Spacer(minLength: 0)
                Button(action: close) {
                    Text(L("Close"))
                        .padding(.horizontal, MacMetric.pt(14))
                        .frame(minHeight: MacMetric.pt(36))
                }
                .buttonStyle(MacSettingsButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(MacMetric.pt(28))
        .frame(idealWidth: MacMetric.pt(520), maxWidth: MacMetric.pt(520),
               idealHeight: MacMetric.pt(automaticEntry.map(height) ?? 560), alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .modifier(FittedSheet())
        .onAppear {
            withAnimation(reduced ? .easeOut(duration: 0.18) : .spring(response: 0.38, dampingFraction: 0.88)) {
                revealed = true
            }
        }
    }

    /// The sheet is as tall as this version's lines, so a long release shows whole instead of hiding half behind a
    /// scroll (it still scrolls past the cap, or in a short window). Estimated, not measured: a row holds about 56
    /// narrow characters, a CJK one counting two, and the sheet is sized before its lines are laid out.
    private func height(_ entry: FilmLabReleaseNote) -> CGFloat {
        let rows = entry.lines(in: Language.shared.current.rawValue).map { line in
            let units = line.unicodeScalars.reduce(0) { $0 + ($1.value < 0x2E80 ? 1 : 2) }
            return CGFloat(max(1, (units + 55) / 56))
        }
        let list = rows.reduce(0) { $0 + $1 * 21 + 8 }
        return min(620, max(320, 232 + list))
    }

    private func version(_ entry: FilmLabReleaseNote, large: Bool) -> some View {
        Text(verbatim: entry.version)
            .font(MacMetric.font(large ? 36 : 24, .semibold))
            .foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func lines(_ entry: FilmLabReleaseNote) -> some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(8)) {
            ForEach(Array(entry.lines(in: Language.shared.current.rawValue).enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: MacMetric.pt(8)) {
                    Text(verbatim: "·").foregroundStyle(Theme.accent).accessibilityHidden(true)
                    Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(MacMetric.font(15))
        .foregroundStyle(Theme.text)
    }
}
