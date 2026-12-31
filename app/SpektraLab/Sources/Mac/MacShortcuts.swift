// MacShortcuts.swift — Capture One's shipped default keys, with the approved Mac conflicts resolved.
// The binding list owns keys; pages own actions. Both the responder chain and UIMenuBuilder read the
// same registrations. A registration belongs to a view, so an outgoing page cannot unregister its
// replacement's key. Plain and shift-only commands use the same path as command-modified commands.
import SwiftUI
import UIKit

enum MacShortcut: String, CaseIterable {
    case browser, column, grid, crop, lightTable, compare, copy, copyChoosing, paste, pasteChoosing, pasteAll, reset, export
    case selectAll, selectNone, invert, previous, next, first, last, filters
    case libraryTab, filtersTab, infoTab, fit, actualSize, zoomIn, zoomOut, fullScreen
    case tableDrag, tableClick, tableLoupe, tableFit, tableActual, tableZoomIn, tableZoomOut
    case tableRight, tableLeft
    case red, yellow, green, blue
    /// FilmLab 暗房 (the owner, 2026-11-23): ⌘1–⌘5 are the five modes (个性化 is ⌘4 since 2026-11-25, 导出 ⌘5); ⌃⌘P is
    /// 普通 | 专业.
    case modeLibrary, modeDevelop, modeGrading, modePersonalize, modeExport, proMode
    case original

    var bindings: [MacKeySpec] {
        func k(_ input: String, _ flags: UIKeyModifierFlags = []) -> MacKeySpec { MacKeySpec(input: input, flags: flags) }
        switch self {
        case .original: return [k(" ")]
        // Capture One's - * +, and 6 7 8 9 beside the stars' 0–5 (design A).
        case .red: return [k("-"), k("6")]
        case .yellow: return [k("*"), k("7")]
        case .green: return [k("+"), k("8")]
        case .blue: return [k("9")]
        case .modeLibrary: return [k("1", .command)]
        case .modeDevelop: return [k("2", .command)]
        case .modeGrading: return [k("3", .command)]
        case .modePersonalize: return [k("4", .command)]
        case .modeExport: return [k("5", .command)]
        case .proMode: return [k("p", [.command, .control])]
        case .browser: return [k("b", .command), k("b", [.command, .alternate])]
        case .column: return [k("t", .command), k("s", [.command, .control])]
        case .grid: return [k("g")]
        case .crop: return [k("c")]
        // AppMenuCommands owns ⇧⌘L in Go; registering it here would duplicate its menu key.
        case .lightTable: return []
        case .compare: return [k("y")]
        // ⌘C and ⌘V are the clipboard's (the owner, 2026-11-05: "cmd + c would enter the current copy
        // settings clipboard, and cmd + v would paste the settings"); ⇧⌘C, which was Copy Settings, now
        // opens the Copy Settings sheet to choose the groups first (in Capture One ⇧⌘C copies at once and
        // its Adjustments Clipboard tool chooses the groups; this app's sheet is that choice), and ⇧⌘V
        // stays Paste's alias.
        case .copy: return [k("c", .command)]
        case .copyChoosing: return [k("c", [.command, .shift])]
        case .paste: return [k("v", .command)]
        // FilmLab 暗房 (design A): ⇧⌘V opens the paste panel — where the settings go — as ⇧⌘C opens the copy panel.
        case .pasteChoosing: return [k("v", [.command, .shift])]
        // FilmLab: the settings onto every picture the browser shows, after asking (`MacLibraryActions.PasteRequest`).
        case .pasteAll: return [k("v", [.command, .alternate])]
        case .reset: return [k("r", .command)]
        case .export: return [k("d", [.command, .shift])]
        case .selectAll: return [k("a", .command)]
        case .selectNone: return [k("a", [.command, .shift])]
        case .invert: return [k("i", .command)]
        case .previous: return [k(UIKeyCommand.inputLeftArrow, .command)]
        case .next: return [k(UIKeyCommand.inputRightArrow, .command)]
        case .first: return [k(UIKeyCommand.inputHome, .command)]
        case .last: return [k(UIKeyCommand.inputEnd, .command)]
        case .filters: return [k("f", [.command, .shift])]
        // ⌘1–⌘3 are the modes' since design A (the owner, 2026-11-23); the sidebar's tabs keep ⌥⌘1–⌥⌘3.
        case .libraryTab: return [k("1", [.command, .alternate])]
        case .filtersTab: return [k("2", [.command, .alternate])]
        case .infoTab: return [k("3", [.command, .alternate])]
        case .fit: return [k(",")]
        case .actualSize: return [k(".")]
        case .zoomIn: return [k("+", .command), k("=", .command)]
        case .zoomOut: return [k("-", .command)]
        case .fullScreen: return [k("f")]
        case .tableDrag: return [k("h"), k("d")]
        case .tableClick: return [k("v"), k("c")]
        case .tableLoupe: return [k("p"), k("l")]
        case .tableFit: return [k(","), k("0")]
        case .tableActual: return [k("."), k("1")]
        case .tableZoomIn: return [k("+", .command), k("=", .command), k("="), k("+")]
        case .tableZoomOut: return [k("-", .command), k("-")]
        case .tableRight: return [k("r", [.command, .alternate]), k("r")]
        case .tableLeft: return [k("l", [.command, .alternate]), k("r", .shift)]
        }
    }

