import SwiftUI
import UniformTypeIdentifiers

struct FilmLabReconnectSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var rowsHeight = MacMetric.pt(110)
    private var committing: Bool { reconnect.entries.contains { $0.working && $0.match != nil } }
    private var calm: Bool { FilmLabSpring.reduced(reduce) }
    private let reconnect = FilmLabReconnect.shared
    private let status = FilmLabSourceStatus.shared
    @State private var checkRan = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture { if !committing { reconnect.showing = false } }
                .accessibilityHidden(true)
            card
                .frame(maxWidth: MacMetric.pt(560), maxHeight: MacMetric.pt(520))
                .animation(calm ? nil : FilmLabSpring.select(reduce: reduce), value: rowsHeight)
                .animation(calm ? nil : FilmLabSpring.select(reduce: reduce), value: reconnect.entries.map(\.id))
                .padding(MacMetric.pt(12))
        }
        .onChange(of: status.allOffline) { _, _ in reconnect.refreshEntries() }
        .task(id: reconnect.entries.first?.id) {
            guard !checkRan else { return }
            reconnect.refreshEntries()
            guard FilmLabReconnect.isCheckCopy else { return }
            guard FilmLabCheckArgs.value("--filmlab-reconnect-choose") != nil ||
                    FilmLabCheckArgs.value("--filmlab-reconnect-find") != nil else { return }
            while !status.ready && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
            reconnect.refreshEntries()
            guard !Task.isCancelled, let first = reconnect.entries.first else { return }
            checkRan = true
            if let find = FilmLabCheckArgs.value("--filmlab-reconnect-find").flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(max(0, find)))
                guard !Task.isCancelled else { return }
                await reconnect.find(first)
            }
            let key = "--filmlab-reconnect-choose", args = CommandLine.arguments
            if let path = FilmLabCheckArgs.value(key), let index = args.firstIndex(of: key) {
                let delay = args.indices.contains(index + 2) ? Double(args[index + 2]) ?? 0 : 0
                try? await Task.sleep(for: .seconds(max(0, delay)))
                if !Task.isCancelled && !first.connected { reconnect.choose(URL(fileURLWithPath: path, isDirectory: true), for: first) }
            }
        }
        .onDisappear { for row in reconnect.entries { reconnect.cancel(row) } }
    }

    @ViewBuilder private var roots: some View {
        if reconnect.entries.isEmpty {
            VStack(spacing: MacMetric.pt(10)) {
                Image(systemName: "checkmark.circle").font(MacMetric.font(24)).foregroundStyle(Theme.dim)
                    .accessibilityHidden(true)
                Text(L("All photos are connected")).font(MacMetric.font(14)).foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity).padding(.vertical, MacMetric.pt(22))
            .transition(.opacity.animation(FilmLabSpring.fade(reduce: reduce)))
        } else {
            ScrollView {
                VStack(spacing: MacMetric.pt(10)) {
                    ForEach(reconnect.entries) { entry in
                        FilmLabReconnectRow(entry: entry, highlighted: reconnect.source == entry.source.id)
                            .transition(.opacity.animation(FilmLabSpring.fade(reduce: reduce)))
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { rowsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: rowsHeight)
            .disabled(committing)
        }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(alignment: .leading, spacing: MacMetric.pt(16)) {
            Text(L("Reconnect Photos")).font(MacMetric.font(20, .semibold))
                .accessibilityAddTraits(.isHeader)
            roots
            HStack {
                Spacer()
                ReconnectAction(title: L("Done"), primary: true) { reconnect.showing = false }
                    .keyboardShortcut(.defaultAction)
                    .disabled(committing)
            }
        }
        .padding(MacMetric.pt(24))
        .foregroundStyle(Theme.text)
        .background(shape.fill(Theme.popover))
        .overlay(shape.strokeBorder(Theme.rule, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .onKeyPress(.escape) {
            if !committing { reconnect.showing = false }
            return .handled
        }
    }
}

// The new-project sheet's secondary and primary capsules, including its press treatment.
private struct ReconnectAction: View {
    @Environment(\.isEnabled) private var enabled
    let title: String
    var primary = false
    var busy = false
    let action: () -> Void

    var body: some View {
        let button = Button(action: action) {
            Text(title).font(MacMetric.font(13, .semibold))
                .foregroundStyle(primary ? Theme.onSelection : Theme.text)
                .opacity(busy ? 0 : 1)
                .overlay {
                    if busy { ProgressView().controlSize(.small).tint(Theme.onSelection) }
                }
                .padding(.horizontal, MacMetric.pt(primary ? 20 : 16)).frame(height: MacMetric.pt(32))
                .background(Capsule().fill(primary ? Theme.accent : Theme.card))
                .contentShape(Capsule())
        }
        .opacity(enabled || busy ? 1 : Theme.disabledOpacity)
        .accessibilityLabel(title)
        if primary { button.buttonStyle(PressScale()) } else { button.buttonStyle(.plain) }
    }
}

private struct FilmLabReconnectRow: View {
    let entry: FilmLabReconnect.Entry
    let highlighted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var picker = false
    private let reconnect = FilmLabReconnect.shared

    private var cancelButton: some View {
        ReconnectAction(title: L("Cancel")) { reconnect.cancel(entry) }
            .disabled(entry.working || entry.relinked)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(8)) {
            HStack(spacing: MacMetric.pt(8)) {
                Circle().fill(entry.connected ? Color.green : Theme.danger)
                    .frame(width: MacMetric.pt(9), height: MacMetric.pt(9))
                    .scaleEffect(entry.connected && !FilmLabSpring.reduced(reduce) ? 1.1 : 1)
                    .animation(FilmLabSpring.select(reduce: reduce), value: entry.connected)
                    .accessibilityHidden(true)
                Text(entry.source.name).font(MacMetric.font(15, .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle).help(entry.source.name)
                Spacer(minLength: MacMetric.pt(8))
                Text(entry.partial ? L("\(entry.keptCount) not found") : L("\(entry.root.photoCount) pictures")).monospacedDigit().fixedSize()
                    .foregroundStyle(Theme.secondaryText)
            }
            Text(verbatim: entry.root.path).font(MacMetric.font(12.5)).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).truncationMode(.middle).help(entry.root.path)
            if entry.connected {
                Text(L("Connected")).font(MacMetric.font(14, .semibold)).foregroundStyle(.green)
                    .transition(.opacity.animation(FilmLabSpring.fade(reduce: reduce)))
            } else {
                if let scanned = entry.progress {
                    ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                        .accessibilityHidden(true)
                    HStack {
                        Text(L("Searching… Checked \(scanned) photos")).monospacedDigit()
                        Spacer()
                        cancelButton
                    }
                } else if entry.match == nil {
                    HStack(spacing: MacMetric.pt(10)) {
                        ReconnectAction(title: L("Find Again")) { Task { await reconnect.find(entry) } }
                        ReconnectAction(title: L("Choose New Location…"), primary: true) { picker = true }
                    }
                    .disabled(entry.working || entry.relinked)
                }
                if let plan = entry.match, let total = entry.snapshot?.requested.count {
                    let found = plan.found.count, few = found * 2 < total
                    Text(few ? L("Only \(found) / \(total) photos found in this folder") : L("Found \(found) / \(total) photos"))
                        .font(MacMetric.font(14, .semibold)).foregroundStyle(few ? Theme.danger : Theme.text)
                    if let lost = entry.disconnecting, lost > 0 {
                        Text(L("\(lost) connected photos will disconnect")).foregroundStyle(Theme.danger)
                    }
                    if plan.other > 0 { Text(L("\(plan.other) other photos will also be added")) }
                    if entry.conflicts > 0 { Text(L("\(entry.conflicts) photos already have edits here. Keeping those edits.")) }
                    HStack(spacing: MacMetric.pt(10)) {
                        Spacer()
                        cancelButton
                        ReconnectAction(title: L("Connect"), primary: true, busy: entry.working) {
                            Task { await reconnect.connect(entry) }
                        }
                        .disabled(found == 0)
                    }
                }
                if let error = entry.error { Text(error).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
        .padding(MacMetric.pt(14)).frame(maxWidth: .infinity, alignment: .leading)
        .background(highlighted ? Theme.accent.opacity(0.09) : Theme.well.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: MacMetric.pt(12), style: .continuous))
        .animation(FilmLabSpring.reduced(reduce) ? nil : FilmLabSpring.select(reduce: reduce), value: entry.match != nil)
        .animation(FilmLabSpring.reduced(reduce) ? nil : FilmLabSpring.select(reduce: reduce), value: entry.connected)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): reconnect.choose(folder, for: entry)
            case .failure(let error): entry.error = error.localizedDescription
            }
        }
    }
}
