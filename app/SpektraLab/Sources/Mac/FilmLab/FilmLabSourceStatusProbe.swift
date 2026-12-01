import Darwin
import Foundation

/// Filesystem-free comparison on the UI thread. The probe supplies the second spelling for
/// symlinked roots, retained even when their target volume disappears.
enum FilmLabSourcePath {
    static func key(_ path: String) -> String {
        var value = (path as NSString).standardizingLexically
        for prefix in ["/private/var", "/private/tmp", "/private/etc"] where contains(value, in: prefix) {
            value.removeFirst("/private".count)
            break
        }
        return value.precomposedStringWithCanonicalMapping
    }

    static func contains(_ path: String, in root: String) -> Bool {
        path == root || (root == "/" ? path.hasPrefix("/") : path.hasPrefix(root + "/"))
    }

    /// Hash lookups by ancestor, independent of the number of catalog locations.
    static func matches(_ url: URL, roots: Set<String>) -> Bool {
        guard !roots.isEmpty else { return false }
        var path = key(url.path)
        while path != "/" {
            if roots.contains(path) { return true }
            guard let slash = path.lastIndex(of: "/") else { break }
            path.removeSubrange(slash...)
            if path.isEmpty { break }
        }
        return roots.contains("/")
    }

    static func volume(_ path: String) -> String? {
        let parts = path.split(separator: "/", maxSplits: 2)
        return parts.count >= 2 && parts[0] == "Volumes" ? String(parts[1]) : nil
    }
}

private extension NSString {
    var standardizingLexically: String {
        var parts: [Substring] = []
        for part in (self as String).split(separator: "/") {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() } }
            else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }
}

@MainActor
final class FilmLabSourceStatusProbe {
    struct Reading: Equatable {
        var online: Bool
        var mounted: Bool
        var resolved: String?
    }

    private struct Pending {
        var generation: Int
        var work: DispatchWorkItem
        var timeout: Task<Void, Never>
        var waiters: [(Reading?) -> Void]
    }

    private var lanes: [String: DispatchQueue] = [:]
    private var pending: [String: Pending] = [:]
    private var generation = 0

    /// Mount events invalidate even an in-flight stat. A blocked syscall can finish later
    /// on its serial lane, but it can neither publish nor hold up the five-second deadline.
    func invalidate() {
        for (path, probe) in Array(pending) { finish(path, probe.generation, nil) }
    }

    func read(_ path: String, resolved: String?, holdsPhotos: Bool, reply: @escaping (Reading?) -> Void) {
        if pending[path] != nil { pending[path]?.waiters.append(reply); return }
        generation &+= 1
        let ticket = generation
        let volume = FilmLabSourcePath.volume(resolved ?? path) ?? FilmLabSourcePath.volume(path)
        let lane = volume ?? "/"
        let queue = lanes[lane] ?? DispatchQueue(label: "filmlab.source.volume", qos: .utility)
        lanes[lane] = queue
        let work = DispatchWorkItem { [weak self] in
            let result = Self.inspect(path, volume: volume, holdsPhotos: holdsPhotos)
            Task { @MainActor in self?.finish(path, ticket, result) }
        }
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { self?.finish(path, ticket, nil) }
        }
        pending[path] = Pending(generation: ticket, work: work, timeout: timeout, waiters: [reply])
        queue.async(execute: work)
    }

    private func finish(_ path: String, _ ticket: Int, _ result: Reading?) {
        guard let request = pending[path], request.generation == ticket else { return }
        pending[path] = nil
        request.timeout.cancel()
        request.work.cancel()
        for reply in request.waiters { reply(result) }
    }

    private nonisolated static func inspect(_ path: String, volume: String?, holdsPhotos: Bool) -> Reading? {
        var info = stat()
        let rc = stat(path, &info)
        if rc != 0 && ![ENOENT, ENOTDIR, EACCES, EPERM, ENXIO].contains(errno) { return nil }
        let readable = rc == 0 && (info.st_mode & S_IFMT) == S_IFDIR && access(path, R_OK | X_OK) == 0
        if rc == 0 && (info.st_mode & S_IFMT) == S_IFDIR && !readable &&
            ![ENOENT, ENOTDIR, EACCES, EPERM, ENXIO].contains(errno) { return nil }
        // A folder that held photos and is now empty is a drive or folder gone, not photos deleted: a sync would hide them all.
        if readable, holdsPhotos {
            guard let dir = opendir(path) else { return nil }
            defer { closedir(dir) }
            var empty = true
            while empty, let entry = readdir(dir) {
                if entry.pointee.d_name.0 != CChar(UInt8(ascii: ".")) { empty = false }
            }
            if empty { return Reading(online: false, mounted: true, resolved: nil) }
        }
        let resolved = readable ? URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().path : nil
        let name = resolved.map { FilmLabSourcePath.volume($0) } ?? volume
        // MNT_NOWAIT reads the kernel mount table without waking a remote server. A stale
        // empty directory under /Volumes is not evidence that the original drive is back.
        var mounted = true
        if let name {
            var mounts: UnsafeMutablePointer<statfs>?
            let n = getmntinfo_r_np(&mounts, MNT_NOWAIT)
            guard n > 0, let mounts else { return nil }
            defer { free(mounts) }
            mounted = UnsafeBufferPointer(start: mounts, count: Int(n)).contains { entry in
                var path = entry.f_mntonname
                return withUnsafeBytes(of: &path) {
                    String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) == "/Volumes/" + name
                }
            }
        }
        return Reading(online: readable && mounted, mounted: mounted, resolved: resolved)
    }
}
