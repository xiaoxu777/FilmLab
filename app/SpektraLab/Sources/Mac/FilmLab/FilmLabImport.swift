//  FilmLabImport.swift — where FilmLab keeps the photographs it imports, and the import itself.
//
//  The owner, 2026-11-22: "开始应该选一个目标目录用于存储导入的照片，照片不要停在卡上。或者让用户自己选". So:
//
//  - **Copy to my photo folder** (the default): Import Photos… copies every picture under the folder picked — a
//    card's DCIM folder, say — into `<photo folder>/<the picked folder's name>`, then opens that copy as the
//    project. The card can be taken out once it is done; the originals are only read. A file already there with
//    the same name and size is skipped, so importing the same card again copies only what is new; a different
//    file with the same name is kept beside it ("B0001281 2.3FR"). Nothing is ever overwritten or deleted.
//  - **Leave them where they are**: the folder picked is opened as it is, as before.
//
//  The choice and the folder are asked for in the welcome tour and changed from the home page (`StorageChoice`).

import SwiftUI

@MainActor
@Observable
final class FilmLabImport {
    static let shared = FilmLabImport()

    enum Mode: String { case copy, inPlace }

    private static let modeKey = "filmlab.import.mode"
    private static let folderKey = "filmlab.import.folder"

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    var folder: URL {
        didSet { UserDefaults.standard.set(folder.path, forKey: Self.folderKey) }
    }

    /// The import running, or just finished (shown for a moment), or nil.
    var run: Run?

    @Observable final class Run {
        let name: String
        let counter = FilmLabImportProgress()
        var copied = 0
        var skipped = 0
        var finished: Bool
        var problem: String?
        init(name: String, finished: Bool = false, problem: String? = nil) {
            self.name = name
            self.finished = finished
            self.problem = problem
        }
    }

    @ObservationIgnored private var askingPanel = false
    private(set) var openingFolder = false
    /// The panel's grants bridge presentation; the import session acquires its own before these are returned.
    @ObservationIgnored private var panelPicks: [URL] = []

    func takePanelPicks() -> [URL] {
        let access = panelPicks
        panelPicks = []
        return access
    }

    func releasePanelPicks() {
        FilmLabPickedURL.release(takePanelPicks())
    }

