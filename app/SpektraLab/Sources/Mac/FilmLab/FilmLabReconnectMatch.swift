import Foundation

/// No catalog or filesystem calls here. Matching uses the same evidence the helper can use on sync.
enum FilmLabReconnectMatch {
    struct Photo: Equatable, Sendable {
        let id: String
        let path: String
        let size: Int?
        /// Already marked missing by the helper: it comes back only at its own place under the folder. Anywhere else
        /// the next sync would add the file as a new photo, without its edits.
        var exact = false
    }
    struct File: Equatable, Sendable {
        let path: String
        let size: Int?
    }
    struct Result: Sendable {
        let base: String
        let found: [String: String]
        let other: Int
    }

    static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
    static func inside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
    static func relativePath(_ path: String, under root: String) -> String {
        func components(_ path: String) -> [String] {
            var parts = (path as NSString).pathComponents
            if parts.count > 2, parts[1] == "private", ["tmp", "var", "etc"].contains(parts[2]) { parts.remove(at: 1) }
            return parts
        }
        return components(path).dropFirst(components(root).count).joined(separator: "/")
    }
    private static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    private static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    static func match(photos: [Photo], old: String, chosen: String, files: [File], watched: Bool = true) throws -> Result {
        let byName = Dictionary(grouping: files) { key(name($0.path)) }
        var choices: [String: [File]] = [:], votes: [String: Int] = [:], relative: [String: String] = [:]
        let wrapper = (chosen as NSString).appendingPathComponent(name(old))
        for photo in photos {
            try Task.checkCancellation()
            let relativePath = relativePath(photo.path, under: old)
            let suffix = relativePath.split(separator: "/")
            let rel = key(relativePath)
            relative[photo.id] = rel
            let hits = (byName[key(name(photo.path))] ?? []).filter { photo.size == nil || photo.size == $0.size }
            choices[photo.id] = hits
            for file in hits where key(file.path).hasSuffix("/" + rel) {
                var base = file.path
                for _ in suffix { base = parent(base) }
                if inside(base, chosen) { votes[base, default: 0] += 1 }
            }
        }
        func rank(_ base: String) -> Int { base == chosen ? 0 : base == wrapper ? 1 : 2 }
        let best = votes.keys.sorted {
            if votes[$0] != votes[$1] { return votes[$0]! > votes[$1]! }
            return rank($0) == rank($1) ? $0 < $1 : rank($0) < rank($1)
        }.first
        var base = best ?? chosen
        let pinned = Set(photos.filter { $0.exact || $0.size == nil }.map(\.id))
        let unique = choices.filter { !pinned.contains($0.key) }.values.compactMap { $0.count == 1 ? $0[0].path : nil }
        if let first = unique.first, watched || best == nil {
            if best == nil { base = parent(first) }
            for path in unique { while !inside(path, base), base != chosen { base = parent(base) } }
        }
        var found: [String: String] = [:], moved: [String: String] = [:]
        for photo in photos {
            try Task.checkCancellation()
            let hits = (choices[photo.id] ?? []).filter { inside($0.path, base) }
            let exact = hits.filter { key($0.path) == key(base + "/" + (relative[photo.id] ?? "")) }
            if exact.count == 1 { found[photo.id] = exact[0].path }
            else if watched, !photo.exact, photo.size != nil, hits.count == 1 { moved[photo.id] = hits[0].path }
        }
        // Two source rows cannot both take one destination file.
        let reserved = Set(found.values)
        found.merge(moved.filter { !reserved.contains($0.value) }) { exact, _ in exact }
        let claims = Dictionary(grouping: found.values, by: { $0 })
        found = found.filter { claims[$0.value]?.count == 1 }
        return Result(base: base, found: found, other: watched ? files.filter { inside($0.path, base) }.count - found.count : 0)
    }

    static func scan(_ folder: URL, extensions: Set<String>, progress: @Sendable (Int) -> Void) throws -> [File] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var failure: Error?
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in failure = error; return false }) else {
            throw CocoaError(.fileReadUnknown)
        }
        var files: [File] = []
        for case let file as URL in walk {
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { walk.skipDescendants(); continue }
            guard values.isRegularFile == true, extensions.contains(file.pathExtension.lowercased()) else { continue }
            files.append(File(path: file.path, size: values.fileSize))
            if files.count.isMultiple(of: 128) { progress(files.count) }
        }
        if let failure { throw failure }
        return files
    }
}
