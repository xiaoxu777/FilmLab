import SwiftUI
import UIKit

// Compile the production registry with minimal page/focus stand-ins; this exercises ownership,
// modifier identity and dispatch guards, independently of the live responder-chain gate.
func L(_ text: String, as sense: String = "") -> String { text }
// Exercise the registry and catalogue directly; no page or display-frame loop is mounted.
@MainActor enum AfterFrame { static func run(after: Int, _ action: @escaping () -> Void) {} }
enum FilmLabFlag {
    case pick, reject
    var title: String { self == .pick ? L("Kept") : L("Rejected") }
}
enum MacWords { static func rating(_ value: Int) -> String { "Rating \(value)" } }
@MainActor enum FilmLabCheckArgs { static let menuDump: String? = nil }
@MainActor enum FilmLabUpdateMenu { static func insert(into builder: UIMenuBuilder) {} }
enum Log {
    enum Category { case library }
    static func warn(_ category: Category, _ text: String, _ fields: [String: String]) {}
}
@MainActor enum MacKeyFocus {
    static var editingField: UIView? { nil }
    static var commitEditing: (() -> Void)?
    static func endEditing() { MacLibraryBrowser.shared.typing = false }
}
@MainActor final class MacLibraryBrowser {
    static let shared = MacLibraryBrowser()
    var typing = false
}
@MainActor final class AppDelegate: UIResponder {
    @objc func spkShortcut(_ command: UIKeyCommand) {}
}

