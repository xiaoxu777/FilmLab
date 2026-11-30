//  MacVariantActions.swift — New Variant, Clone Variant and Delete Variant (PRD-G §3, part 2): what a person does,
//  over the store's calls (`CatalogSourcesStore.newVariant(of:clone:)`, `deleteVariant(_:)`, part 1).
//
//  Kept for debug checks and existing library data. FilmLab no longer offers variant commands in
//  its interface; removing those entry points does not change these store operations.
//
//  - **What it acts on** (`targets`): the chosen cells, one per image — the focused cell where the image's focused
//    variant is among them, else its first chosen one (PRD-G §3: "one new variant each, of the focused variant of each
//    image"). Delete acts on every chosen cell.
//  - **After New or Clone** the new cells are chosen (the focused image's new cell focused and scrolled to), and in
//    冲洗/编辑 the focused one's is opened on the page (`MacDevelopBar.open`, what a browser row asks for there).
//  - **Delete** asks first (`confirmingDelete`: the edit and the history cannot be had back; the file stays). A
//    variant open in 冲洗/编辑 is left for its neighbour first, as Capture One moves to the next variant: the one now
//    at its place in the image, else the one before it.
//  - **Refused, with the reason** (`refusal`): a pair or a double (§7.5: the items greyed, the reason under them, not
//    hidden), a picture with no library behind it, Delete on an image's last variant, Delete of every variant of an
//    image at once, Delete of a frame an export batch holds (trap 34: the batch reads that frame's edit when its turn
//    comes; New and Clone make frames no batch holds, and the page they open is not what an export reads here). One
//    of Capture One's own variants in a mirror is refused by the helper (`read_only`), and said in its own words.

import SwiftUI

@MainActor @Observable
final class MacVariantActions {
    static let shared = MacVariantActions()

    enum Act: String, CaseIterable, Sendable {
        case new, clone, delete
        var title: String {
            switch self {
            case .new: L("New Variant")
            case .clone: L("Clone Variant")
            case .delete: L("Delete Variant")
            }
        }
        var symbol: String {
            switch self {
            case .new: "plus.square.on.square"
            case .clone: "square.on.square.dashed"
            case .delete: "minus.square"
            }
        }
    }

    /// Delete Variant, asked first: the cells it is about to take.
    private(set) var deleting: [MacImage] = []
    var confirmingDelete = false
    /// An act under way: a second press waits for it (two New Variants at once would each make one, as asked, but a
    /// key held down repeating would make many).
    private(set) var busy = false

    // MARK: what it acts on

    /// The cells the context menu's items act on: the chosen ones when `image` is one of several chosen, else `image`.
    static func chosen(_ image: MacImage, rows: [MacImage]) -> [MacImage] {
        let browser = MacLibraryBrowser.shared
        let many = browser.selection.contains(image.id) && browser.selection.count > 1
        return many ? rows.filter { browser.selection.contains($0.id) } : [image]
    }

    /// The cells the Image menu and F2 / F3 act on: in 冲洗/编辑 the open frame's cell, or the chosen cells where the
    /// person has chosen others beside it; in 图库 the chosen cells.
    static func menuCells(_ model: AppServices) -> [MacImage] {
        let rows = model.macLibrary.actionRows
        let selection = MacLibraryBrowser.shared.selection
        let chosen = rows.filter { selection.contains($0.id) }
        if MacShellPath.develop(model.router.path) != nil, let open = MacShellBar.shared.develop?.frameID {
            guard let cell = rows.first(where: { $0.develop?.frameID == open }) else { return [] }
            return chosen.count > 1 && chosen.contains(where: { $0.id == cell.id }) ? chosen : [cell]
        }
        return chosen
    }

    /// One cell per image for New and Clone: the image's focused variant where it is chosen, else its first chosen one.
    static func targets(_ cells: [MacImage]) -> [MacImage] {
        let focus = MacLibraryBrowser.shared.focus
        var seen: [String: Int] = [:]
        var out: [MacImage] = []
        for c in cells {
            let key = c.id.source.uuidString + "/" + c.id.image
            if let i = seen[key] {
                if c.id == focus { out[i] = c }
            } else {
                seen[key] = out.count
                out.append(c)
            }
        }
        return out
    }

    // MARK: whether, and why not

