import Foundation

struct FilmLabReconnectSnapshot {
    struct Photo {
        let item: FilmLabReconnectMatch.Photo
        let variants: [String]
        let wasHidden: Bool
        /// In variant order. A pre-variant catalog has one slot for its path-only primary.
        let frames: [UUID?]
    }
    let photos: [Photo]
    var requested: [Photo] { photos.filter { !$0.wasHidden } }
    let root: String
    let location: String
    let watch: String?
    let syncEmptyCatalog: Bool
}

extension CatalogSourcesStore {
    func reconnectSnapshot(source: MacSource, root: String, handle h: String) async throws -> FilmLabReconnectSnapshot {
        let locations = try await client.locations(h)
        let tracked = sourceStatus.roots[source.id]?.first { $0.path == root }
        let aliases = Set([FilmLabSourcePath.key(root), tracked?.resolved].compactMap { $0 })
        guard let location = locations.first(where: { $0.path.map { aliases.contains(FilmLabSourcePath.key($0)) } == true }),
              let helperRoot = location.path else {
            throw MacLibraryError.unreadable(root)
        }
        let watches = try await client.watchedFolders(h)
        let key = FilmLabSourcePath.key(helperRoot)
        let watch = watches.first { aliases.contains(FilmLabSourcePath.key($0.path)) }
        var q = LibraryQuery()
        q.checkFiles = false
        q.includeTrashed = true
        q.full = true
        q.includeRemoved = true
        let rows = try await reconnectImages(h, q)
        refreshFrameIndex()
        let photos = rows.filter { FilmLabSourcePath.contains(FilmLabSourcePath.key($0.path), in: key) }
            .map { reconnectPhoto($0, at: $0.path, wasHidden: $0.originState == "removed" && FilmLabReconnectKept.shared.bySource[source.id]?[$0.uuid] == nil) }
        return .init(photos: photos, root: helperRoot, location: location.uuid, watch: watch?.folder,
                     syncEmptyCatalog: watches.isEmpty && source.kind == .catalog)
    }

    func reconnectPhoto(_ row: LibraryImage, at path: String, wasHidden: Bool = false) -> FilmLabReconnectSnapshot.Photo {
        let variants = row.variants.map(\.uuid)
        let frames = (variants.isEmpty ? [nil] : variants.map(Optional.some)).enumerated().map {
            frameID(path: path, variant: $0.element, primary: $0.offset == 0)
        }
        return .init(item: .init(id: row.uuid, path: path, size: row.fileSize, exact: row.originState == "removed"), variants: variants, wasHidden: wasHidden, frames: frames)
    }

    /// Re-read by image UUID, including the helper's soft removals, before moving a single frame.
    func verifiedRows(_ snapshot: FilmLabReconnectSnapshot, handle: String) async throws -> [String: LibraryImage] {
        var rows: [String: LibraryImage] = [:]
        for start in stride(from: 0, to: snapshot.photos.count, by: 500) {
            let slice = snapshot.photos[start..<min(start + 500, snapshot.photos.count)]
            var q = LibraryQuery()
            q.includeRemoved = true
            q.includeTrashed = true
            q.full = true
            q.images = slice.map(\.item.id)
            for row in try await reconnectImages(handle, q) { rows[row.uuid] = row }
            for photo in slice where rows[photo.item.id]?.variants.map(\.uuid) != photo.variants {
                throw MacLibraryError.notSupported(L("The photo IDs changed. Check the catalog and try again."))
            }
        }
        return rows
    }