    var title: String {
        switch self {
        case .original: L("Original")
        case .red: L("Red")
        case .yellow: L("Yellow")
        case .green: L("Green")
        case .blue: L("Blue")
        case .modeLibrary: L("Library")
        case .modeDevelop: L("Develop")
        case .modeGrading: L("Grading")
        case .modePersonalize: L("Personalize")
        case .modeExport: L("Export", as: "the mode")
        case .proMode: L("Simple or Pro")
        case .browser: L("Browser")
        case .column: L("Sidebar")
        case .grid: L("Grid")
        case .crop: L("Crop")
        case .lightTable: L("Light Table")
        case .compare: L("Compare")
        case .copy: L("Copy Settings")
        case .copyChoosing: L("Copy Settings…")
        case .paste: L("Paste Settings")
        case .pasteChoosing: L("Paste Settings…")
        case .pasteAll: L("Paste Settings to All Pictures…")
        case .reset: L("Reset")
        case .export: L("Export")
        case .selectAll: L("Select All")
        case .selectNone: L("Select None")
        case .invert: L("Invert Selection")
        case .previous: L("Previous photo")
        case .next: L("Next photo")
        case .first: L("First Image")
        case .last: L("Last Image")
        case .filters, .filtersTab: L("Filters")
        case .libraryTab: L("Library")
        case .infoTab: L("Info")
        case .fit, .tableFit: L("Fit")
        case .actualSize, .tableActual: L("Actual Size")
        case .zoomIn, .tableZoomIn: L("Zoom In")
        case .zoomOut, .tableZoomOut: L("Zoom Out")
        case .fullScreen: L("Full Screen")
        case .tableDrag: L("Drag")
        case .tableClick: L("Click")
        case .tableLoupe: L("Loupe")
        case .tableRight: L("Rotate Right")
        case .tableLeft: L("Rotate Left")
        }
    }

    // The scene owns Import; ⌘I now belongs to Invert Selection.
    static let importKey: KeyEquivalent = "i"
    static let importModifiers: EventModifiers = [.command, .shift]
}

/// **The mask tools' plain keys** (design/masks/MASKS-SPEC.md §8): the develop page's, registered while a single
/// photograph is open, which takes masks (`PadDevelopPage.maskKeys`), each enabled under the page's free-keys conditions
/// and none while a field is edited (no `allowsDuringTextEditing`: a slider's number box and a row being renamed keep
/// their keys, trap 32). Free on the Mac before them (read 2026-11-12): M, B, E, [ and ] were bound nowhere.
///
/// `[` and `]` with ⇧: a US layout sends `{` `}` with the shift flag; a layout whose shifted key is something else
/// sends the unshifted input with the flag. Both spellings are registered with the shift flag, and `{` `}` bare too (an
/// event whose flags the system has folded into the character). ⌥M: `m` with the option flag, and `µ` (what ⌥M types
/// on a US layout) with it.
enum MaskKey: String, CaseIterable {
    case showMask, maskAlone, brush, eraser, smaller, larger, softer, harder, putDown

