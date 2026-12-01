import Foundation
import Observation

/// Missing photos under a successfully moved location. The helper still owns their metadata.
@MainActor @Observable
final class FilmLabReconnectKept {
    static let shared = FilmLabReconnectKept()
    private(set) var bySource: [UUID: [String: String]] = [:]
    private var missingPaths = Set<String>()
    func contains(_ url: URL) -> Bool { !missingPaths.isEmpty && missingPaths.contains(FilmLabSourcePath.key(url.path)) }
    nonisolated private static func file(_ id: UUID) -> URL {
        CatalogSourcesStore.root.appending(path: "MacLibrary/KeepVisible/\(id.uuidString).json")
    }

    func load(_ ids: [UUID]) async throws {
        let records = await Task.detached(priority: .utility) {
            var tables: [UUID: [String: String]] = [:]
            for id in ids {
                do { tables[id] = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: Self.file(id))) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { continue }
                catch { Log.warn(.library, "could not read kept photos", ["error": error.localizedDescription]) }
            }
            return tables
        }.value
        bySource = records
        rebuild()
    }

    func set(_ values: [String: String], source: UUID) async throws {
        guard values != (bySource[source] ?? [:]) else { return }
        try await Task.detached(priority: .utility) {
            let file = Self.file(source)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(values).write(to: file, options: .atomic)
        }.value
        bySource[source] = values
        rebuild()
    }

    private func rebuild() {
        missingPaths = Set(bySource.values.flatMap { $0.values.map(FilmLabSourcePath.key) })
    }
}

extension CatalogSourcesStore {
    func reconnectImages(_ h: String, _ q: LibraryQuery) async throws -> [LibraryImage] {
        var images: [LibraryImage] = []
        repeat {
            try Task.checkCancellation()
            let page = try await client.images(h, q, offset: images.count, limit: 1000)
            images += page.images
            if page.images.isEmpty || images.count >= page.total { break }
        } while true
        return images
    }

    /// Apply visibility before pagination so counts, filters and the last page agree.
    func visibleQuery(_ query: LibraryQuery, source: UUID, handle: String) async throws -> LibraryQuery {
        guard let kept = FilmLabReconnectKept.shared.bySource[source], !kept.isEmpty else { return query }
        var lookup = query
        lookup.full = false
        lookup.checkFiles = false
        let normal = try await reconnectImages(handle, lookup)
        var ids = Set(normal.map(\.uuid))
        if let scope = query.images { ids.formUnion(Set(scope).intersection(kept.keys)) }
        else { ids.formUnion(kept.keys) }
        var inclusive = query
        inclusive.images = ids.sorted()
        inclusive.includeRemoved = true
        return inclusive
    }

    func refreshKept(_ source: MacSource) async {
        guard FilmLabReconnectKept.shared.bySource[source.id]?.isEmpty == false,
              FilmLabReconnect.shared.beginSync(source.id) else { return }
        defer { FilmLabReconnect.shared.endSync(source.id) }
        do {
            if try await reconcileKept(source: source.id, handle: handle(source), checkWatch: true), selectedSourceID == source.id {
                await reload(keepingRows: true)
            }
        } catch { Log.warn(.library, "could not check kept photos", ["error": error.localizedDescription]) }
    }

    func reconcileKept(source: UUID, handle: String, checkWatch: Bool = false) async throws -> Bool {
        let keeper = FilmLabReconnectKept.shared
        guard let before = keeper.bySource[source], !before.isEmpty else { return false }
        var kept = before
        let roots = (sourceStatus.roots[source] ?? []).filter { $0.online == true }
        if checkWatch, !(await sourceStatus.check(roots, "keep-visible")) { return false }
        let online = Set(roots.flatMap { [$0.key, $0.resolved].compactMap { $0 } })
        let reachable = kept.filter { FilmLabSourcePath.matches(URL(fileURLWithPath: $0.value, isDirectory: false), roots: online) }
        guard !reachable.isEmpty else { return false }
        var q = LibraryQuery()
        q.images = Array(reachable.keys)
        q.full = true
        q.includeRemoved = true
        q.includeTrashed = true
        var rows = try await reconnectImages(handle, q)
        if checkWatch {
            let returned = rows.filter { $0.exists == true && $0.originState == "removed" }
            if !returned.isEmpty {
                let watches = try await client.watchedFolders(handle)
                for watch in watches where online.contains(FilmLabSourcePath.key(watch.path)) &&
                    returned.contains(where: { FilmLabSourcePath.contains(FilmLabSourcePath.key($0.path), in: FilmLabSourcePath.key(watch.path)) }) {
                    _ = try await client.syncFolders(handle, folder: watch.folder)
                }
                rows = try await reconnectImages(handle, q)
            }
        }
        let returned = rows.filter { $0.exists == true && $0.originState != "removed" }
        refreshFrameIndex()
        let moved = returned.compactMap { row -> FilmLabReconnectSnapshot.Photo? in
            guard let old = kept[row.uuid], FilmLabSourcePath.key(old) != FilmLabSourcePath.key(row.path) else { return nil }
            return reconnectPhoto(row, at: old)
        }
        if !moved.isEmpty {
            let current = Dictionary(uniqueKeysWithValues: returned.map { ($0.uuid, $0) })
            let conflicts = try await reconnectConflicts(moved, paths: current.mapValues(\.path))
            try await reconnectFrames(moved, rows: current, conflicts: conflicts)
        }
        for row in returned { kept.removeValue(forKey: row.uuid) }
        try await keeper.set(kept, source: source)
        if kept != before { refreshReconnectIndex(); model?.library.applySourceAvailability(sourceStatus); await model?.library.recheckLooseFiles() }
        return kept != before
    }
}