    /// `~/Pictures/FilmLab`: the default photo folder.
    static var defaultFolder: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent("FilmLab", isDirectory: true)
    }

    private init() {
        let d = UserDefaults.standard
        mode = FilmLabImportProbe.shared?.mode ?? Mode(rawValue: d.string(forKey: Self.modeKey) ?? "") ?? .copy
        folder = FilmLabImportProbe.shared?.folder ?? d.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultFolder
    }

    /// The photo folder as a person reads it: `~/Pictures/FilmLab`.
    var folderShown: String {
        let home = NSHomeDirectory()
        let p = folder.path
        return p.hasPrefix(home) ? "~" + p.dropFirst(home.count) : p
    }

    /// Asks for another photo folder (Finder's panel).
    func chooseFolder() async {
        guard let url = await MacOpenPanel.choose(multiple: false)?.first else { return }
        folder = url
    }

    /// One folder keeps the project shortcut. Files and mixed picks go through the import page unchanged.
    func importPhotos(store: any MacLibraryData, router: AppRouter, then done: @escaping () -> Void = {}) {
        guard !askingPanel, run?.finished != false else { return }
        askingPanel = true
        Task {
            defer { askingPanel = false }
            let answer: [URL]?
            if let probe = FilmLabImportProbe.shared, probe.hasList { answer = probe.panelAnswer() }
            else if FilmLabCheckCopy.isOne, let paths = FilmLabCheckArgs.value("--filmlab-import-answer") {
                answer = paths.split(separator: "|").map { URL(filePath: String($0), directoryHint: .inferFromPath) }
            } else { answer = await MacOpenPanel.choose(multiple: true) }
            guard let urls = answer, let picked = urls.first else { return }
            let destination = folder
            let (access, shortcut, inside) = await Task.detached(priority: .userInitiated) {
                let access = urls.filter { $0.startAccessingSecurityScopedResource() }
                guard urls.count == 1, let pick = FilmLabPickedURL.read([picked], documents: true).first,
                      pick.directory, !pick.document else { return (access, false, false) }
                let root = destination.standardizedFileURL.path
                return (access, true, pick.key == root || pick.key.hasPrefix(root + "/"))
            }.value
            FilmLabImportProbe.shared?.mark("panel_scopes_done", count: access.count)
            guard shortcut else {
                releasePanelPicks()
                panelPicks = access
                if MacShellPath.develop(router.path) != nil { router.toLibrary() }
                FilmLabHome.shared.hideHome()
                MacLibraryBrowser.shared.finderPicks = urls
                MacLibraryBrowser.shared.importAsked = true
                return
            }
            defer { FilmLabPickedURL.release(access) }
            if mode == .inPlace || inside {
                FilmLabImportProbe.shared?.mark("folder_inplace")
                await open(picked, keepInPlace: mode == .inPlace, store: store, router: router, done: done)
            } else {
                await copy(picked, store: store, router: router, done: done)
            }
        }
    }

    private func recordProject(_ id: UUID, folder: URL, copies: [String: String]?) {
        do { try FilmLabProjectDeleteManifest.save(id, folder: folder, copies: copies, support: CatalogSourcesStore.root) }
        catch {
            run?.problem = error.localizedDescription
            Log.warn(.library, "project receipt unavailable; files kept in place", ["error": error.localizedDescription])
        }
    }

    private func open(_ url: URL, name: String? = nil, imported: Int? = nil, partial: Bool = false,
                      copies: [String: String]? = nil, keepInPlace: Bool = false,
                      store: any MacLibraryData, router: AppRouter, done: () -> Void) async {
        openingFolder = true
        defer { openingFolder = false }
        do {
            let previous = Set(store.sources.map(\.id))
            let source = try await store.open(url, name: name)
            if source.kind == .folder, copies != nil || keepInPlace || !previous.contains(source.id) {
                recordProject(source.id, folder: url, copies: copies)
            }
            if imported != nil, previous.contains(source.id) { await store.synchronize(source.id) }
            if let copies { FilmLabJPEGNotice.shared.imported(copies.keys.count(where: FilmLabJPEG.isOne)) }
            else if !previous.contains(source.id), source.kind == .folder {
                FilmLabJPEGNotice.shared.imported(await Task.detached { FilmLabJPEG.count(FilmLabCopier.pictures(under: url)) }.value)
            }
            if MacShellPath.develop(router.path) != nil { router.toLibrary() }
            done()
            FilmLabHome.shared.hideHome()
            FilmLabImportProbe.shared?.published(source: source.id, imported: imported ?? store.total, partial: partial)
        } catch {
            FilmLabImportProbe.shared?.fail(error.localizedDescription)
            run = Run(name: url.lastPathComponent, finished: true, problem: error.localizedDescription)
        }
    }

    private func copy(_ source: URL, store: any MacLibraryData, router: AppRouter, done: @escaping () -> Void) async {
        let target = folder.appendingPathComponent(source.lastPathComponent, isDirectory: true)
        let current = Run(name: source.lastPathComponent)
        run = current
        await copyItems([source], into: target, run: current, directories: [source]) { target, count, partial, receipts in
            await self.open(target, imported: count, partial: partial, copies: receipts, store: store, router: router, done: done)
        }
    }

    /// No copy task is cancelled in-flight. Finish its atomic install, then register the
    /// completed prefix, even when the next file fails or the user presses Cancel.
    private func copyItems(_ items: [URL], into wanted: URL, run current: Run, freeName: Bool = false, directories: Set<URL>? = nil,
                           landed: (URL, Int, Bool, [String: String]) async -> Void) async {
        let counter = current.counter
        let (target, jobs, access) = await Task.detached(priority: .userInitiated) {
            let access = items.filter { $0.startAccessingSecurityScopedResource() }
            let target = freeName ? Self.freeFolder(wanted) : wanted
            return (target, Self.jobs(items, into: target, counter: counter, directories: directories), access)
        }.value
        defer { FilmLabPickedURL.release(access) }
        counter.setTotal(jobs.count)
        FilmLabImportProbe.shared?.mark("scan_done", count: jobs.count)
        let (result, receipts) = await Task.detached(priority: .userInitiated) {
            let root = target.pathComponents
            var receipts: [String: String] = [:]
            let result = FilmLabCopier.copyJobs(jobs, stopped: { counter.snapshot.cancelled }, installed: { actual in
                let parts = actual.pathComponents
                if parts.starts(with: root), parts.count > root.count {
                    receipts[parts.dropFirst(root.count).joined(separator: "/")] = try? FilmLabProjectDeleteManifest.identity(actual)
                }
            }, completed: { copied in
                counter.advance(copied ? 1 : 0, skipped: copied ? 0 : 1)
            })
            return (result, receipts)
        }.value
        let (copied, skipped, failure) = result
        current.copied = copied
        current.skipped = skipped
        let stopped = counter.snapshot.cancelled && (jobs.isEmpty || copied + skipped < jobs.count)
        current.problem = failure ?? (stopped ? L("The import was stopped. What was copied is kept.")
            : jobs.isEmpty ? L("There are no photographs in this folder.") : nil)
        FilmLabImportProbe.shared?.mark("copy_done", count: copied)
        if copied + skipped > 0 {
            await landed(target, copied, stopped || failure != nil, receipts)
        } else if stopped {
            FilmLabImportProbe.shared?.emptyCancellation()
        } else if let problem = current.problem {
            FilmLabImportProbe.shared?.fail(problem)
        }
        current.finished = true
        if current.problem == nil {
            try? await Task.sleep(for: .seconds(2.5))
            if run === current { run = nil }
        }
    }

    /// Each picture of `items` and where it goes under `target`: a file at the top, a folder's with its own sub-folders.
    private nonisolated static func jobs(_ items: [URL], into target: URL, counter: FilmLabImportProgress, directories: Set<URL>? = nil) -> [(URL, URL)] {
        var out: [(URL, URL)] = []
        for item in items {
            if counter.snapshot.cancelled { break }
            let directory: Bool
            if let directories { directory = directories.contains(item) }
            else {
                var dir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: item.path, isDirectory: &dir) else { continue }
                directory = dir.boolValue
            }
            if directory {
                for file in FilmLabCopier.pictures(under: item, stopped: { counter.snapshot.cancelled }) {
                    let rel = String(file.path.dropFirst(item.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    out.append((file, target.appendingPathComponent(rel)))
                }
            } else if FilmLabCopier.pictureExtensions.contains(item.pathExtension.lowercased()) {
                out.append((item, target.appendingPathComponent(item.lastPathComponent)))
            }
        }
        return out
    }

    // MARK: projects (the owner, 2026-11-24: "在[主页]来创建项目，然后可以把图拖进项目里")

    /// 新建项目's 创建: copied into `<photo folder>/<name>` and opened as the project; or, leaving them where they are,
    /// the one folder dropped opened as it is. Loose files are always copied: a project is a folder, and they have none.
    func createProject(named name: String, items: [URL], inPlace: Bool, directories: Set<URL>, grants: [URL], temporary: [URL],
                       store: any MacLibraryData, router: AppRouter) {
        guard run?.finished != false, !items.isEmpty else {
            FilmLabPickedURL.release(grants)
            if !temporary.isEmpty { Task.detached { MacImportDrop.discard(temporary) } }
            return
        }
        let wanted = folder.appendingPathComponent(Self.folderName(name), isDirectory: true)
        let current = Run(name: name)
        if !inPlace { run = current }
        Task {
            defer {
                FilmLabPickedURL.release(grants)
                if !temporary.isEmpty { Task.detached { MacImportDrop.discard(temporary) } }
            }
            if inPlace, let only = items.first {
                await open(only, name: name, keepInPlace: true, store: store, router: router, done: {})
            } else {
                await copyItems(items, into: wanted, run: current, freeName: true, directories: directories) { target, count, partial, receipts in
                    await self.open(target, name: name, imported: count, partial: partial, copies: receipts, store: store, router: router, done: {})
                }
            }
        }
    }

    /// Whether a project takes photos dropped on it: a folder (copied into it), or a SpektraLab catalog or session
    /// (imported as it imports, `MacLibraryData.importFiles`). A Capture One catalog is read-only; one offline is away.
    static func takesPhotos(_ source: MacSource) -> Bool {
        guard source.url != nil, source.status != .offline else { return false }
        return source.kind == .folder || source.kind == .catalog || source.kind == .session
    }

    /// Photos dropped on a project's card, or on 图库's grid: into that project, which is then looked at again.
    func add(_ items: [URL], copies: Bool = false, to source: MacSource, store: any MacLibraryData) {
        guard run?.finished != false, Self.takesPhotos(source), let url = source.url else { return }
        let current = Run(name: source.name)
        run = current
        Task {
            defer { if copies { Task.detached { MacImportDrop.discard(items) } } }
            if source.kind == .folder {
                await copyItems(items, into: url, run: current) { folder, _, _, receipts in
                    if !receipts.isEmpty { self.recordProject(source.id, folder: folder, copies: receipts) }
                    FilmLabJPEGNotice.shared.imported(receipts.keys.count(where: FilmLabJPEG.isOne))
                    ProjectCovers.shared.forget(source)
                    await store.synchronize(source.id)
                }
                return
            }
            let counter = current.counter
            let (files, access) = await Task.detached(priority: .userInitiated) {
                let access = items.filter { $0.startAccessingSecurityScopedResource() }
                return (Self.jobs(items, into: url, counter: counter).map(\.0), access)
            }.value
            defer { FilmLabPickedURL.release(access) }
            counter.setTotal(files.count)
            let copy = source.defaultImport == .copy || copies
            var album: String?
            var added = 0, existing = 0
            do {
                for file in files {
                    if counter.snapshot.cancelled { break }
                    let header = await Task.detached(priority: .userInitiated) { MacHeaders.read(file) }.value
                    if counter.snapshot.cancelled { break }
                    let r = try await store.importChunk([MacImportFile(url: file, header: header)], into: source.id,
                                                        copyIntoLibrary: copy, album: album)
                    album = album ?? r.album
                    added += r.added
                    if r.added > 0 { FilmLabJPEGNotice.shared.imported(FilmLabJPEG.count([file])) }
                    existing += r.existing
                    counter.advance(r.added, skipped: r.existing)
                    if let reason = r.failed.values.first { current.problem = reason; break }
                }
            } catch { current.problem = error.localizedDescription }
            current.copied = added
            current.skipped = existing
            if store.selectedSourceID == source.id { await store.showImport(in: source.id, album: album) }
            ProjectCovers.shared.forget(source)
            if counter.snapshot.cancelled { current.problem = L("The import was stopped. What was copied is kept.") }
            current.finished = true
            if current.problem == nil {
                try? await Task.sleep(for: .seconds(2.5))
                if run === current { run = nil }
            }
        }
    }

    /// A project's name as a folder's: no slash or colon, not empty.
    nonisolated static func folderName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? L("Untitled Project") : cleaned
    }

    /// `wanted`, or "wanted 2", "wanted 3"… where a folder of that name already holds something else.
    nonisolated static func freeFolder(_ wanted: URL) -> URL {
        let fm = FileManager.default
        var url = wanted, n = 2
        while let inside = try? fm.contentsOfDirectory(atPath: url.path), !inside.filter({ !$0.hasPrefix(".") }).isEmpty {
            url = wanted.deletingLastPathComponent().appendingPathComponent("\(wanted.lastPathComponent) \(n)", isDirectory: true)
            n += 1
        }
        return url
    }

    func dismiss() { if run?.finished == true { run = nil } }
}