    var specs: [MacKeySpec] {
        func k(_ input: String, _ flags: UIKeyModifierFlags = []) -> MacKeySpec { MacKeySpec(input: input, flags: flags) }
        switch self {
        case .showMask: return [k("m")]
        case .maskAlone: return [k("m", .alternate), k("µ", .alternate)]
        case .brush: return [k("b")]
        case .eraser: return [k("e")]
        case .smaller: return [k("[")]
        case .larger: return [k("]")]
        case .softer: return [k("[", .shift), k("{", .shift), k("{")]
        case .harder: return [k("]", .shift), k("}", .shift), k("}")]
        case .putDown: return [k(UIKeyCommand.inputEscape)]
        }
    }

    var title: String {
        switch self {
        case .showMask: L("Show Mask")
        case .maskAlone: L("Show Mask Alone")
        case .brush: L("Brush")
        case .eraser: L("Eraser")
        case .smaller: L("Smaller Brush")
        case .larger: L("Larger Brush")
        case .softer: L("Softer Brush")
        case .harder: L("Harder Brush")
        case .putDown: L("Put the Tool Down, or Leave Masks")
        }
    }
}

/// The settings and menu share this order, including commands owned outside MacShortcut.
@MainActor enum MacShortcutCatalogue {
    enum Group: String, CaseIterable, Identifiable {
        case modes, selection, viewing, developing, clipboard, exporting, windows
        var id: String { rawValue }
        var title: String {
            switch self {
            case .modes: L("Mode")
            case .selection: L("Selection and Flags")
            case .viewing: L("Viewing", as: "shortcuts")
            case .developing: L("Developing and Grading")
            case .clipboard: L("Copy, Paste and Undo")
            case .exporting: L("Export")
            case .windows: L("Window")
            }
        }
    }
    struct Row: Identifiable {
        let id: String
        let title: String
        let specs: [MacKeySpec]
        let keys: [String]
        var proOnly = false
    }
    static func rows(_ group: Group) -> [Row] {
        func shortcut(_ key: MacShortcut, pro: Bool = false) -> Row {
            Row(id: key.rawValue, title: key.title, specs: key.bindings, keys: key.bindings.map(keycap), proOnly: pro)
        }
        func row(_ id: String, _ title: String, _ keys: [String], pro: Bool = false) -> Row {
            Row(id: id, title: title, specs: [], keys: keys, proOnly: pro)
        }
        switch group {
        case .modes:
            return [shortcut(.modeLibrary), shortcut(.modeDevelop), shortcut(.modeGrading, pro: true),
                    shortcut(.modePersonalize), shortcut(.modeExport), row("table", L("Light Table"), ["⇧⌘L"], pro: true), shortcut(.proMode)]
        case .selection:
            return [row("pick", FilmLabFlag.pick.title, ["P", "Z"]), row("reject", FilmLabFlag.reject.title, ["X"]),
                    row("unflag", L("Remove Flag"), ["U"]), row("stars", L("Rating"), ["1–5"]), row("no-stars", L("Clear rating"), ["0"])]
                + [MacShortcut.red, .yellow, .green, .blue, .selectAll, .selectNone, .invert, .previous, .next, .first, .last].map { key in
                    key == .selectNone ? row(key.rawValue, key.title, ["⇧⌘A", "Esc"]) : shortcut(key)
                }
                + [row("arrows", L("Move selection"), ["←", "→", "↑", "↓"]),
                   row("extend", L("Extend selection"), ["⇧←", "⇧→", "⇧↑", "⇧↓"]),
                   row("open", L("Open in Develop"), ["↩"]), row("remove", L("Remove from Library"), ["⌫"])]
        case .viewing:
            return [MacShortcut.original, .compare, .fit, .actualSize, .zoomIn, .zoomOut, .fullScreen, .grid].map { shortcut($0) }
                + [row("preview", L("Preview"), ["⌥⌘P"]), row("larger", L("Larger Thumbnails"), ["⌘+", "⌘="]),
                   row("smaller", L("Smaller Thumbnails"), ["⌘−"])]
                + [MacShortcut.tableDrag, .tableClick, .tableLoupe, .tableFit, .tableActual, .tableZoomIn, .tableZoomOut,
                   .tableRight, .tableLeft].map { key in
                    let r = shortcut(key, pro: true)
                    return Row(id: r.id, title: L("Light Table") + " · " + r.title, specs: r.specs, keys: r.keys, proOnly: true)
                }
        case .developing:
            return [shortcut(.crop), shortcut(.reset)] + MaskKey.allCases.map { key in
                Row(id: "mask.\(key.rawValue)", title: key.title, specs: key.specs, keys: [keycap(key.specs[0])], proOnly: true)
            } + [row("curve.delete", L("Delete Point"), ["⌫", "⌦"], pro: true),
                 row("layer.previous", L("Previous Mask"), ["↑"], pro: true),
                 row("layer.next", L("Next Mask"), ["↓"], pro: true), row("layer.delete", L("Delete Mask"), ["⌫"], pro: true),
                 row("watermark.delete", L("Delete Watermark"), ["⌫"], pro: true),
                 row("watermark.left", L("Move Left"), ["←", "⇧←"], pro: true), row("watermark.right", L("Move Right"), ["→", "⇧→"], pro: true),
                 row("watermark.up", L("Move Up"), ["↑", "⇧↑"], pro: true), row("watermark.down", L("Move Down"), ["↓", "⇧↓"], pro: true)]
        case .clipboard:
            return [row("undo", L("Undo"), ["⌘Z"]), row("redo", L("Redo"), ["⇧⌘Z"])]
                + [MacShortcut.copy, .copyChoosing, .paste, .pasteChoosing, .pasteAll].map { shortcut($0) }
        case .exporting: return [shortcut(.export), row("export.go", L("Start Export"), ["⌘↩"])]
        case .windows:
            return [MacShortcut.browser, .column, .filters, .libraryTab, .filtersTab, .infoTab].map { shortcut($0) }
                + [row("import", L("Import"), [keycap(MacKeySpec(MacShortcut.importKey, modifiers: MacShortcut.importModifiers))]),
                   row("home", L("Home"), ["⇧⌘H"]), row("settings", L("Settings"), ["⌘,"]), row("back", L("Back"), ["⌘["])]
        }
    }
    /// Match the title before the key: arrow and tool keys have different owners on different pages.
    static func location(title: String, specs: [MacKeySpec], catalogue: [(Group, [Row])]) -> (Group, Int)? {
        // A title and its exact keys distinguish the sidebar tabs from the similarly titled modes.
        for (group, rows) in catalogue {
            if let i = rows.firstIndex(where: { $0.title == title && !$0.specs.isEmpty && $0.specs == specs }) { return (group, i) }
        }
        for (group, rows) in catalogue {
            if let i = rows.firstIndex(where: { row in
                let titleMatches = row.title == title || (row.id == "pick" && title == row.title + " (P / Z)")
                return titleMatches && (row.specs.isEmpty ? specs.contains { row.keys.contains(keycap($0)) } : true)
            }) { return (group, i) }
        }
        let selection = catalogue.first { $0.0 == .selection }?.1 ?? []
        if (0...5).contains(where: { MacWords.rating($0) == title }) {
            let id = title == MacWords.rating(0) ? "no-stars" : "stars"
            return (.selection, selection.firstIndex { $0.id == id } ?? 0)
        }
        if [L("Previous"), L("Next"), L("Up"), L("Down"), L("Remove")].contains(title) {
            let id = title == L("Remove") ? "remove" : (specs.contains { $0.flags.contains(.shift) } ? "extend" : "arrows")
            return (.selection, selection.firstIndex { $0.id == id } ?? 0)
        }
        // Dialog keys belong to no tool merely because that tool also uses Esc or Return.
        // Their own catalogue title can still match above (Select None, Put the Tool Down).
        let pageKeys = !specs.isEmpty && specs.allSatisfy {
            $0.flags.isEmpty && [UIKeyCommand.inputEscape, "\r", "\u{3}"].contains($0.input)
        }
        if !pageKeys {
            for (group, rows) in catalogue {
                if let i = rows.firstIndex(where: { !$0.specs.isEmpty && $0.specs == specs }) { return (group, i) }
            }
        }
        return nil
    }
    static func keycap(_ spec: MacKeySpec) -> String {
        var prefix = ""
        if spec.flags.contains(.control) { prefix += "⌃" }
        if spec.flags.contains(.alternate) { prefix += "⌥" }
        if spec.flags.contains(.shift) { prefix += "⇧" }
        if spec.flags.contains(.command) { prefix += "⌘" }
        let key: String
        switch spec.input {
        case UIKeyCommand.inputLeftArrow: key = "←"
        case UIKeyCommand.inputRightArrow: key = "→"
        case UIKeyCommand.inputUpArrow: key = "↑"
        case UIKeyCommand.inputDownArrow: key = "↓"
        case UIKeyCommand.inputHome: key = "↖"
        case UIKeyCommand.inputEnd: key = "↘"
        case UIKeyCommand.inputEscape: key = "Esc"
        case UIKeyCommand.inputDelete: key = "⌫"
        case "\u{7f}": key = "⌦"
        case "\r", "\u{3}": key = "↩"
        case " ": key = L("Space bar")
        default: key = spec.input.uppercased()
        }
        return prefix + key
    }
}

