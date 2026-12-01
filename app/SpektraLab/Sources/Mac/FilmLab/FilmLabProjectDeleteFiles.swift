import Foundation
import ImageIO
import UniformTypeIdentifiers

struct FilmLabProjectDeleteFiles: Equatable {
    typealias Manifest = FilmLabProjectDeleteManifest
    struct Item: Equatable {
        let url: URL
        let identity: String

        func verify() throws {
            guard Manifest.resolved(url).path == url.path, try Manifest.identity(url) == identity else {
                throw CocoaError(.fileReadUnknown)
            }
        }
    }
    var photos: [Item] = [], sidecars: [Item] = [], folders: [Item] = []
    var root: URL?
    var count: Int { photos.count + sidecars.count }

    /// Case folding can veto a move. Only the actual resolved directory can grant one.
    private static func key(_ path: String) -> String {
        Manifest.resolved(URL(fileURLWithPath: path)).path
            .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
    }

    @MainActor static func review(_ project: MacSource, store: CatalogSourcesStore) async -> Self {
        guard project.kind == .folder, let folder = project.url,
              project.status == .ready || project.status == .unknown else { return Self() }
        let managed = FilmLabImport.shared.folder, sources = store.sources
        do {
            let record = try await Task.detached {
                guard try eligible(folder, managed: managed) else { throw CocoaError(.fileReadUnknown) }
                return try Manifest.read(project.id, support: CatalogSourcesStore.root)
            }.value
            // No record of what FilmLab copied (every older project), or an in-place one: keep the files.
            guard let record, record.copies != nil else { return Self() }
            var roots: [String] = [], shared: Set<String> = []
            if let library = store.model?.library {
                for linked in library.linkedFolders where linked.bookmark != nil {
                    guard let path = library.url(of: linked.id)?.path else { return Self() }
                    roots.append(path)
                }
            }
            for source in sources where source.id != project.id {
                guard let path = source.path, source.isHelperBacked else { return Self() }
                roots += [path, source.libraryPath, source.copiedFrom?.path].compactMap { $0 }
                // A newly rebuilt mirror cannot establish which files the missing catalog referenced.
                if source.kind == .folder || source.kind == .captureOneSession {
                    guard let mirror = source.libraryPath, FileManager.default.fileExists(atPath: mirror) else { return Self() }
                }
                let handle = try await store.handle(source), client = store.client
                if source.kind == .captureOneCatalog {
                    guard await store.sourceStatus.maySync(source),
                          try await client.sync(handle, source: source.url).warnings?.isEmpty != false else { return Self() }
                } else { roots += try await client.watchedFolders(handle).map(\.path) }
                shared.formUnion(try await indexedPaths(client, handle))
            }
            return try await Task.detached { [roots, shared] in
                try plan(folder, managed: managed, record: record, roots: roots, shared: shared)
            }.value
        } catch { return Self() }
    }

    private static func indexedPaths(_ client: LibraryClient, _ handle: String) async throws -> Set<String> {
        var query = LibraryQuery(), paths = Set<String>(), offset = 0, total: Int?
        query.includeTrashed = true
        query.checkFiles = false
        query.sort = .added
        while true {
            let page = try await client.images(handle, query, offset: offset, limit: 5000)
            guard page.offset == offset, total == nil || page.total == total, page.images.allSatisfy({ $0.path.hasPrefix("/") }),
                  !page.images.isEmpty || offset == page.total else { throw CocoaError(.fileReadUnknown) }
            paths.formUnion(page.images.map(\.path))
            total = page.total
            offset += page.images.count
            if offset >= page.total { return paths }
        }
    }

