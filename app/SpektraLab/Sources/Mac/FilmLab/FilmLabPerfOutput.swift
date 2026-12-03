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
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let scratch = ["/private/tmp", NSTemporaryDirectory(), home + "/Library/Application Support/Claude/side-session-notes"]
        let roots = scratch.compactMap(resolvedDirectory) + [container].compactMap { $0 }
        guard roots.contains(where: { contains(directory, in: $0) }) else {
            return refuse("the output's parent directory is outside check scratch")
        }

        // The directory is canonical (realpath above); O_NOFOLLOW refuses a symlink put in place of the file itself.
        // (O_NOFOLLOW_ANY with O_NOFOLLOW made open fail with EINVAL here.)
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC
        let fd = Darwin.open(directory + "/" + name, flags, 0o644)
        guard fd >= 0 else { return refuse("could not create output: \(String(cString: strerror(errno)))") }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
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

    static func contains(_ path: String, in root: String) -> Bool {
        root != "/" && (path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root + "/").utf8))
    }

    private static func refuse(_ message: String) -> FileHandle? {
        FileHandle.standardError.write(Data("check-output: \(message)\n".utf8))
        return nil
    }
}