struct MacShortcutButton: View {
    let shortcut: MacShortcut
    var enabled = true
    let action: () -> Void
    init(_ shortcut: MacShortcut, enabled: Bool = true, action: @escaping () -> Void) {
        self.shortcut = shortcut; self.enabled = enabled; self.action = action
    }
    var body: some View {
        MacKeyRegistration(specs: shortcut.bindings, title: shortcut.title, enabled: enabled, action: action)
            .frame(width: 0, height: 0).accessibilityHidden(true)
    }
}

/// Includes every modifier, not just Shift: ⌘← and ← are different commands.
struct MacKeySpec: Hashable {
    let input: String
    let flags: UIKeyModifierFlags
    init(input: String, flags: UIKeyModifierFlags = []) { self.input = input; self.flags = flags }
    init(_ key: KeyEquivalent, modifiers: EventModifiers) {
        switch key {
        case .upArrow: input = UIKeyCommand.inputUpArrow
        case .downArrow: input = UIKeyCommand.inputDownArrow
        case .leftArrow: input = UIKeyCommand.inputLeftArrow
        case .rightArrow: input = UIKeyCommand.inputRightArrow
        case .delete: input = UIKeyCommand.inputDelete
        case .escape: input = UIKeyCommand.inputEscape
        default: input = String(key.character)
        }
        var flags: UIKeyModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.option) { flags.insert(.alternate) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        self.flags = flags
    }
    init?(_ command: UIKeyCommand) {
        guard let input = command.input else { return nil }
        self.input = input
        flags = command.modifierFlags.intersection([.command, .alternate, .control, .shift])
    }
    func hash(into h: inout Hasher) { h.combine(input); h.combine(flags.rawValue) }