    func reconnectConflicts(_ photos: [FilmLabReconnectSnapshot.Photo], paths: [String: String]) async throws -> Set<String> {
        guard let model else { throw MacLibraryError.noSource }
        refreshFrameIndex()
        var conflicts = Set<String>()
        for photo in photos {
            guard let path = paths[photo.item.id] else { continue }
            for (n, id) in photo.frames.enumerated() {
                let variant = photo.variants.indices.contains(n) ? photo.variants[n] : nil
                guard let incumbent = frameID(path: path, variant: variant, primary: n == 0),
                      incumbent != id, let frame = model.library.frame(incumbent) else { continue }
                // Import assigns a new seed, stocks, camera crop and RAW decode even to an untouched frame.
                let edited = try await model.history.ask("reconnect collision") {
                    guard let list = try await $0.listing(incumbent) else { return false }
                    return list.baseIsEarlier || !list.steps.isEmpty
                }
                if edited { conflicts.insert(photo.item.id); break }
                if frame.edit != .default {
                    let url = URL(fileURLWithPath: path, isDirectory: false)
                    let probe = await Task.detached(priority: .utility) { ImportService.probe(url, measuresDark: true) }.value
                    var baseline = probe.map { ImportService(model: model).proxyFrame($0).edit }
                    baseline?.frameSeed = frame.edit.frameSeed
                    // Untouched is either baseline: with the dark lift a frame made now starts with (`RawDarkness`), or
                    // without it, as every frame made before it (and every frame that is not very dark) was made.
                    var unlifted = baseline
                    unlifted?.params.exposureCompensationEV = 0
                    if baseline != frame.edit, unlifted != frame.edit { conflicts.insert(photo.item.id); break }
                }
            }
        }
        return conflicts
    }

    func reconnectFrames(_ photos: [FilmLabReconnectSnapshot.Photo], rows: [String: LibraryImage], conflicts: Set<String>) async throws {
        guard let library = model?.library else { throw MacLibraryError.noSource }
        var paths: [UUID: URL] = [:], replacements: [String: URL] = [:], preferred = Set<UUID>()
        var explicitPrimary: [UUID: String] = [:]
        for photo in photos where !conflicts.contains(photo.item.id) {
            guard let row = rows[photo.item.id] else { continue }
            replacements[FilmLabSourcePath.key(photo.item.path)] = row.url
            for (n, id) in photo.frames.enumerated() {
                guard let id else { continue }
                let variant = photo.variants.indices.contains(n) ? photo.variants[n] : nil
                if let other = frameID(path: row.path, variant: variant, primary: n == 0), other != id {
                    preferred.insert(id)
                    if n == 0, let variant, library.frame(other)?.variant == variant { explicitPrimary[id] = variant }
                }
                paths[id] = row.url
            }
        }
        var recipes: [UUID] = []
        library.batch {
            for f in library.frames {
                let original = f.originalPicture?.fileURL.flatMap { replacements[FilmLabSourcePath.key($0.path)] }
                var pair = f.pair
                var rewrite = false
                if var value = pair {
                    for side in HalfFramePair.Side.allCases {
                        guard var hole = value[side], let url = hole.frame.flatMap({ paths[$0] }) ?? replacements[FilmLabSourcePath.key(hole.path)] else { continue }
                        hole.path = url.path
                        value[side] = hole
                        rewrite = true
                    }
                    pair = value
                }
                if rewrite || f.double?.frameIDs.contains(where: { paths[$0] != nil }) == true { recipes.append(f.id) }
                guard original != nil || paths[f.id] != nil || pair != f.pair else { continue }
                library.update(f.id) { frame in
                    if let url = paths[f.id] {
                        frame.picture = .file(url)
                        if let primary = explicitPrimary[f.id] { frame.variant = primary }
                        if case .linkedFolder(let disk, _) = frame.source {
                            frame.source = .linkedFolder(disk: disk, path: url.deletingLastPathComponent().lastPathComponent)
                        }
                    }
                    if let original { frame.originalPicture = .file(original) }
                    frame.pair = pair
                }
            }
            library.preferReconnectFrames(preferred)
        }
        try await library.checkpoint()
        for id in recipes {
            guard let frame = library.frame(id) else { continue }
            if let pair = frame.pair { try Self.writeRecipe(frame, pair: pair, library: library) }
            if let double = frame.double { try Self.writeRecipe(frame, double: double, library: library) }
        }
        refreshReconnectIndex()
        for photo in photos where !conflicts.contains(photo.item.id) {
            guard let row = rows[photo.item.id] else { continue }
            for (n, id) in photo.frames.enumerated() where id != nil {
                let variant = photo.variants.indices.contains(n) ? photo.variants[n] : nil
                guard frameID(path: row.path, variant: variant, primary: n == 0) == id else {
                    throw MacLibraryError.notSupported(L("The photo IDs changed. Check the catalog and try again."))
                }
            }
        }
    }
}
