import Darwin
import Foundation

@MainActor
enum FilmLabCheckOutput {
    static var container: String? {
        guard FilmLabCheckCopy.isOne else { return nil }
        let folder = ImportService.root
        guard let support = resolvedDirectory(folder.deletingLastPathComponent().path),
              let root = resolvedDirectory(folder.path),
              root.utf8.elementsEqual((support + "/" + folder.lastPathComponent).utf8) else { return nil }
        return root
    }

    static func create(_ path: String, extensions: [String]) -> FileHandle? {
        guard FilmLabCheckCopy.isOne else { return refuse("a check copy is required") }
        guard path.hasPrefix("/"), !path.utf8.contains(0), let split = path.lastIndex(of: "/") else {
            return refuse("an absolute output path is required")
        }
        let name = String(path[path.index(after: split)...])
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, extensions.contains(ext) else { return refuse("invalid output extension") }

        // Preserve the supplied traversal for realpath, including symlinks followed by '..'.
        let parent = split == path.startIndex ? "/" : String(path[..<split])
        guard let directory = resolvedDirectory(parent) else {
            return refuse("the output's parent directory must already exist")
        }
        guard scratchDirectory(directory) != nil else {
            return refuse("the output's parent directory is outside check scratch")
        }

        // The directory is canonical (realpath above); O_NOFOLLOW refuses a symlink put in place of the file itself.
        // (O_NOFOLLOW_ANY with O_NOFOLLOW made open fail with EINVAL here.)
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.open(directory + "/" + name, flags, 0o644)
        guard fd >= 0 else { return refuse("could not create output: \(String(cString: strerror(errno)))") }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    static func scratchDirectory(_ path: String) -> String? {
        guard FilmLabCheckCopy.isOne, path.hasPrefix("/"), let directory = resolvedDirectory(path) else { return nil }
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let scratch = ["/private/tmp", NSTemporaryDirectory(), home + "/Library/Application Support/Claude/side-session-notes"]
        let roots = scratch.compactMap(resolvedDirectory) + [container].compactMap { $0 }
        return roots.contains(where: { contains(directory, in: $0) }) ? directory : nil
    }

    static func resolvedPath(_ path: String) -> String? {
        guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }

    static func resolvedDirectory(_ path: String) -> String? {
        var isDirectory: ObjCBool = false
        guard let resolved = resolvedPath(path),
              FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return resolved
    }

    /// Compare a stored path against a directory already resolved by realpath.
    static func matchesDirectory(_ path: String, canonical: String) -> Bool {
        resolvedDirectory(path)?.utf8.elementsEqual(canonical.utf8) == true
    }

    static func contains(_ path: String, in root: String) -> Bool {
        root != "/" && (path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root + "/").utf8))
    }

    private static func refuse(_ message: String) -> FileHandle? {
        FileHandle.standardError.write(Data("check-output: \(message)\n".utf8))
        return nil
    }
}

// The writer already logs phase durations. Read only this export interval, after placement.
// The log does not identify the file, so a batch keeps the phase dictionaries unassigned.
struct FilmLabPerfWriterPhases: Sendable {
    private let store: LogStore?
    private let offsets: [URL: UInt64]

    init() {
        store = Log.store
        if let store {
            store.flush()
            offsets = Dictionary(uniqueKeysWithValues: LogStore.sessions(in: store.folder).map {
                let size = (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return ($0, UInt64(size))
            })
        } else { offsets = [:] }
    }

    func read() async -> [[String: Double]] {
        guard let store else { return [] }
        return await Task.detached(priority: .utility) { [offsets] in
            store.flush()
            var phases: [[String: Double]] = []
            for url in LogStore.sessions(in: store.folder).reversed() {
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? handle.close() }
                do {
                    try handle.seek(toOffset: offsets[url] ?? 0)
                    let data = try handle.readToEnd() ?? Data()
                    for line in data.split(separator: 10) {
                        guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                              row["msg"] as? String == "file encoded", let value = row["phases"] as? [String: Double] else { continue }
                        phases.append(value)
                    }
                } catch { continue }
            }
            return phases
        }.value
    }
}