    /// The keys the Edit menu owns — Select All, Copy, Paste — and the selector it stands for on each.
    /// A registration on one of them goes by that selector, never as a second menu item on the same key:
    /// the Edit menu's item takes the key first, and gives it to the registration only when no field has
    /// the keys (`MacEditCommands.edit`); a field being edited has its own copy: and paste: as before.
    static let standard: [MacKeySpec: Selector] = [
        MacKeySpec(input: "a", flags: .command): #selector(UIResponder.selectAll(_:)),
        MacKeySpec(input: "c", flags: .command): #selector(UIResponder.copy(_:)),
        MacKeySpec(input: "v", flags: .command): #selector(UIResponder.paste(_:)),
    ]
    /// The spec a standard edit action stands for (`MacKeyAnchor.copy(_:)`'s way into the registry).
    static func standard(for action: Selector) -> MacKeySpec? { standard.first { $0.value == action }?.key }
}

@MainActor
final class MacShortcutRegistry {
    static let shared: MacShortcutRegistry = {
        let registry = MacShortcutRegistry()
        registry.watchEditing()
        return registry
    }()
    struct Entry {
        var specs: [MacKeySpec]
        var title: String
        var enabled: Bool
        var action: () -> Void
        var allowsDuringTextEditing = false
        /// The window the registration's view is in (`side`).
        weak var window: UIWindow?
    }
    /// A second window with keys of its own (胶片对比's, `StockCompareWindow`), and whether it is the one in front. While it
    /// is, its registrations alone are live: 1–4 there are its films and never the main window's ratings, and its Esc
    /// closes it. While it is not, its registrations are dead: ← → in the main window are the photographs', not its films'.
    weak var side: UIWindow? { didSet { if side !== oldValue { rebuild() } } }
    var sideKey = false { didSet { if sideKey != oldValue { rebuild(now: true) } } }
    private func live(_ entry: Entry) -> Bool {
        entry.enabled && ((side != nil && entry.window === side) == (sideKey && side != nil))
    }
    private var entries: [UUID: Entry] = [:]
    private var order: [UUID] = []
    private var pendingRebuild = false
    private struct MenuRow: Equatable {
        let key: MacKeySpec
        let title: String
        let enabled: Bool
    }
    private var lastMenu: [[MenuRow]]?
    private var menuLanguage: AppLanguage?
    /// Whether the menu was last built for a field being edited (`buildMenu`).
    private var builtTyping = false