    /// Why `act` cannot be done on `cells` now, in the words a greyed item shows under it; nil where it can.
    static func refusal(_ act: Act, _ cells: [MacImage], model: AppServices) -> String? {
        guard !cells.isEmpty else { return L("Choose a picture first.") }
        let store = model.macLibrary
        let library = model.library
        if cells.contains(where: { c in
            c.kind == .pair || c.develop.map { library.isCompositeFrame($0.frameID) } == true
        }) {
            return L("Pairs and double exposures do not have variants yet.")
        }
        if cells.contains(where: { c in store.sources.first { $0.id == c.id.source }.map { !$0.isHelperBacked || $0.kind == .appLibrary } ?? true }) {
            return L("This library does not keep variants.")
        }
        guard act == .delete else { return nil }
        if cells.contains(where: { $0.variantCount < 2 }) {
            return cells.count == 1 ? L("This is the picture's only variant.") : L("One of these is its picture's only variant.")
        }
        // Every present variant of one image chosen: one must stay (Move to Trash deals with the picture).
        var perImage: [String: Int] = [:]
        for c in cells { perImage[c.id.source.uuidString + "/" + c.id.image, default: 0] += 1 }
        if cells.contains(where: { perImage[$0.id.source.uuidString + "/" + $0.id.image] ?? 0 >= $0.variantCount }) {
            return L("Every variant of a picture is chosen. One must stay: Move to Trash removes the picture.")
        }
        let frames = Set(cells.compactMap { $0.develop?.frameID })
        if model.exporter.isExporting, model.exporter.batch?.items.contains(where: { frames.contains($0.id) }) == true {
            return L("This variant is being exported. Delete it when the export is done.")
        }
        return nil
    }

    // MARK: doing it

    /// New or Clone of `cells` (one per image, `targets`), or Delete Variant asked of `cells`.
    func perform(_ act: Act, _ cells: [MacImage], model: AppServices) {
        let actions = MacLibraryActions.shared
        if let why = Self.refusal(act, cells, model: model) {
            actions.refusalTitle = act.title
            actions.refusal = why
            return
        }
        switch act {
        case .new, .clone: make(clone: act == .clone, Self.targets(cells), model: model)
        case .delete:
            deleting = cells
            confirmingDelete = true
        }
    }

    private func make(clone: Bool, _ cells: [MacImage], model: AppServices) {
        guard !busy else { return }
        busy = true
        let store = model.macLibrary
        let browser = MacLibraryBrowser.shared
        let focus = browser.focus
        Task {
            defer { busy = false }
            var made: [CatalogSourcesStore.MadeVariant] = []
            var focused: CatalogSourcesStore.MadeVariant?
            for c in cells {
                do {
                    #if DEBUG && SPK_ENGINE
                    TransitionMarks.mark("helper>")
                    defer { TransitionMarks.mark("helper<") }
                    #endif
                    let m = try await store.newVariant(of: c.id, clone: clone)
                    made.append(m)
                    if c.id == focus || focused == nil { focused = m }
                } catch {
                    MacLibraryActions.shared.refusalTitle = clone ? Act.clone.title : Act.new.title
                    MacLibraryActions.shared.refusal = Self.said(error, c)
                    break
                }
            }
            guard let focused else { return }
            // The new cells chosen, the focused image's in focus: what a person looks at next.
            browser.selection = Set(made.map(\.cell))
            browser.focus = focused.cell
            browser.anchor = focused.cell
            browser.scrollTarget = focused.cell
            // In 冲洗/编辑 the new variant is opened on the page, as Capture One shows the variant it made — once the
            // selection is on the screen: in the same turn the page's change of frame held the new cell's selection
            // back with it (2.4.0 A2b: ~250–370 ms from the helper's answer, Debug, the transitions case).
            if MacShellPath.develop(model.router.path) != nil {
                AfterFrame.run(after: 2) { MacShellBar.shared.develop?.open(focused.frame) }
            }
        }
    }

