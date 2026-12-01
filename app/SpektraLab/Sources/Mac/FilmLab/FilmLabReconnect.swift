import SwiftUI

@MainActor @Observable
final class FilmLabReconnect {
    static let shared = FilmLabReconnect()
    /// The arguments that choose a folder and connect act only in a check copy.
    nonisolated static let isCheckCopy = Bundle.main.bundleIdentifier?.contains(".check.") == true
    var showing = false
    private(set) var source: MacSource.ID?

    @MainActor @Observable
    final class Entry: Identifiable {
        let source: MacSource
        let root: FilmLabSourceStatus.Root
        /// The folder is there; some of its photos were not found when it was reconnected.
        let partial: Bool
        nonisolated var id: String { source.id.uuidString + (partial ? "?" : "/") + root.path }
        var snapshot: FilmLabReconnectSnapshot?
        var match: FilmLabReconnectMatch.Result?
        var conflicts = 0
        var folder: URL?
        var progress: Int?
        var error: String?
        var working = false
        var relinked = false
        var connected = false
        @ObservationIgnored var task: Task<Void, Never>?
        init(_ source: MacSource, _ root: FilmLabSourceStatus.Root, partial: Bool = false) {
            self.source = source; self.root = root; self.partial = partial
        }
        /// Photos connected now that the chosen folder does not hold.
        var disconnecting: Int? {
            guard partial, let snapshot, let match else { return nil }
            let kept = FilmLabReconnectKept.shared.bySource[source.id] ?? [:]
            return snapshot.requested.filter { kept[$0.item.id] == nil && match.found[$0.item.id] == nil }.count
        }
        var keptCount: Int { FilmLabSourceStatus.shared.missingCount(source.id) }
    }
    private(set) var entries: [Entry] = []
    @ObservationIgnored var dumpGeneration = 0
    @ObservationIgnored private var syncing = Set<UUID>()
    @ObservationIgnored private var committing = Set<UUID>()
    func beginSync(_ id: UUID) -> Bool {
        guard !committing.contains(id), !entries.contains(where: { $0.source.id == id && $0.relinked }) else { return false }
        return syncing.insert(id).inserted
    }
    func endSync(_ id: UUID) { syncing.remove(id) }

    func refreshEntries() {
        let status = FilmLabSourceStatus.shared
        let offline = status.allOffline
        for project in status.store?.sources ?? [] {
            for root in offline[project.id] ?? [] where !entries.contains(where: { $0.source.id == project.id && $0.root.path == root.path }) {
                entries.append(Entry(project, root))
            }
        }
        for project in status.store?.sources ?? [] where status.missingCount(project.id) > 0 && offline[project.id] == nil {
            if let root = status.roots[project.id]?.first, !entries.contains(where: { $0.source.id == project.id }) {
                entries.append(Entry(project, root, partial: true))
            }
        }
        for row in entries where !row.connected && !row.working && !row.relinked {
            if row.partial {
                if row.keptCount == 0 { finish(row) }
                else if offline[row.source.id] != nil { cancel(row); entries.removeAll { $0.id == row.id } }
            } else if offline[row.source.id]?.contains(where: { $0.path == row.root.path }) != true { finish(row) }
        }
        entries.sort {
            if ($0.source.id == source) != ($1.source.id == source) { return $0.source.id == source }
            return ($0.source.name, $0.root.path, $0.id) < ($1.source.name, $1.root.path, $1.id)
        }
    }

    func cancel(_ row: Entry) {
        guard !row.working, !row.relinked else { return }
        row.task?.cancel(); row.task = nil
        row.progress = nil; row.match = nil; row.snapshot = nil; row.folder = nil; row.error = nil
    }

    func find(_ row: Entry) async {
        guard !row.working, !row.relinked else { return }
        cancel(row)
        row.working = true
        if row.partial {
            if let store = FilmLabSourceStatus.shared.store { await store.synchronize(row.source.id); await store.refreshKept(row.source) }
            row.working = false
            if row.keptCount == 0 { finish(row) } else { row.error = L("\(row.keptCount) still missing. Put them back in this folder, then Find Again.") }
            return
        }
        let ok = await FilmLabSourceStatus.shared.check([row.root], "find")
        row.working = false
        if ok { finish(row) } else { row.error = L("Still cannot find “\(row.root.reason)”") }
    }