    /// **A field that takes the keys rebuilds the menu** (issue #112, measured 2026-11-11 on 2.3.2's build): a
    /// menu item's plain key — the ratings' 0–5, Space, the arrows — is offered to the menu before the focused
    /// field (trap 32), and AppKit takes it there: with Temperature's box focused and its own `@FocusState` true,
    /// `5` reached neither the box nor this registry (no `canPerform`, no `perform`), while `7`, which no item
    /// has, went in. So the menu is built again whenever a field begins or ends editing, and while one is
    /// edited it carries no plain key that does not take part in editing (`buildMenu`).
    private func watchEditing() {
        let centre = NotificationCenter.default
        for name in [UITextField.textDidBeginEditingNotification, UITextField.textDidEndEditingNotification,
                     UITextView.textDidBeginEditingNotification, UITextView.textDidEndEditingNotification] {
            centre.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MacShortcutRegistry.shared.typingMayHaveChanged() }
            }
        }
    }

    /// The editing state may have moved (a field began or ended, the search field's `typing`, a ruler's box):
    /// the menu is built again when it no longer matches.
    func typingMayHaveChanged() {
        // The field's own first-responder change lands a moment after its notification.
        DispatchQueue.main.async { [self] in if typing != builtTyping { rebuild(now: true) } }
    }

    func register(_ owner: UUID, entry: Entry) {
        let previous = entries[owner]
        if previous == nil { order.append(owner) }
        entries[owner] = entry
        #if DEBUG
        if previous == nil, CommandLine.arguments.contains("--key-trace") {
            NSLog("[key-registry] registered %@ enabled %d count %d", entry.title, entry.enabled, entries.count)
        }
        #endif
        if previous?.specs != entry.specs || previous?.title != entry.title || previous?.enabled != entry.enabled
            || previous?.allowsDuringTextEditing != entry.allowsDuringTextEditing { rebuild() }
    }
    func unregister(_ owner: UUID) {
        guard entries.removeValue(forKey: owner) != nil else { return }
        order.removeAll { $0 == owner }
        rebuild()
    }
    /// The menu built again: at once (the next turn) where a field began or ended editing — a plain key must not be
    /// the menu's while a field has the keys (trap 32) — and otherwise two display frames on, so that a change of
    /// picture or of page, which registers and lets go of a page's keys and moves what is enabled, is on the screen
    /// before AppKit makes the menu bar again (~20–40 ms of the main thread in a Debug build, by `sample`; 2.4.0 A2b).
    /// Meanwhile a key reaches its registration as it stands (`canPerform`, `perform`); only the menu's greying waits.
    private func rebuild(now: Bool = false) {
        // A rebuild for typing never waits behind one put off for the frames.
        guard now || !pendingRebuild else { return }
        pendingRebuild = true
        let go: () -> Void = { [weak self] in
            guard let self else { return }
            pendingRebuild = false
            let editing = typing
            let rows = FilmLabSwitchTiming.measure("menu.signature") { self.menuRows(editing: editing) }
            guard rows != lastMenu || menuLanguage != Language.shared.current else { builtTyping = editing; return }
            lastMenu = rows
            menuLanguage = Language.shared.current
            #if DEBUG && SPK_ENGINE
            TransitionMarks.mark("menu.rebuild")
            #endif
            UIMenuSystem.main.setNeedsRebuild()
        }
        if now { DispatchQueue.main.async(execute: go) } else { AfterFrame.run(after: 2, go) }
    }
    private func entry(for spec: MacKeySpec) -> Entry? {
        order.reversed().compactMap { entries[$0] }.first { live($0) && $0.specs.contains(spec) }
    }
    #if DEBUG
    /// Every registration of a plain key, newest first: its title and whether it is enabled (`--masks-check`'s keys).
    func registrations(of input: String) -> [String] {
        order.reversed().compactMap { entries[$0] }.filter { $0.specs.contains { $0.input == input && $0.flags.isEmpty } }
            .map { "\($0.title)\($0.enabled ? "" : " (off)")" }
    }
    /// The key commands as the anchor offers them, by input.
    func offered(_ input: String) -> Int { (keyCommands ?? []).filter { $0.input == input }.count }
    #endif
    var typing: Bool { MacKeyFocus.commitEditing != nil || MacKeyFocus.editingField != nil || MacLibraryBrowser.shared.typing }
    func canPerform(_ command: UIKeyCommand) -> Bool {
        guard let spec = MacKeySpec(command), let entry = entry(for: spec) else { return false }
        if typing, ["\r", "\u{3}"].contains(spec.input), MacKeyFocus.editingField is UITextView { return false }
        return !typing || entry.allowsDuringTextEditing
    }
    /// An Edit-menu action (`MacKeySpec.standard`) — its key or its menu item — as the registration on
    /// that key: what the Edit menu (`MacEditCommands`) and the window's anchor ask for copy:, paste: and
    /// selectAll:. False while a field has the keys, which keeps its own.
    func canPerformStandard(_ action: Selector) -> Bool {
        guard let spec = MacKeySpec.standard(for: action) else { return false }
        return canPerform(UIKeyCommand(title: "", action: action, input: spec.input, modifierFlags: spec.flags))
    }
    func performStandard(_ action: Selector) {
        guard let spec = MacKeySpec.standard(for: action) else { return }
        perform(UIKeyCommand(title: "", action: action, input: spec.input, modifierFlags: spec.flags))
    }
    func perform(_ command: UIKeyCommand) {
        guard let spec = MacKeySpec(command), let entry = entry(for: spec), !typing || entry.allowsDuringTextEditing else { return }
        #if DEBUG
        NSLog("[shortcut] %@ · input %@ · modifiers %lu", entry.title, spec.input, spec.flags.rawValue)
        #endif
        if entry.allowsDuringTextEditing {
            MacKeyFocus.endEditing()
            DispatchQueue.main.async { entry.action() }
        } else { entry.action() }
    }
    private func command(_ spec: MacKeySpec, title: String) -> UIKeyCommand {
        // UIMenuBuilder identifies commands by selector + propertyList, not by input. Reusing a
        // selector with nil propertyList makes every item a duplicate and rejects the entire menu.
        let standard = MacKeySpec.standard[spec]
        let command = UIKeyCommand(title: title, image: nil, action: standard ?? #selector(AppDelegate.spkShortcut(_:)),
                                   input: spec.input, modifierFlags: spec.flags,
                                   propertyList: standard != nil ? nil : spec.input + ":" + String(spec.flags.rawValue), alternates: [],
                                   discoverabilityTitle: title, attributes: [], state: .off)
        command.wantsPriorityOverSystemBehavior = true
        return command
    }
    var keyCommands: [UIKeyCommand] {
        var seen: Set<MacKeySpec> = []
        return order.reversed().compactMap { entries[$0] }.filter { live($0) && (!typing || $0.allowsDuringTextEditing) }.flatMap { entry in
            entry.specs.filter { seen.insert($0).inserted }.map { command($0, title: entry.title) }
        }
    }
    private func menuRows(editing: Bool) -> [[MenuRow]] {
        // Canonical key per registration; aliases remain reachable through the same responder commands.
        // Edit already owns Select All, Copy and Paste: their standard selectors reach the anchor or the
        // focused field, so a registration shows its first key Edit does not own (Paste Settings: ⇧⌘V),
        // or none (Select All, Copy Settings' ⌘C).
        var seen: Set<MacKeySpec> = []
        let catalogue = MacShortcutCatalogue.Group.allCases.map { ($0, MacShortcutCatalogue.rows($0)) }
        var grouped: [MacShortcutCatalogue.Group: [(Int, Int, MenuRow)]] = [:]
        // Disabled page registrations must not take the canonical key of a live command.
        let registrations = order.reversed().enumerated().sorted { a, b in
            let liveA = entries[a.element].map(live) == true, liveB = entries[b.element].map(live) == true
            return liveA != liveB ? liveA : a.offset < b.offset
        }
        for (n, owner) in registrations {
            guard let entry = entries[owner] else { continue }
            let available = entry.specs.filter { !$0.input.isEmpty && MacKeySpec.standard[$0] == nil }
            guard !available.isEmpty else { continue } // Edit owns standard selectors.
            guard let key = available.first(where: { !seen.contains($0) }) else { continue }
            seen.insert(key)
            if editing, key.flags.isEmpty, !entry.allowsDuringTextEditing { continue }
            let row = MenuRow(key: key, title: entry.title, enabled: live(entry))
            let place = MacShortcutCatalogue.location(title: entry.title, specs: entry.specs, catalogue: catalogue) ?? (.windows, Int.max)
            grouped[place.0, default: []].append((place.1, n, row))
        }
        return MacShortcutCatalogue.Group.allCases.map { group in
            (grouped[group] ?? []).sorted { a, b in a.0 == b.0 ? a.1 < b.1 : a.0 < b.0 }.map { $0.2 }
        }
    }
    func buildMenu(_ builder: UIMenuBuilder) {
        builtTyping = typing
        let rows = menuRows(editing: builtTyping)
        lastMenu = rows
        menuLanguage = Language.shared.current
        let groups = zip(MacShortcutCatalogue.Group.allCases, rows).compactMap { group, items -> UIMenu? in
            let children = items.map { row in
                let c = command(row.key, title: row.title)
                if !row.enabled { c.attributes = .disabled }
                return c
            }
            guard !children.isEmpty else { return nil }
            return UIMenu(title: group.title, identifier: UIMenu.Identifier("com.spektralab.shortcuts." + group.id), children: children)
        }
        FilmLabUpdateMenu.insert(into: builder)                          // FilmLab › 检查更新… (Sources/Mac/Update)
        builder.remove(menu: UIMenu.Identifier("com.spektralab.shortcuts"))
        builder.insertSibling(UIMenu(title: L("Keyboard Shortcuts"), identifier: UIMenu.Identifier("com.spektralab.shortcuts"),
                                     children: groups), afterMenu: builder.menu(for: .view) == nil ? .edit : .view)
        if let path = FilmLabCheckArgs.menuDump {
            let root = builder.menu(for: .root).map { "root: " + $0.children.map(\.title).joined(separator: " | ") }
                ?? "root: <unavailable>"
            let dump = root + "\n" + groups.map { menu in
                menu.title + "\n" + menu.children.compactMap { element -> String? in
                    guard let c = element as? UIKeyCommand else { return nil }
                    return "  \(c.title) | key=\(c.input ?? "") modifiers=\(c.modifierFlags.rawValue) disabled=\(c.attributes.contains(.disabled))"
                }.joined(separator: "\n")
            }.joined(separator: "\n")
            do { try dump.write(toFile: path, atomically: true, encoding: .utf8) }
            catch { Log.warn(.library, "shortcuts menu dump failed", ["error": error.localizedDescription]) }
        }
    }
}

/// A mounted view owns one registration for all of its aliases, and updates actions with the page's state.
struct MacKeyRegistration: UIViewRepresentable {
    var specs: [MacKeySpec]
    var title: String
    var enabled: Bool
    var action: () -> Void
    var allowsDuringTextEditing = false
    final class Token: UIView {
        let owner = UUID()
        var entry: MacShortcutRegistry.Entry?
        func update(_ entry: MacShortcutRegistry.Entry) {
            self.entry = entry
            self.entry?.window = window
            if window != nil, let entry = self.entry { MacShortcutRegistry.shared.register(owner, entry: entry) }
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            entry?.window = window
            if window != nil, let entry { MacShortcutRegistry.shared.register(owner, entry: entry) }
            else { MacShortcutRegistry.shared.unregister(owner) }
        }
    }
    func makeUIView(context: Context) -> Token { Token(frame: .zero) }
    func updateUIView(_ view: Token, context: Context) {
        view.update(.init(specs: specs, title: title, enabled: enabled, action: action, allowsDuringTextEditing: allowsDuringTextEditing))
    }
    static func dismantleUIView(_ view: Token, coordinator: ()) { MacShortcutRegistry.shared.unregister(view.owner) }
}