@main struct ShortcutSelftest {
    @MainActor static func main() async {
        let registry = MacShortcutRegistry()
        var failures: [String] = []
        var hits: [String] = []
        func expect(_ value: Bool, _ name: String) {
            print("\(value ? "PASS" : "FAIL") \(name)")
            if !value { failures.append(name) }
        }
        func command(_ input: String, _ flags: UIKeyModifierFlags = []) -> UIKeyCommand {
            UIKeyCommand(title: "Check", action: #selector(AppDelegate.spkShortcut(_:)), input: input, modifierFlags: flags)
        }
        let oldPage = UUID(), newPage = UUID()
        let zero = MacKeySpec(input: "0")
        registry.register(oldPage, entry: .init(specs: [zero], title: "Rating", enabled: true, action: { hits.append("rating") }))
        registry.register(newPage, entry: .init(specs: [zero], title: "Fit", enabled: true, action: { hits.append("fit") }))
        registry.unregister(oldPage)
        registry.perform(command("0"))
        expect(hits == ["fit"], "outgoing page cannot unregister replacement's 0 key")
        registry.unregister(newPage)
        expect(!registry.canPerform(command("0")), "removed page leaves no stale 0 command")
        let rating = UUID(), fit = UUID()
        registry.register(rating, entry: .init(specs: [zero], title: "Rating", enabled: false, action: { hits.append("rating") }))
        registry.register(fit, entry: .init(specs: [zero], title: "Fit", enabled: true, action: { hits.append("fit") }))
        registry.perform(command("0"))
        registry.unregister(fit)
        expect(hits == ["fit", "fit"] && !registry.canPerform(command("0")), "table fit never falls through to disabled shell ratings")
        registry.register(rating, entry: .init(specs: [zero], title: "Rating", enabled: true, action: { hits.append("rating") }))
        registry.perform(command("0"))
        expect(hits.last == "rating", "shell ratings resume after table leaves")
        let lower = UUID(), shifted = UUID(), modified = UUID()
        registry.register(lower, entry: .init(specs: [.init(input: "r")], title: "Right", enabled: true, action: { hits.append("right") }))
        registry.register(shifted, entry: .init(specs: [.init(input: "r", flags: .shift)], title: "Left", enabled: true, action: { hits.append("left") }))
        registry.register(modified, entry: .init(specs: [.init(input: "r", flags: [.command, .alternate])], title: "Modified", enabled: true, action: { hits.append("modified") }))
        registry.perform(command("r")); registry.perform(command("r", .shift)); registry.perform(command("r", [.command, .alternate]))
        expect(Array(hits.suffix(3)) == ["right", "left", "modified"], "plain, shifted and command-option keys remain distinct")
        let count = hits.count
        MacLibraryBrowser.shared.typing = true
        registry.perform(command("0")); registry.perform(command("r", .shift))
        expect(hits.count == count && registry.keyCommands.isEmpty && !registry.canPerform(command("r")), "typing blocks dispatch, command enumeration and menu validation")
        MacLibraryBrowser.shared.typing = false
        registry.register(lower, entry: .init(specs: [.init(input: "r")], title: "Updated", enabled: true, action: { hits.append("updated") }))
        registry.perform(command("r"))
        expect(hits.last == "updated", "existing owner uses latest action after a state update")
        let zoom = UUID()
        registry.register(zoom, entry: .init(specs: MacShortcut.zoomIn.bindings, title: "Zoom", enabled: true, action: { hits.append("zoom") }))
        registry.perform(command("+", .command)); registry.perform(command("=", .command))
        expect(Array(hits.suffix(2)) == ["zoom", "zoom"], "canonical shortcut and keyboard-layout alias dispatch the same action")
        expect(Set(MacShortcut.column.bindings).isDisjoint(with: MacShortcut.browser.bindings), "approved Browser and column bindings do not collide")
        let appBindings = MacShortcut.allCases.flatMap(\.bindings)
        expect(!MacShortcut.allCases.contains { ["newVariant", "cloneVariant"].contains($0.rawValue) }
               && !appBindings.contains { [UIKeyCommand.f2, UIKeyCommand.f3].contains($0.input) },
               "variant commands and F2/F3 are absent from the shortcut catalogue")
        expect(MacShortcut.lightTable.bindings.isEmpty, "Go owns Light Table's ⇧⌘L; the registry has no duplicate binding")
        expect(MacShortcut.allCases.filter { $0.bindings.contains(MacKeySpec(input: "p")) } == [.tableLoupe],
               "plain P is not a Light Table mode key; its loupe keeps its shipped binding")
        let catalogue = MacShortcutCatalogue.Group.allCases.map { ($0, MacShortcutCatalogue.rows($0)) }
        func group(_ title: String, _ specs: [MacKeySpec]) -> MacShortcutCatalogue.Group {
            MacShortcutCatalogue.location(title: title, specs: specs, catalogue: catalogue)?.0 ?? .windows
        }
        expect(MacShortcutCatalogue.Group.allCases.map(\.rawValue) == ["modes", "selection", "viewing", "developing", "clipboard", "exporting", "windows"],
               "shortcut groups keep catalogue order, not alphabetical order")
        let table = MacShortcutCatalogue.rows(.modes).first { $0.id == "table" }
        expect(table?.keys == ["⇧⌘L"] && table?.proOnly == true, "Light Table's Go-menu key remains visible in settings")
        let previewKey = MacKeySpec(input: "p", flags: [.command, .alternate])
        expect(!appBindings.contains(previewKey) && group(L("Preview"), [previewKey]) == .viewing,
               "library preview uses free ⌥⌘P; Paste All retains ⌥⌘V")
        let clashingCatalogue = catalogue.map { group, rows in
            (group, rows.map { row in
                row.id == "preview" ? MacShortcutCatalogue.Row(id: row.id, title: row.title, specs: [], keys: ["⌥⌘V"]) : row
            })
        }
        expect(MacShortcutCatalogue.location(title: L("Preview"), specs: MacShortcut.pasteAll.bindings, catalogue: clashingCatalogue)?.0 == .viewing,
               "preview title wins over Paste All's identical ⌥⌘V specs")
        expect(group(MacShortcut.pasteAll.title, MacShortcut.pasteAll.bindings) == .clipboard,
               "Paste All keeps its clipboard group despite the older preview key clash")
        for key in [MacShortcut.libraryTab, .filtersTab, .infoTab] {
            expect(group(key.title, key.bindings) == .windows, "\(key) is a window tab, not a similarly titled mode")
        }
        for key in [MacShortcut.modeLibrary, .modeDevelop, .modeGrading, .modePersonalize, .modeExport] {
            expect(group(key.title, key.bindings) == .modes, "\(key) keeps its mode group")
        }
        expect(group(FilmLabFlag.pick.title + " (P / Z)", [.init(input: "p"), .init(input: "z")]) == .selection,
               "the pick title's alias and matching keys locate its selection row")
        expect(group(L("Select None"), [.init(input: UIKeyCommand.inputEscape)]) == .selection
               && group(MacShortcut.selectNone.title, MacShortcut.selectNone.bindings) == .selection,
               "Escape and ⇧⌘A share the Select None row")
        expect(group(L("Cancel"), [.init(input: UIKeyCommand.inputEscape)]) == .windows,
               "dialog Cancel does not borrow the mask tool's bare Escape group")
        expect(group("Dialog confirm", [.init(input: "\r"), .init(input: "\u{3}")]) == .windows,
               "bare Return aliases fall back to Window when their title has no row")
        expect(group(MaskKey.putDown.title, MaskKey.putDown.specs) == .developing,
               "the mask tool's own Escape title still matches its developing row")
        expect(group("Unlisted crop title", MacShortcut.crop.bindings) == .developing,
               "non-dialog commands retain the exact-specs fallback")
        let identities = registry.keyCommands.compactMap { $0.propertyList as? String }
        expect(identities.count == registry.keyCommands.count && Set(identities).count == identities.count,
               "menu commands sharing a selector have unique non-nil identities")
        let page = UUID()
        registry.register(page, entry: .init(specs: [.init(input: UIKeyCommand.inputEscape)], title: "Cancel",
                                            enabled: true, action: { hits.append("cancel") }, allowsDuringTextEditing: true))
        MacLibraryBrowser.shared.typing = true
        expect(registry.canPerform(command(UIKeyCommand.inputEscape)) && !registry.canPerform(command("0")),
               "page Cancel remains available while typing without enabling rating keys")
        registry.perform(command(UIKeyCommand.inputEscape))
        try? await Task.sleep(for: .milliseconds(10))
        expect(hits.last == "cancel" && !MacLibraryBrowser.shared.typing, "Cancel ends field editing before invoking the page action")
        registry.unregister(page)
        // ⌘C and ⌘V are Copy and Paste Settings (2026-11-05), and Edit's Copy and Paste own those keys: the
        // registry answers them by the standard selectors, so a field being edited keeps its own.
        let copy = UUID(), choosing = UUID(), paste = UUID(), pasteChoosing = UUID()
        registry.register(copy, entry: .init(specs: MacShortcut.copy.bindings, title: "Copy", enabled: true, action: { hits.append("copy") }))
        registry.register(choosing, entry: .init(specs: MacShortcut.copyChoosing.bindings, title: "Copy…", enabled: true, action: { hits.append("sheet") }))
        registry.register(paste, entry: .init(specs: MacShortcut.paste.bindings, title: "Paste", enabled: true, action: { hits.append("paste") }))
        registry.register(pasteChoosing, entry: .init(specs: MacShortcut.pasteChoosing.bindings, title: "Paste…", enabled: true, action: { hits.append("paste-sheet") }))
        expect(MacShortcut.copy.bindings == [MacKeySpec(input: "c", flags: .command)]
               && MacShortcut.copyChoosing.bindings == [MacKeySpec(input: "c", flags: [.command, .shift])]
               && MacShortcut.paste.bindings == [MacKeySpec(input: "v", flags: .command)]
               && MacShortcut.pasteChoosing.bindings == [MacKeySpec(input: "v", flags: [.command, .shift])],
               "⌘C copies and ⌘V pastes; ⇧⌘C and ⇧⌘V open their choice panels")
        let copyKey = registry.keyCommands.first { $0.input == "c" && $0.modifierFlags == .command }
        let pasteKey = registry.keyCommands.first { $0.input == "v" && $0.modifierFlags == .command }
        let aliasKey = registry.keyCommands.first { $0.input == "v" && $0.modifierFlags == [.command, .shift] }
        expect(copyKey?.action == #selector(UIResponder.copy(_:)) && copyKey?.propertyList == nil
               && pasteKey?.action == #selector(UIResponder.paste(_:)) && pasteKey?.propertyList == nil,
               "⌘C and ⌘V go by Edit's copy: and paste:, never as items of their own on Edit's keys")
        expect(aliasKey?.action == #selector(AppDelegate.spkShortcut(_:)) && aliasKey?.propertyList as? String != nil,
               "⇧⌘V stays a shortcut of its own")
        registry.performStandard(#selector(UIResponder.copy(_:)))
        registry.performStandard(#selector(UIResponder.paste(_:)))
        registry.perform(command("c", [.command, .shift])); registry.perform(command("v", [.command, .shift]))
        expect(Array(hits.suffix(4)) == ["copy", "paste", "sheet", "paste-sheet"], "Edit's Copy and Paste reach the settings; shifted keys open the panels")
        let before = hits.count
        MacLibraryBrowser.shared.typing = true
        expect(!registry.canPerformStandard(#selector(UIResponder.copy(_:))) && !registry.canPerformStandard(#selector(UIResponder.paste(_:))),
               "while a field is edited Copy and Paste are not the settings'")
        registry.performStandard(#selector(UIResponder.copy(_:))); registry.performStandard(#selector(UIResponder.paste(_:)))
        expect(hits.count == before, "and a field's ⌘C and ⌘V copy and paste nothing of a picture's")
        MacLibraryBrowser.shared.typing = false
        registry.unregister(copy)
        expect(!registry.canPerformStandard(#selector(UIResponder.copy(_:))) && registry.canPerformStandard(#selector(UIResponder.paste(_:))),
               "with no Copy Settings registered Edit's Copy is left alone")
        // The mask tools' plain keys (MASKS-SPEC §8, `MaskKey`): bound to nothing else of the app's; plain (no ⌘ or ⌃);
        // ⇧[ and ⇧] reach Softer and Harder however the layout spells them, and plain [ ] Smaller and Larger; ⌥M is
        // not M; none while a field is edited; Esc too.
        let maskSpecs = MaskKey.allCases.flatMap(\.specs)
        let appSpecs = Set(MacShortcut.allCases.flatMap(\.bindings))
        expect(Set(maskSpecs).isDisjoint(with: appSpecs) && Set(maskSpecs).count == maskSpecs.count,
               "the mask keys collide with no binding of the app's, nor with each other")
        expect(maskSpecs.allSatisfy { $0.flags.intersection([.command, .control]).isEmpty }, "the mask keys are plain (⇧ and ⌥ at most)")
        var owners: [MaskKey: UUID] = [:]
        for key in MaskKey.allCases {
            let o = UUID(); owners[key] = o
            registry.register(o, entry: .init(specs: key.specs, title: key.title, enabled: true, action: { hits.append("\(key)") }))
        }
        for (cmd, want) in [(command("["), "smaller"), (command("]"), "larger"), (command("{", .shift), "softer"), (command("[", .shift), "softer"),
                            (command("}", .shift), "harder"), (command("]", .shift), "harder"), (command("m"), "showMask"),
                            (command("m", .alternate), "maskAlone"), (command("µ", .alternate), "maskAlone"), (command("b"), "brush"),
                            (command("e"), "eraser"), (command(UIKeyCommand.inputEscape), "putDown")] {
            registry.perform(cmd)
            expect(hits.last == want, "\(cmd.input ?? "?") with \(cmd.modifierFlags.rawValue) reaches \(want) (\(hits.last ?? "nothing"))")
        }
        let beforeTyping = hits.count
        MacLibraryBrowser.shared.typing = true
        for key in MaskKey.allCases { for spec in key.specs { registry.perform(command(spec.input, spec.flags)) } }
        expect(hits.count == beforeTyping && !registry.keyCommands.contains { c in maskSpecs.contains { $0.input == c.input && $0.flags == c.modifierFlags } },
               "no mask key acts while a field is edited, and none is offered to the menu then")
        MacLibraryBrowser.shared.typing = false
        for o in owners.values { registry.unregister(o) }
        // ⌫: the layer's (registered by the page) answers while the Curve's Delete Point is not registered or disabled;
        // the registry answers with the last enabled registration, so a disabled one after it takes nothing.
        let layerDelete = UUID(), curveDelete = UUID()
        registry.register(layerDelete, entry: .init(specs: [.init(input: UIKeyCommand.inputDelete)], title: "Delete Layer", enabled: true, action: { hits.append("layer") }))
        registry.register(curveDelete, entry: .init(specs: [.init(input: UIKeyCommand.inputDelete)], title: "Delete Point", enabled: false, action: { hits.append("point") }))
        registry.perform(command(UIKeyCommand.inputDelete))
        expect(hits.last == "layer", "⌫ with no curve point chosen is the layer's")
        registry.unregister(layerDelete); registry.unregister(curveDelete)

        print("shortcut selftest: \(failures.count) failures")
        exit(failures.isEmpty ? 0 : 1)
    }
}