    private func finish(_ row: Entry) {
        guard !row.connected else { return }
        row.task?.cancel()
        row.connected = true
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            entries.removeAll { $0.id == row.id }
            if showing { refreshEntries() }
        }
    }

    func choose(_ folder: URL, for row: Entry) {
        guard let store = FilmLabSourceStatus.shared.store, !row.working, !row.relinked else { return }
        cancel(row)
        row.folder = folder
        row.progress = 0
        row.task = Task {
            let access = folder.startAccessingSecurityScopedResource()
            defer { if access { folder.stopAccessingSecurityScopedResource() } }
            do {
                let h = try await store.handle(row.source)
                let before = try await store.reconnectSnapshot(source: row.source, root: row.root.path, handle: h)
                let old = before.root, extensions = FilmLabCopier.pictureExtensions
                let scan = Task.detached(priority: .utility) {
                    let files = try FilmLabReconnectMatch.scan(folder, extensions: extensions) { count in
                        Task { @MainActor in if row.progress != nil { row.progress = count } }
                    }
                    return try FilmLabReconnectMatch.match(photos: before.requested.map(\.item), old: old, chosen: folder.path,
                                                           files: files, watched: before.watch != nil)
                }
                let match = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
                let conflicts = try await store.reconnectConflicts(before.photos, paths: match.found)
                try Task.checkCancellation()
                row.snapshot = before; row.match = match; row.conflicts = conflicts.count; row.progress = nil
                if Self.isCheckCopy, !match.found.isEmpty, let value = FilmLabCheckArgs.value("--filmlab-reconnect-go"), let delay = Double(value) {
                    try await Task.sleep(for: .seconds(max(0, delay)))
                    if showing { await connect(row) }
                }
            } catch {
                if !Task.isCancelled { row.error = error.localizedDescription; row.progress = nil }
            }
        }
    }

    func present(source: MacSource.ID?) {
        self.source = source
        refreshEntries()
        showing = true
    }

    func connect(_ row: Entry) async {
        guard let store = FilmLabSourceStatus.shared.store, let plan = row.match, !plan.found.isEmpty,
              var before = row.snapshot, !row.working, committing.insert(row.source.id).inserted else { return }
        row.working = true; row.error = nil
        let scoped = row.folder?.startAccessingSecurityScopedResource() == true
        defer {
            if scoped { row.folder?.stopAccessingSecurityScopedResource() }
            committing.remove(row.source.id); row.working = false
        }
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while syncing.contains(row.source.id) {
                guard ContinuousClock.now < deadline else { throw MacLibraryError.notSupported(L("The library is busy. Try again in a moment.")) }
                try await Task.sleep(for: .milliseconds(40))
            }
            guard let current = store.sources.first(where: { $0.id == row.source.id }) else { throw MacLibraryError.noSource }
            let h = try await store.handle(current)
            if !row.relinked {
                let fresh = try await store.reconnectSnapshot(source: row.source, root: row.root.path, handle: h)
                let original = Dictionary(uniqueKeysWithValues: before.photos.map { ($0.item.id, $0) })
                guard fresh.location == before.location, fresh.watch == before.watch, fresh.photos.count == original.count,
                      fresh.photos.allSatisfy({ photo in
                          guard let saved = original[photo.item.id] else { return false }
                          return saved.variants == photo.variants && saved.item == photo.item && saved.wasHidden == photo.wasHidden
                      }) else {
                    throw MacLibraryError.notSupported(L("The catalog changed. Choose the folder again."))
                }
                before = fresh; row.snapshot = fresh
                do { try await store.client.relink(h, location: before.location, to: URL(fileURLWithPath: plan.base, isDirectory: true)) }
                catch {
                    Log.warn(.library, "location.relink failed", ["source": row.source.id.uuidString, "error": error.localizedDescription])
                    throw MacLibraryError.notSupported(L("Could not connect to this folder."))
                }
                row.relinked = true
            }
            let id = row.source.id, keeper = FilmLabReconnectKept.shared
            var kept = keeper.bySource[id] ?? [:]
            for photo in before.requested where plan.found[photo.item.id] == nil {
                let suffix = FilmLabReconnectMatch.relativePath(photo.item.path, under: before.root)
                kept[photo.item.id] = (plan.base as NSString).appendingPathComponent(suffix)
            }
            try await keeper.set(kept, source: id)
            try store.reconnectFolder(id, path: plan.base)
            if before.watch != nil || before.syncEmptyCatalog {
                let sync = try await store.client.syncFolders(h, folder: before.watch)
                if sync.folders.contains(where: { $0.offline == true }) { throw MacLibraryError.offline(plan.base) }
            }
            let rows = try await store.verifiedRows(before, handle: h)
            for photo in before.requested {
                guard let result = rows[photo.item.id] else { continue }
                kept[result.uuid] = result.exists == true && result.originState != "removed" ? nil : result.path
            }
            try await keeper.set(kept, source: id)
            let conflicts = try await store.reconnectConflicts(before.photos, paths: rows.mapValues(\.path))
            try await store.reconnectFrames(before.photos, rows: rows, conflicts: conflicts)
            await FilmLabSourceThumbs.shared.reconnect(before.photos.compactMap { photo in
                rows[photo.item.id].map { (URL(fileURLWithPath: photo.item.path, isDirectory: false), $0.url) }
            })
            guard let project = store.sources.first(where: { $0.id == id }) else { throw MacLibraryError.noSource }
            let status = store.sourceStatus
            let locations = try await store.client.locations(h)
            let watches = try await store.client.watchedFolders(h)
            status.track(project, locations: locations, watches: Dictionary(watches.map { ($0.path, $0.imageCount) }, uniquingKeysWith: max))
            let destination = FilmLabSourceStatus.Root(path: plan.base, photoCount: rows.count)
            guard await status.check([destination], "reconnect") else { throw MacLibraryError.unreadable(plan.base) }
            store.model?.library.applySourceAvailability(status)
            await store.model?.library.recheckLooseFiles()
            FilmLabFlags.shared.attach(store)
            try await store.refreshAfterReconnect(project)
            if let root = status.roots[id]?.first(where: { $0.path == plan.base }) { store.sourceAvailabilityChanged(id, root: root) }
            status.returned(id, name: row.root.reason)
            Log.note(.library, "reconnect verified", ["source": id.uuidString, "images": "\(rows.count)",
                      "variants": "\(before.photos.reduce(0) { $0 + $1.variants.count })", "collisions": "\(conflicts.count)"])
            row.relinked = false
            finish(row)
        } catch {
            row.error = error.localizedDescription
        }
    }

    func checkLaunch() {
        FilmLabSourceStatusCheck.launch()
        if FilmLabCheckArgs.value("--filmlab-source-dump") != nil {
            Task { try? await Task.sleep(for: .seconds(3)); await dumpSelected() }
        }
        let flag = "--filmlab-source-sheet"
        guard CommandLine.arguments.contains(flag) else { return }
        let delay = FilmLabCheckArgs.value(flag).flatMap(Double.init) ?? 0
        Task {
            try? await Task.sleep(for: .seconds(max(0, delay)))
            present(source: nil)
        }
    }
}

struct FilmLabReconnectButton: View {
    var source: MacSource.ID?
    var body: some View {
        Button(L("Reconnect…")) { FilmLabReconnect.shared.present(source: source) }
            .buttonStyle(.plain).foregroundStyle(Theme.accent)
    }
}

struct FilmLabReconnectCommand: View {
    var body: some View {
        Button(L("Reconnect Photos…")) { FilmLabReconnect.shared.present(source: nil) }
    }
}

extension View {
    @MainActor func filmLabReconnectPresentation(active: Bool = true) -> some View {
        let reconnect = FilmLabReconnect.shared
        let showing = active && reconnect.showing
        return disabled(showing)
            .accessibilityHidden(showing)
            .overlay {
                if showing { FilmLabReconnectSheet().interfaceScaled(.macPoints) }
            }
    }
}


