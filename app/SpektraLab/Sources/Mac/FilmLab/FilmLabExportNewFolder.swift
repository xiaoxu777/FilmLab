// Inline destination naming. The parent's security scope stays open through creation AND child bookmark creation.
import SwiftUI

@MainActor
@Observable
final class FilmLabExportFolderEditor {
    static let shared = FilmLabExportFolderEditor()
    var editing = false
    var name = ""
    var error: String?
    private var afterPicking = false
    private var asked = false
    private var checkName: String?

    func open() {
        error = nil
        guard let folder = FilmLabExportUI.shared.folder else {
            afterPicking = true
            FilmLabExportUI.shared.startsAfterPicking = false
            FilmLabExportUI.shared.picking = true
            return
        }
        begin(in: folder)
    }
    func picked(_ folder: URL) {
        guard afterPicking else { return }
        afterPicking = false
        begin(in: folder)
    }
    func pickerCancelled() { afterPicking = false; checkName = nil }
    func cancel() { editing = false; error = nil; checkName = nil }

    private func begin(in folder: URL) {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        name = Self.availableName(in: folder)
        editing = true
        if let checkName { name = checkName; self.checkName = nil; create() }
    }

    func launchIfAsked() {
        guard !asked else { return }
        asked = true
        let make = FilmLabCheckArgs.value("--filmlab-export-newfolder-make")
        guard make != nil || CommandLine.arguments.contains("--filmlab-export-newfolder") else { return }
        checkName = make
        open()
    }

    func create() {
        guard let parent = FilmLabExportUI.shared.folder else { open(); return }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.valid(cleaned) else { error = L("Choose a valid folder name."); return }
        let scoped = parent.startAccessingSecurityScopedResource()
        defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
        let child = parent.appendingPathComponent(cleaned, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: child.path) else { error = L("A folder with this name exists."); return }
        do {
            // No intermediate directories: a name can never escape or create a hidden parent tree.
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            MacExportFolder.remember(child)
            FilmLabExportUI.shared.folder = child
            editing = false; error = nil
        } catch {
            self.error = L("Could not create folder.")
        }
    }

    nonisolated static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name.utf8.count <= 255
            && name.rangeOfCharacter(from: CharacterSet(charactersIn: "/:").union(.controlCharacters)) == nil
    }

    nonisolated static func availableName(in folder: URL, at date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let stem = "FilmLab " + formatter.string(from: date)
        var name = stem, suffix = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name, isDirectory: true).path) {
            name = stem + " " + String(suffix); suffix += 1
        }
        return name
    }
}

@MainActor
struct FilmLabExportFolderField: View {
    private var ui: FilmLabExportUI { .shared }
    private var editor: FilmLabExportFolderEditor { .shared }
    @FocusState private var naming: Bool

    var body: some View {
        @Bindable var editor = editor
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if editor.editing {
                    TextField(L("New Folder"), text: $editor.name)
                        .font(Theme.Font.ui(12)).textFieldStyle(.plain)
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(Theme.well, in: RoundedRectangle(cornerRadius: 5))
                        .focused($naming).onSubmit { editor.create() }
                        .onKeyPress(.escape) { editor.cancel(); return .handled }
                        .accessibilityIdentifier("filmlab.export.newfolder.name")
                    smallButton("checkmark", label: L("New Folder")) { editor.create() }
                        .accessibilityIdentifier("filmlab.export.newfolder.make")
                    smallButton("xmark", label: L("Cancel")) { editor.cancel() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("filmlab.export.newfolder.cancel")
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "folder").font(Theme.Font.ui(12)).foregroundStyle(Theme.dim)
                        Text(ui.folder.map { MacExportFolder.place($0) } ?? L("No folder yet"))
                            .font(Theme.Font.ui(12)).foregroundStyle(ui.folder == nil ? Theme.dim : Theme.text)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 9).frame(height: 28)
                    .background(Theme.well, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.rule, lineWidth: 1) }
                    Button {
                        editor.cancel(); ui.startsAfterPicking = false; ui.picking = true
                    } label: {
                        Text(ui.folder == nil ? L("Choose…") : L("Change…"))
                            .font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 8).frame(height: 28)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("filmlab.export.folder")
                    smallButton("folder.badge.plus", label: L("New Folder")) { editor.open() }
                        .accessibilityIdentifier("filmlab.export.newfolder")
                }
            }
            if let error = editor.error {
                Text(error).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.danger)
                    .lineLimit(1).minimumScaleFactor(0.85).help(error)
                    .accessibilityIdentifier("filmlab.export.newfolder.error")
            }
        }
        .onChange(of: editor.editing, initial: true) { _, value in naming = value }
        .task { editor.launchIfAsked() }
    }

    private func smallButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.text)
                .frame(width: 28, height: 28)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
