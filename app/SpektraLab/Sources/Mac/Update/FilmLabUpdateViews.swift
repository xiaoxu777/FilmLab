//  FilmLabUpdateViews.swift — what the updater shows: the main window's sheet (the launch's find, or 检查更新 from
//  the FilmLab menu), the 检查更新 row in Settings › 关于, and the menu item. Short plain words; see FilmLabUpdater.

import SwiftUI
import UIKit

/// Hosted by `UpdateAnnounce` on the main window: the launch's check and the sheet it may put up.
struct FilmLabUpdateHost: ViewModifier {
    @State private var updater = FilmLabUpdater.shared

    func body(content: Content) -> some View {
        content
            .task { updater.checkAtLaunch() }
            .sheet(isPresented: Binding(get: { updater.offer != nil || updater.shownItem != nil },
                                        set: { if !$0 { updater.later() } })) {
                FilmLabUpdateSheet()
                    .interactiveDismissDisabled(updater.isBusy)
            }
            .alert(updater.menuAnswer ?? "",
                   isPresented: Binding(get: { updater.menuAnswer != nil && updater.offer == nil && updater.shownItem == nil },
                                        set: { if !$0 { updater.menuAnswer = nil } })) {
                Button(L("OK"), role: .cancel) { updater.menuAnswer = nil }
            }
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
            FilmLabUpdateProgress()
            HStack(spacing: MacMetric.pt(12)) {
                Spacer(minLength: 0)
                Button(L("Later")) { updater.later() }
                    .buttonStyle(MacSettingsButtonStyle())
                    .disabled(updater.isBusy)
                if let page = updater.downloadPage {
                    Button(L("Open Download Page")) { UIApplication.shared.open(page) }
                        .buttonStyle(MacSettingsButtonStyle(kind: .primary))
                } else if case .downloading = updater.phase {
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

private struct FittedSheet: ViewModifier {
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

    var body: some View {
        switch updater.phase {
        case .downloading(let f):
            VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
                ProgressView(value: max(0, min(1, f))).tint(Theme.accent)
                Text(L("Downloading…")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
            }
        case .verifying:
            Text(L("Checking the download…")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
        case .installing:
            Text(L("Updating. FilmLab will reopen by itself.")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
        case .failed(let message), .cannotUpdateInPlace(let message, _):
            Text(verbatim: message).font(MacMetric.font(12)).foregroundStyle(Theme.accent)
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
                } else if case .downloading = updater.phase {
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

/// The FilmLab menu's 检查更新…, after About. `MacShortcuts.buildMenu` calls this once per build.
enum FilmLabUpdateMenu {
    static let identifier = UIMenu.Identifier("com.filmlab.update")

    @MainActor static func insert(into builder: UIMenuBuilder) {
        builder.remove(menu: identifier)
        let item = UIAction(title: L("Check for Updates…")) { _ in FilmLabUpdater.shared.checkFromMenu() }
        builder.insertSibling(UIMenu(title: "", identifier: identifier, options: .displayInline, children: [item]),
                              afterMenu: .about)
    }
}