    private static func eligible(_ folder: URL, managed: URL) throws -> Bool {
        var dir = Manifest.resolved(folder)
        let base = Manifest.resolved(managed)
        guard dir.pathComponents.count > base.pathComponents.count, dir.pathComponents.starts(with: base.pathComponents),
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return false }
        while dir.pathComponents.count > base.pathComponents.count {
            let flags = try dir.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isHiddenKey])
            guard flags.isDirectory == true, flags.isPackage != true, flags.isHidden != true else { return false }
            dir.deleteLastPathComponent()
        }
        return true
    }

    private static func isPhoto(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source) else { return false }
        switch type as String {
        case "public.jpeg", "public.png", "public.tiff", "public.heic", "public.heif", "com.adobe.raw-image": return true
        default: return UTType(type as String)?.conforms(to: .image) == true
        }
    }

    static func plan(_ folder: URL, managed: URL, record: Manifest, roots: [String], shared: Set<String>) throws -> Self {
        guard try eligible(folder, managed: managed) else { return Self() }
        let root = Manifest.resolved(folder), fm = FileManager.default
        let identity = try Manifest.identity(root), protected = Set(shared.map(key)), prefix = key(root.path)
        guard let copies = record.copies, record.folder == root.path, record.directoryID == identity else { return Self() }
        for other in roots.map(key) {
            if other == prefix || other.hasPrefix(prefix + "/") || prefix.hasPrefix(other == "/" ? "/" : other + "/") {
                return Self()
            }
        }
        var plan = Self()
        func walk(_ dir: URL) throws -> Bool {
            let before = plan.photos.count
            var empty = true, owners: [String: Set<URL>] = [:], selected = Set<URL>()
            var companions: [(String, Item)] = []
            let children = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            for url in children.sorted(by: { $0.path < $1.path }) {
                let name = url.lastPathComponent.lowercased(), ext = url.pathExtension.lowercased()
                let meta = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey, .isSymbolicLinkKey, .isPackageKey])
                if url.lastPathComponent == ".DS_Store", meta.isRegularFile == true, meta.isSymbolicLink != true, !protected.contains(key(url.path)) { continue }
                let photo = FilmLabCopier.pictureExtensions.contains(ext)
                if !name.hasSuffix(".spektra.json"), !MacImportScan.sidecarExtensions.contains(ext) {
                    owners[name, default: []].insert(url)
                    owners[url.deletingPathExtension().lastPathComponent.lowercased(), default: []].insert(url)
                }
                guard meta.isHidden != true, meta.isSymbolicLink != true, meta.isPackage != true,
                      !protected.contains(key(url.path)) else { empty = false; continue }
                if meta.isDirectory == true {
                    if name == "captureone" { empty = false }
                    else if try !walk(url) { empty = false }
                    continue
                }
                guard meta.isRegularFile == true else { empty = false; continue }
                let item = try Item(url: url, identity: Manifest.identity(url))
                if photo {
                    let relative = url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                    guard copies[relative] == item.identity, isPhoto(url) else { empty = false; continue }
                    selected.insert(url)
                    plan.photos.append(item)
                } else if name.hasSuffix(".spektra.json") { companions.append((String(name.dropLast(".spektra.json".count)), item)) }
                else if MacImportScan.sidecarExtensions.contains(ext) { companions.append((url.deletingPathExtension().lastPathComponent.lowercased(), item)) }
                else { empty = false }
            }
            for (stem, item) in companions {
                if let matches = owners[stem], matches.count == 1, let owner = matches.first, selected.contains(owner) { plan.sidecars.append(item) }
                else { empty = false }
            }
            guard empty, dir == root || before < plan.photos.count else { return false }
            plan.folders.append(try Item(url: dir, identity: Manifest.identity(dir)))
            return true
        }
        _ = try walk(root)
        if plan.count > 0 || !plan.folders.isEmpty { plan.root = root }
        return plan
    }

    struct Failure: Error { let moved: Int; let cause: Error }

    func trash() throws -> Int {
        let fm = FileManager.default
        var moved = 0
        do {
            for item in sidecars + photos {
                try item.verify()
                try fm.trashItem(at: item.url, resultingItemURL: nil)
                moved += 1
            }
            for item in folders {
                try item.verify()
                let left = try fm.contentsOfDirectory(at: item.url, includingPropertiesForKeys: nil)
                guard try left.allSatisfy({ url in
                    let flags = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    return url.lastPathComponent == ".DS_Store" && flags.isRegularFile == true && flags.isSymbolicLink != true
                }) else { continue }
                try fm.trashItem(at: item.url, resultingItemURL: nil)
            }
            return moved
        } catch { throw Failure(moved: moved, cause: error) }
    }
}
