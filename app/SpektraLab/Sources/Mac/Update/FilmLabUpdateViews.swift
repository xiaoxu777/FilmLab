//  FilmLabUpdateViews.swift — the main window's update sheets, the 检查更新 row in Settings › 关于, and the FilmLab menu.

import SwiftUI
import UIKit

/// The offer and the release notes share one presenter. The next sheet waits for the previous dismissal.
struct FilmLabUpdateHost: ViewModifier {
    @Environment(AppRouter.self) private var router
    @State private var updater = FilmLabUpdater.shared
    @State private var whatsNew = FilmLabWhatsNew.shared
    @State private var sheet: Sheet?
    @State private var visible = false

    private enum Sheet: Equatable {
        case update
        case notes(FilmLabWhatsNew.Request)
    }

    private var wantsUpdate: Bool { updater.offer != nil || updater.shownItem != nil }

    private var openingOrTour: Bool { FilmLabOpening.shared.active || FilmLabHome.shared.welcome }

    private var nextSheet: Sheet? {
        if wantsUpdate { return .update }
        guard !openingOrTour, !whatsNew.replayPending, router.cover == nil, router.sheets.isEmpty, updater.menuAnswer == nil,
              let request = whatsNew.request else { return nil }
        return .notes(request)
    }

    func body(content: Content) -> some View {
        content
            .task { updater.checkAtLaunch() }
            .onChange(of: nextSheet, initial: true) { _, _ in presentNext() }
            .onChange(of: openingOrTour) { _, active in
                if active, case .notes? = sheet { visible = false }
            }
            .onChange(of: whatsNew.dismissRetry) { _, _ in retryDismissal() }
            .sheet(isPresented: Binding(get: { visible }, set: { if !$0 { closeSheet() } }),
                   onDismiss: finishedDismissal) {
                switch sheet {
                case .update:
                    FilmLabUpdateSheet()
                        .interactiveDismissDisabled(updater.isBusy)
                case .notes(let request):
                    FilmLabWhatsNewSheet(request: request, history: whatsNew.history, close: closeSheet)
                        .onAppear {
                            if !openingOrTour { whatsNew.didShow(request) }
                        }
                case nil:
                    EmptyView()
                }
            }
            .alert(updater.menuAnswer ?? "",
                   isPresented: Binding(get: { updater.menuAnswer != nil && !wantsUpdate && sheet == nil },
                                        set: { if !$0 { updater.menuAnswer = nil } })) {
                Button(L("OK"), role: .cancel) { updater.menuAnswer = nil }
            }
    }

    private func presentNext() {
        if sheet == .update, !wantsUpdate {
            visible = false
        } else if sheet == nil, let nextSheet {
            sheet = nextSheet
            if case .notes = nextSheet { whatsNew.sheetUp = true }
            visible = true
        }
    }

    private func closeSheet() {
        if sheet == .update {
            guard !updater.isBusy else { return }
            updater.later()
        }
        visible = false
    }

    /// A replay is still waiting. Ask for the dismissal again; only when no window presents anything is the sheet
    /// taken as gone without its `onDismiss`.
    private func retryDismissal() {
        visible = false
        let presenting = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
            .contains { $0.rootViewController?.presentedViewController != nil }
        guard !presenting else { return }
        sheet = nil
        whatsNew.sheetGone()
    }

    private func finishedDismissal() {
        if case .notes? = sheet { whatsNew.sheetGone() }
        sheet = nil
        presentNext()
    }
}

struct FilmLabUpdateSheet: View {
    @State private var updater = FilmLabUpdater.shared

    private var item: FilmLabUpdateItem? { updater.offer ?? updater.shownItem }

    var body: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(16)) {
            Text(L("FilmLab \(item?.version ?? "") is ready"))
                .font(MacMetric.font(20, .semibold)).foregroundStyle(Theme.text)
            Text(L("You have \(FilmLabUpdater.runningVersion)."))
                .font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
            if let notes = item?.notes, !notes.isEmpty {
                VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: MacMetric.pt(8)) {
                            Text(verbatim: "·").foregroundStyle(Theme.accent)
                            Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(MacMetric.font(14)).foregroundStyle(Theme.text)
            }
            // The bar's room is the sheet's from the start (2026-12-26): it used to arrive with the press of 更新并重新打开,
            // the sheet grew, and the buttons moved from under the pointer. A failure's sentence may still take more.
            FilmLabUpdateProgress()
                .frame(maxWidth: .infinity, minHeight: MacMetric.pt(FilmLabUpdateProgress.room), alignment: .topLeading)
            HStack(spacing: MacMetric.pt(12)) {
                Spacer(minLength: 0)
                Button(L("Later")) { updater.later() }
                    .buttonStyle(MacSettingsButtonStyle())
                    .disabled(updater.isBusy)
                if let page = updater.downloadPage {
                    Button(L("Open Download Page")) { UIApplication.shared.open(page) }
                        .buttonStyle(MacSettingsButtonStyle(kind: .primary))
                } else if updater.canCancelDownload {
                    Button(L("Cancel")) { updater.cancelDownload() }
                        .buttonStyle(MacSettingsButtonStyle())
                } else {
                    Button(L("Update and Reopen")) { if let item { updater.install(item) } }
                        .buttonStyle(MacSettingsButtonStyle(kind: .primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(updater.isBusy || item == nil)
                }
            }
        }
        .padding(MacMetric.pt(28))
        .frame(width: MacMetric.pt(440), alignment: .leading)
        // The sheet is the size of what it says, one colour edge to edge.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .modifier(FittedSheet())
    }
}

