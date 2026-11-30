// About, agent access and the read-only shortcut list. Shared row primitives keep the same rhythm as the settings.
import SwiftUI
import UIKit
import ImageIO

struct FilmLabSettingsAbout: View {
    @Environment(Diagnostics.self) private var diagnostics

    private var icon: UIImage? {
        let info = Bundle.main.infoDictionary ?? [:]
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String] ?? []
        let names = Array(files.reversed()) + [primary?["CFBundleIconName"] as? String
            ?? info["CFBundleIconName"] as? String ?? "SpektraLab", "AppIcon"]
        if let image = names.lazy.compactMap({ UIImage(named: $0) }).first { return image }
        // Catalyst may package Icon Composer's output as an icns rather than a named UIKit image.
        if let file = info["CFBundleIconFile"] as? String,
           let url = Bundle.main.url(forResource: file, withExtension: nil)
                ?? Bundle.main.url(forResource: file, withExtension: "icns"),
           let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return UIImage(cgImage: image) }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(MacSettingsMetric.gap)) {
            MacSettingsGroup(title: nil) {
                HStack(spacing: MacMetric.pt(16)) {
                    Group {
                        if let icon { Image(uiImage: icon).resizable().scaledToFit() }
                        else { Image(systemName: "camera.aperture").resizable().scaledToFit().foregroundStyle(Theme.accent) }
                    }
                    .frame(width: MacMetric.pt(64), height: MacMetric.pt(64))
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
                        Text(Brand.name).font(MacMetric.font(22, .semibold)).foregroundStyle(Theme.text)
                        Text(diagnostics.build.text).font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
                        Text(L("By ericxu"))
                            .font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(MacMetric.pt(20))
                .macSettingsItem("About", "This app")
            }
            FilmLabUpdateSettingsGroup()                                   // 检查更新 (Sources/Mac/Update, update6)
            MacSettingsGroup(title: L("Licences and credits")) {
                VStack(alignment: .leading, spacing: MacMetric.pt(16)) {
                    // This modified-version notice (GPL-3.0 §5(a)) and both profile attributions must remain visible in full.
                    Text(verbatim: "FilmLab by ericxu (github.com/xiaoxu777/FilmLab), GPL-3.0-or-later. FilmLab is a "
                         + "modified version of SpektraLab by JamesQiu2005 (github.com/JamesQiu2005/SpektraLab), "
                         + "GPL-3.0-or-later; its engine is a C++/Metal implementation derived from spektrafilm by "
                         + "Andrea Volpato (github.com/andreavolpato/spektrafilm). With thanks to both.")
                        .macSettingsItem("SpektraLab engine")
                    Text(L("Film and paper")).font(MacMetric.font(13, .semibold))
                        .macSettingsItem("Film and paper")
                    Text(L("The colour film and paper profiles are from spektrafilm by Andrea Volpato, under CC BY-SA 4.0."))
                    Text(L("The black-and-white films and their paper are SpektraLab's own profiles, built from their makers' "
                           + "published data sheets, under CC BY-SA 4.0 as well."))
                }
                .font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(MacMetric.pt(20))
                .macSettingsItem("Licences and credits", "Licences")
            }
        }
    }
}

struct FilmLabSettingsAgents: View {
    @Environment(AppSettings.self) private var settings
    @State private var copied = false

    var body: some View {
        MacSettingsGroup(title: nil) {
            MacSettingsRow(label: L("Allow agents to use SpektraLab")) {
                MacSettingsCheckbox(label: L("Allow agents to use SpektraLab"),
                                    on: Binding(get: { settings.agentAccess }, set: { settings.agentAccess = $0 }))
            }
            .macSettingsItem("Agents", "Allow agents to use SpektraLab")
            MacSettingsRow(label: L("Command line"), detail: Self.quoted(Self.executable) + " cli tools", wrapsDetail: true)
                .macSettingsItem("Command line")
            MacSettingsRow(label: L("MCP server"), detail: Self.quoted(Self.executable) + " mcp", wrapsDetail: true, last: true) {
                Button(copied ? L("Copied") : L("Copy MCP Configuration")) {
                    UIPasteboard.general.string = Self.mcpConfiguration
                    copied = true
                }
                .buttonStyle(MacSettingsButtonStyle())
            }
            .macSettingsItem("MCP server", "Copy MCP Configuration")
        }
    }

    static var executable: String { Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? "SpektraLab" }
    static func quoted(_ path: String) -> String {
        path.contains(where: { $0 == " " || $0 == "'" }) ? "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" : path
    }
    static var mcpConfiguration: String {
        let v: JSONValue = ["mcpServers": ["spektralab": ["command": .string(executable), "args": ["mcp"]]]]
        return v.text(pretty: true)
    }
}