// MARK: - the choice

/// Copy to my photo folder, or leave them where they are: two cards, and the folder under the first.
struct StorageChoice: View {
    var compact = false
    private var imports: FilmLabImport { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(10)) {
            option(.copy, symbol: "externaldrive.badge.checkmark", title: L("Copy to my photo folder (recommended)"),
                   text: L("The photos are copied from the card onto this Mac. When it is done you can take the card out, and the photos are still here."))
            if imports.mode == .copy {
                Button { Task { await imports.chooseFolder() } } label: {
                    HStack(spacing: MacMetric.pt(8)) {
                        Image(systemName: "folder.fill").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("Photo folder")).font(MacMetric.font(11)).foregroundStyle(Theme.dim)
                            Text(imports.folderShown).font(MacMetric.font(12.5, .semibold)).foregroundStyle(Theme.text)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: MacMetric.pt(8))
                        Text(L("Change…")).font(MacMetric.font(12, .semibold)).foregroundStyle(Theme.accent)
                    }
                    .padding(.horizontal, MacMetric.pt(12)).padding(.vertical, MacMetric.pt(8))
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, MacMetric.pt(compact ? 0 : 28))
                .transition(.opacity.combined(with: .move(edge: .top)))
                .accessibilityIdentifier("filmlab.storage.folder")
            }
            option(.inPlace, symbol: "sdcard", title: L("Leave them where they are"),
                   text: L("Nothing is copied: FilmLab works from the folder you choose. The card has to stay in while you work."))
        }
        .animation(.spring(duration: 0.3), value: imports.mode)
    }

    private func option(_ mode: FilmLabImport.Mode, symbol: String, title: String, text: String) -> some View {
        let chosen = imports.mode == mode
        return Button { imports.mode = mode } label: {
            HStack(alignment: .top, spacing: MacMetric.pt(12)) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(MacMetric.font(17)).foregroundStyle(chosen ? Theme.accent : Theme.dim)
                VStack(alignment: .leading, spacing: MacMetric.pt(3)) {
                    HStack(spacing: MacMetric.pt(6)) {
                        Image(systemName: symbol).font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.secondaryText)
                        Text(title).font(MacMetric.font(14, .semibold)).foregroundStyle(Theme.text)
                    }
                    Text(text).font(MacMetric.font(12.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(MacMetric.pt(compact ? 12 : 14))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(chosen ? Theme.accent : Theme.wall, lineWidth: chosen ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The import's card over the window: what is being copied, how far, and Stop; then "you can take the card out".
struct ImportProgressCard: View {
    let run: FilmLabImport.Run
    var dimBackground = true
    var cardWidth = MacMetric.pt(400)
    private var imports: FilmLabImport { .shared }

    var body: some View {
        ZStack {
            if dimBackground { Color.black.opacity(0.35).ignoresSafeArea() }
            VStack(alignment: .leading, spacing: MacMetric.pt(12)) {
                HStack(spacing: MacMetric.pt(10)) {
                    Image(systemName: run.finished ? (run.problem == nil ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                                   : "arrow.down.doc.fill")
                        .font(MacMetric.font(22)).foregroundStyle(run.problem == nil ? Theme.accent : Theme.danger)
                        .contentTransition(.symbolEffect(.replace))
                    Text(title).font(MacMetric.font(16, .bold)).foregroundStyle(Theme.text)
                }
                if !run.finished {
                    FilmLabImportProgressView(progress: run.counter, showsEstimate: true)
                }
                Text(detail).font(MacMetric.font(12.5)).foregroundStyle(run.problem == nil ? Theme.secondaryText : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    if run.finished {
                        CapsuleButton(title: L("OK"), primary: true, height: 32, width: 90) { imports.dismiss() }
                    }
                }
            }
            .padding(MacMetric.pt(22))
            .frame(width: cardWidth)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.wall, lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 8)
            .modifier(FilmLabImportMotion())
        }
        .accessibilityIdentifier("filmlab.import.progress")
    }

    private var title: String {
        if !run.finished { return L("Copying “\(run.name)”…") }
        return run.problem == nil ? L("Import finished") : L("Import stopped")
    }

    private var detail: String {
        if let problem = run.problem { return L(shown: problem) }
        if !run.finished { return L("Copying to \(imports.folderShown). Keep the card in until this is done.") }
        if run.skipped > 0 { return L("\(run.copied) copied, \(run.skipped) were already there. You can take the card out now.") }
        return L("\(run.copied) photos copied. You can take the card out now.")
    }
}