struct FittedSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.fitted).presentationBackground(Theme.background)
        } else {
            content.presentationBackground(Theme.background)
        }
    }
}

/// Downloading / checking / installing, or what went wrong: one line, a thin bar while it downloads.
struct FilmLabUpdateProgress: View {
    @State private var updater = FilmLabUpdater.shared
    /// Its tallest ordinary state in Mac points — the bar, the gap and the line under it — which the update sheet
    /// keeps free for it before anything is downloading.
    static let room: CGFloat = 28

    var body: some View {
        switch updater.phase {
        case .downloading(let f):
            VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
                ProgressView(value: max(0, min(1, f))).tint(Theme.accent)
                HStack(spacing: MacMetric.pt(6)) {
                    Text(L("Downloading…")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
                    // Before the first byte (the sources are being timed, up to 5 s) the bar is empty: a small
                    // spinner in the text's line says it is not stuck, and goes once the bar moves.
                    if f <= 0 {
                        ProgressView().controlSize(.mini).frame(height: MacMetric.pt(12))
                    }
                }
            }
        case .verifying:
            Text(L("Checking the download…")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
        case .installing:
            Text(L("Updating. FilmLab will reopen by itself.")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
        case .failed(let message), .cannotUpdateInPlace(let message, _):
            // Something went wrong: the warning colour, not the accent an ordinary action wears.
            Text(verbatim: message).font(MacMetric.font(12)).foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }
}

/// Settings › 关于: the 检查更新 row.
struct FilmLabUpdateSettingsGroup: View {
    @State private var updater = FilmLabUpdater.shared

    private var detail: String {
        switch updater.phase {
        case .checking: L("Checking…")
        case .upToDate: L("FilmLab is up to date.")
        case .available(let item): L("FilmLab \(item.version) is ready")
        case .downloading: L("Downloading…")
        case .verifying: L("Checking the download…")
        case .installing: L("Updating. FilmLab will reopen by itself.")
        case .failed(let message), .cannotUpdateInPlace(let message, _): message
        case .idle: L("You have \(FilmLabUpdater.runningVersion).")
        }
    }

    var body: some View {
        MacSettingsGroup(title: L("Updates")) {
            MacSettingsRow(label: L("Check for Updates"), detail: detail, last: true) {
                if let page = updater.downloadPage {
                    Button(L("Open Download Page")) { UIApplication.shared.open(page) }
                        .buttonStyle(MacSettingsButtonStyle(kind: .primary))
                } else if updater.canCancelDownload {
                    Button(L("Cancel")) { updater.cancelDownload() }
                        .buttonStyle(MacSettingsButtonStyle())
                } else if case .available(let item) = updater.phase {
                    Button(L("Update to \(item.version)")) { updater.install(item) }
                        .buttonStyle(MacSettingsButtonStyle(kind: .primary))
                } else {
                    Button(L("Check Now")) { updater.check() }
                        .buttonStyle(MacSettingsButtonStyle())
                        .disabled(updater.isBusy)
                }
            }
            .macSettingsItem("Check for Updates", "Updates")
        }
    }
}

/// The FilmLab menu's update items, after About. `MacShortcuts.buildMenu` calls this once per build.
enum FilmLabUpdateMenu {
    static let identifier = UIMenu.Identifier("com.filmlab.update")

    @MainActor static func insert(into builder: UIMenuBuilder) {
        builder.remove(menu: identifier)
        let item = UIAction(title: L("Check for Updates…")) { _ in FilmLabUpdater.shared.checkFromMenu() }
        let history = UIAction(title: L("Update History"), attributes: FilmLabWhatsNew.shared.history.isEmpty ? .disabled : []) { _ in
            FilmLabWhatsNew.shared.showHistory()
        }
        builder.insertSibling(UIMenu(title: "", identifier: identifier, options: .displayInline, children: [item, history]),
                              afterMenu: .about)
    }
}