    /// Delete, confirmed.
    func delete(model: AppServices) {
        let cells = deleting
        deleting = []
        guard !cells.isEmpty, !busy else { return }
        if let why = Self.refusal(.delete, cells, model: model) {
            MacLibraryActions.shared.refusalTitle = Act.delete.title
            MacLibraryActions.shared.refusal = why
            return
        }
        busy = true
        let store = model.macLibrary
        let browser = MacLibraryBrowser.shared
        Task {
            defer { busy = false }
            // A variant open on the page is left for its neighbour first (Capture One moves to the next variant): the
            // page never shows a frame that is going.
            let open = MacShellPath.develop(model.router.path) != nil ? MacShellBar.shared.develop : nil
            let leaving = cells.first { $0.develop?.frameID != nil && $0.develop?.frameID == open?.frameID }
            var neighbour: MacImage?
            if let leaving {
                let siblings = store.images.filter { $0.id.source == leaving.id.source && $0.id.image == leaving.id.image }
                let staying = siblings.filter { s in !cells.contains { $0.id == s.id } }
                let at = siblings.firstIndex { $0.id == leaving.id } ?? 0
                neighbour = staying.first { s in (siblings.firstIndex { $0.id == s.id } ?? 0) > at } ?? staying.last
            }
            if let neighbour, let open {
                if let frame = neighbour.develop?.frameID {
                    open.open(frame)
                } else if let made = try? await store.frames(for: [neighbour.id]), let frame = made.frames[neighbour.id] {
                    open.open(frame)
                }
                // The page lets go of the frame before it goes.
                for _ in 0..<50 where MacShellBar.shared.develop?.frameID == leaving?.develop?.frameID {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            var gone = 0
            for c in cells {
                do {
                    try await store.deleteVariant(c.id)
                    gone += 1
                } catch {
                    MacLibraryActions.shared.refusalTitle = Act.delete.title
                    MacLibraryActions.shared.refusal = Self.said(error, c)
                    break
                }
            }
            if gone > 0 {
                // The image's cells were numbered again; the neighbour (or the image's first) is chosen.
                let pick = neighbour.flatMap { n in store.images.first { $0.develop?.frameID != nil && $0.develop?.frameID == n.develop?.frameID } }
                    ?? store.images.first { c in cells.contains { $0.id.source == c.id.source && $0.id.image == c.id.image } }
                if let pick {
                    browser.selection = [pick.id]
                    browser.focus = pick.id
                    browser.anchor = pick.id
                }
            }
        }
    }

    func cancelDelete() { deleting = [] }

    /// A refusal from the store or the helper, as the person reads it.
    static func said(_ error: Error, _ cell: MacImage) -> String {
        switch error as? MacLibraryError {
        case .readOnly? where cell.fromCaptureOne:
            L("This variant is Capture One's own. Delete it in Capture One: SpektraLab never changes a Capture One catalog.")
        case .lastVariant?: L("This is the picture's only variant.")
        case .notForVariants?: L("Pairs and double exposures do not have variants yet.")
        default: L(shown: error.localizedDescription)
        }
    }

    /// The confirmation's words: "Delete variant 2 of 3 of IMG_0001.jpg?" / "Delete 3 variants?".
    var deleteTitle: String {
        guard deleting.count == 1, let c = deleting.first else { return L("Delete \(deleting.count) variants?") }
        return L("Delete variant \(c.variantNumber) of \(c.variantCount) of \(c.fileName)?")
    }
    var deleteMessage: String {
        deleting.count == 1 ? L("Its edit, previews and edit history are deleted and cannot be had back. The file stays.")
                            : L("Their edits, previews and edit histories are deleted and cannot be had back. The files stay.")
    }
}

/// Delete Variant's question, drawn with the library's own (`macLibraryDialogs`).
struct MacVariantDialogs: ViewModifier {
    @Environment(AppServices.self) private var model

    func body(content: Content) -> some View {
        let acts = MacVariantActions.shared
        content
            .confirmationDialog(acts.deleteTitle,
                                isPresented: Binding(get: { acts.confirmingDelete }, set: { acts.confirmingDelete = $0 }),
                                titleVisibility: .visible) {
                Button(L("Delete Variant"), role: .destructive) { acts.delete(model: model) }
                Button(L("Cancel"), role: .cancel) { acts.cancelDelete() }
            } message: {
                Text(acts.deleteMessage)
            }
    }
}

/// An explicitly requested check launch, using only copies in the supplied scratch folder.
/// Kept with the removal model so Release checks use the same paths as the interface, without debug UI checks.
@MainActor enum FilmLabVersionTest {
    private static var started = false
    private struct Snapshot: Codable, Equatable {
        var image: String, variant: String
        var frame: UUID?
        var edit: FrameEdit?
        var preview: DevelopedPicture?
        var picture: PictureRef?
        var rating: Int
        var label: MacColorLabel?
        var flag: FilmLabFlag?
        var exported: Date?
        var history: Int
    }
    private struct Manifest: Codable { var survivors: [Snapshot]; var deleted: [String] }
    private static func require(_ value: Bool, _ text: String) throws {
        if !value { throw NSError(domain: "FilmLabVersionTest", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
    }
    static func startIfAsked(_ model: AppServices) {
        guard !started, Bundle.main.bundleIdentifier?.contains(".check.") == true,
              let path = FilmLabCheckArgs.versionTestFolder, path.hasPrefix("/"), path != "/",
              let log = FilmLabCheckArgs.versionTestLog, log.hasPrefix("/") else { return }
        started = true
        Task {
            var lines: [String] = [], status: Int32 = 0
            do {
                try FileManager.default.createDirectory(at: URL(fileURLWithPath: log).deletingLastPathComponent(), withIntermediateDirectories: true)
                try await Task.sleep(for: .seconds(3))
                let folder = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
                try await run(model, folder: folder, lines: &lines)
                lines.append("PASS version removal check")
            } catch { status = 1; lines.append("FAIL \(error.localizedDescription)") }
            do { try (lines.joined(separator: "\n") + "\n").write(toFile: log, atomically: true, encoding: .utf8) }
            catch { status = 1; FileHandle.standardError.write(Data("FAIL version test log: \(error)\n".utf8)) }
            await model.history.drained()
            model.library.flush()
            await model.macLibrary.host.shutdown()
            exit(status)
        }
    }
    private static func snapshot(_ row: MacImage, model: AppServices) async throws -> Snapshot {
        let frame = (row.develop?.frameID).flatMap { model.library.frame($0) }
        let steps: Int
        if let id = frame?.id {
            let listing = try await model.history.ask("version removal check") { try await $0.listing(id) }
            steps = listing?.steps.count ?? 0
        } else { steps = 0 }
        guard let variant = row.variant else { throw MacLibraryError.notForVariants }
        return Snapshot(image: row.id.image, variant: variant, frame: frame?.id, edit: frame?.edit,
                        preview: frame?.developed, picture: frame?.picture, rating: row.rating, label: row.colorLabel,
                        flag: FilmLabFlags.shared.flag(row), exported: frame.flatMap { FilmLabExportLog.shared.exportedAt($0.id) }, history: steps)
    }
    private static func assertSurvivors(_ saved: [Snapshot], store: CatalogSourcesStore, model: AppServices) async throws {
        await store.loadAll()
        for before in saved {
            guard let row = store.images.first(where: { $0.id.image == before.image && $0.variant == before.variant }) else {
                throw NSError(domain: "FilmLabVersionTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "survivor missing: \(before.variant)"])
            }
            let after = try await snapshot(row, model: model)
            try require(!row.isTrashed && before == after, "survivor changed: \(before.variant)")
        }
    }
    private static func remove(_ rows: [MacImage], model: AppServices, permanent: Bool) async throws {
        let actions = MacLibraryActions()
        // An empty frame set proves the permanent-version question does not depend on a FilmLab edit.
        let frames = permanent ? Set<UUID>() : Set(rows.compactMap { $0.develop?.frameID })
        actions.removeFromSpektraLab(rows, frames: frames, store: model.macLibrary)
        try require(!permanent || actions.confirmingRemoval, "version removal skipped confirmation")
        if actions.confirmingRemoval { actions.remove(model, model.library) }
        await actions.removalTask?.value
        if let error = actions.refusal { throw NSError(domain: "FilmLabVersionTest", code: 3, userInfo: [NSLocalizedDescriptionKey: error]) }
        await model.history.drained()
    }
    private static func run(_ model: AppServices, folder: URL, lines: inout [String]) async throws {
        let fm = FileManager.default, store = model.macLibrary
        let manifestFile = folder.appendingPathComponent("misc6-version-test.json")
        await store.start()
        _ = try await store.open(folder)
        await store.apply(MacImageQuery())
        await store.select(collection: store.tree.defaultSelection)
        await store.loadAll()
        FilmLabFlags.shared.attach(store)
        if FilmLabCheckArgs.versionTestReopen {
            let saved = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestFile))
            try await assertSurvivors(saved.survivors, store: store, model: model)
            try require(!store.images.contains { $0.variant.map(saved.deleted.contains) == true }, "deleted version returned")
            lines.append("PASS survivors, edits, previews, ratings, labels, flags, export state and history after relaunch")
            return
        }
        try require(!fm.fileExists(atPath: manifestFile.path), "manifest exists; use --filmlab-version-test-reopen")
        guard let template = store.images.first(where: { $0.kind != .pair && fm.fileExists(atPath: $0.url.path) }) else {
            throw MacLibraryError.unreadable(folder.lastPathComponent)
        }
        let original = try Data(contentsOf: template.url)
        var saved: [Snapshot] = [], deleted: [String] = [], rest: [MacImage] = []
        for primary in [false, true] {
            let name = "misc6-version-\(primary ? "primary" : "secondary")"
            let file = folder.appendingPathComponent(name).appendingPathExtension(template.url.pathExtension)
            try require(!fm.fileExists(atPath: file.path), "scratch fixture already exists: \(file.lastPathComponent)")
            try fm.copyItem(at: template.url, to: file)
            await store.synchronize(store.selectedSourceID)
            await store.loadAll()
            guard let first = store.images.first(where: { $0.url == file }) else { throw MacLibraryError.unreadable(file.lastPathComponent) }
            _ = try await store.frames(for: [first.id], focus: first.id)
            _ = try await store.newVariant(of: first.id, clone: false)
            _ = try await store.newVariant(of: first.id, clone: false)
            var rows = store.images.filter { $0.id.image == first.id.image }
            try require(rows.count == 3, "three versions not made")
            for (n, row) in rows.enumerated() {
                guard let id = row.develop?.frameID else { throw MacLibraryError.unreadable(row.fileName) }
                var edit = FrameEdit.default; edit.adjustments.exposure = Double(n + 1) / 4
                _ = model.pasteOntoLibrary(SettingsClip(groups: [.light], settings: edit, sourceName: name, sourceAspect: 1.5), onto: [id])
                try await store.setRating(n + 1, for: [row.id])
                try await store.setColorLabel([MacColorLabel.red, .green, .blue][n], for: [row.id])
                FilmLabFlags.shared.set(n == 0 ? .pick : n == 1 ? .reject : nil, for: [row])
                model.develop(id)
            }
            let deadline = Date().addingTimeInterval(120)
            while Date() < deadline, rows.contains(where: { row in
                (row.develop?.frameID).flatMap { model.library.frame($0) }.map { $0.developed == nil || $0.develop.isBusy } ?? true
            }) { try await Task.sleep(for: .milliseconds(100)) }
            await model.history.drained()
            store.refreshDevelopInfo()
            rows = store.images.filter { $0.id.image == first.id.image }
            try require(rows.allSatisfy { ($0.develop?.frameID).flatMap { model.library.frame($0)?.developed } != nil }, "previews did not finish")
            if primary { FilmLabFlags.shared.legacyPrimaryForVersionTest(rows[0]) }
            let target = rows[primary ? 0 : 1]
            var survivors: [Snapshot] = []
            for row in rows where row.id != target.id { survivors.append(try await snapshot(row, model: model)) }
            // The second removal mixes one primary version with all remaining versions of the first photo.
            try await remove([target] + (primary ? rest : []), model: model, permanent: true)
            try await assertSurvivors(survivors, store: store, model: model)
            try require(store.images.filter { $0.id.image == first.id.image }.count == 2, "photo was trashed or wrong versions removed")
            deleted.append(target.variant!)
            lines.append("PASS \(primary ? "primary (legacy flag)" : "secondary") removal keeps two untouched versions")
            if primary {
                let two = store.images.filter { $0.id.image == first.id.image }
                let extra = two[1]
                guard let last = survivors.first(where: { $0.variant != extra.variant }) else {
                    throw MacLibraryError.notForVariants
                }
                try await remove([extra], model: model, permanent: true)
                try await assertSurvivors([last], store: store, model: model)
                let single = store.images.filter { $0.id.image == first.id.image }
                try require(single.count == 1 && single[0].id.variant == nil, "last cell did not use its single-version id")
                survivors = [last]; deleted.append(extra.variant!)
                lines.append("PASS two-to-one keeps frame, edit, preview and UUID flag when the cell id drops its variant")
                try require(try await store.versionRemovalImage(rest[0].id).trashed, "last versions did not go to library trash")
                MacLibraryActions.shared.putBack(rest, store: store)
                let until = Date().addingTimeInterval(15)
                while Date() < until, try await store.versionRemovalImage(rest[0].id).trashed {
                    try await Task.sleep(for: .milliseconds(100))
                }
                let detail = try await store.versionRemovalImage(rest[0].id)
                try require(!detail.trashed, "Put Back did not restore photo")
                await store.loadAll()
                let restored = store.images.filter { $0.id.image == rest[0].id.image }
                try require(restored.count == 2, "Put Back lost versions")
                for row in restored { saved.append(try await snapshot(row, model: model)) }
                saved += survivors
                lines.append("PASS mixed removal trashes only the whole photo; Put Back restores both cells")
            } else { rest = store.images.filter { $0.id.image == first.id.image } }
            try require(try Data(contentsOf: file) == original, "original bytes changed")
        }
        try require(try Data(contentsOf: template.url) == original, "template bytes changed")
        try await model.library.checkpoint()
        try JSONEncoder().encode(Manifest(survivors: saved, deleted: deleted)).write(to: manifestFile, options: .atomic)
        lines.append("PASS original files unchanged; partial-version removal has no undo or Put Back")
    }
}