struct FilmLabSettingsShortcuts: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var search = FilmLabCheckArgs.shortcutsSearch ?? ""
    @State private var folded: Set<String> = FilmLabCheckArgs.shortcutsFold ?? Set(UserDefaults.standard.stringArray(forKey: "filmlab.shortcuts.folded") ?? [])

    private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func rows(_ group: MacShortcutCatalogue.Group) -> [MacShortcutCatalogue.Row] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return MacShortcutCatalogue.rows(group).filter {
            !searching || $0.title.localizedCaseInsensitiveContains(text) || $0.keys.joined(separator: " ").localizedCaseInsensitiveContains(text)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(MacSettingsMetric.gap)) {
            HStack(spacing: MacMetric.pt(8)) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                TextField(L("Search shortcuts"), text: $search).textFieldStyle(.plain)
                    .font(MacMetric.font(14)).accessibilityIdentifier("filmlab.shortcuts.search")
            }
            .padding(MacMetric.pt(12)).background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
            MacSettingsGroup(title: nil) {
                MacSettingsRow(label: L("Space bar"), last: true) {
                    MacSettingsSegments(label: L("Space bar"),
                                        options: [(AppSettings.SpaceOriginal.hold, L("Hold", as: "space bar")), (.toggle, L("Toggle", as: "space bar"))],
                                        selection: Binding(get: { settings.spaceOriginal }, set: { settings.spaceOriginal = $0 }))
                }
                .macSettingsItem("Keyboard", "Space bar")
            }
            ForEach(MacShortcutCatalogue.Group.allCases) { group in
                let matches = rows(group)
                if !searching || !matches.isEmpty { card(group, matches) }
            }
            if searching && MacShortcutCatalogue.Group.allCases.allSatisfy({ rows($0).isEmpty }) {
                Text(L("No shortcuts found")).font(MacMetric.font(14)).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity).padding(MacMetric.pt(24))
            }
        }
    }

    private func card(_ group: MacShortcutCatalogue.Group, _ rows: [MacShortcutCatalogue.Row]) -> some View {
        let open = searching || !folded.contains(group.id)
        return VStack(spacing: 0) {
            Button {
                withAnimation(reduce ? nil : .spring(response: 0.38, dampingFraction: 0.82)) {
                    if folded.contains(group.id) { folded.remove(group.id) } else { folded.insert(group.id) }
                }
                if FilmLabCheckArgs.shortcutsFold == nil { UserDefaults.standard.set(folded.sorted(), forKey: "filmlab.shortcuts.folded") }
            } label: {
                HStack(spacing: MacMetric.pt(9)) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: MacMetric.pt(14))
                    Text(group.title).font(MacMetric.font(15, .semibold))
                    Spacer()
                    Text(rows.count.formatted()).font(MacMetric.font(12)).foregroundStyle(Theme.dim)
                }
                .foregroundStyle(Theme.text).padding(MacMetric.pt(14)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("filmlab.shortcuts.group.\(group.id)")
            if open {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .center, spacing: MacMetric.pt(12)) {
                            Text(row.title).font(MacMetric.font(13.5)).foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                            if row.proOnly {
                                Text(L("Pro")).font(MacMetric.font(10, .semibold)).foregroundStyle(Theme.dim)
                                    .padding(.horizontal, MacMetric.pt(6)).padding(.vertical, MacMetric.pt(3))
                                    .background(Theme.field, in: Capsule()).fixedSize()
                            }
                            Spacer(minLength: 0)
                            HStack(spacing: MacMetric.pt(5)) {
                                ForEach(Array(row.keys.enumerated()), id: \.offset) { _, key in
                                    Text(verbatim: key).font(MacMetric.font(12.5, .medium).monospaced())
                                        .foregroundStyle(Theme.text).fixedSize()
                                        .padding(.horizontal, MacMetric.pt(7)).frame(minHeight: MacMetric.pt(26))
                                        .background(Theme.field, in: RoundedRectangle(cornerRadius: 5))
                                }
                            }
                            .fixedSize().frame(minWidth: MacMetric.pt(100), alignment: .trailing)
                        }
                        .padding(.horizontal, MacMetric.pt(14)).padding(.vertical, MacMetric.pt(9))
                        .accessibilityIdentifier("filmlab.shortcuts.row.\(row.id)")
                    }
                }
                .transition(.opacity.animation(.easeOut(duration: 0.18)))
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.rule, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}
