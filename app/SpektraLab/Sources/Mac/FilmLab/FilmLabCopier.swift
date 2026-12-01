//  FilmLabCopier.swift — the import's file work, apart from the app so `tools/filmlab_copy_check.swift` runs it as it is.

import Foundation

enum FilmLabCopier {
    /// The photographs an import copies and a project's cover is found among.
    static let pictureExtensions: Set<String> = ["3fr", "fff", "dng", "jpg", "jpeg", "tif", "tiff", "png", "heic", "heif",
                                                  "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "iiq"]

    enum Outcome: Sendable, Equatable { case copied, skipped, failed(String) }

    static func pictures(under root: URL, stopped: () -> Bool = { false }) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [URL] = []
        for case let url as URL in walk {
            if stopped() { break }
            if pictureExtensions.contains(url.pathExtension.lowercased()) { out.append(url) }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    struct Size: Equatable {
        var photos = 0
        var bytes: Int64 = 0
    }

    /// The sheet needs metadata only. Walk on the generic executor, including subfolders
    /// once when a folder and some of its contents were both selected.
    static func measure(_ items: [URL], folders: Set<URL>) async throws -> Size {
        var size = Size()
        var seen: Set<String> = []
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        func count(_ url: URL) throws {
            guard pictureExtensions.contains(url.pathExtension.lowercased()),
                  seen.insert(url.standardizedFileURL.path).inserted else { return }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true else { return }
            guard let bytes = values.fileSize else { throw CocoaError(.fileReadUnknown) }
            size.photos += 1
            size.bytes += Int64(bytes)
        }

        for item in items {
            try Task.checkCancellation()
            if folders.contains(item) {
                var failure: Error?
                guard let walk = FileManager.default.enumerator(at: item, includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                        failure = error
                        return false
                    }) else { throw CocoaError(.fileReadUnknown) }
                for case let url as URL in walk {
                    try Task.checkCancellation()
                    try count(url)
                }
                if let failure { throw failure }
            } else {
                try count(item)
            }
        }
        return size
    }

    /// Install a completed file without overwriting a name acquired by another importer.
    /// Staging beside the destination keeps the final move on the same volume.
    static func install(_ file: URL, at destination: URL) throws {
        let fm = FileManager.default
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".filmlab-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let pending = stage.appendingPathComponent("photo", isDirectory: false)
        try fm.copyItem(at: file, to: pending)
        try fm.moveItem(at: pending, to: destination)
    }

    /// One sequential copy job owns this cursor. A thousand loose files from
    /// different folders can all be called IMG_0001.jpg. Probe each suffix once.
    final class Names {
        private var next: [URL: Int] = [:]
        private var matches: [URL: [Int: URL]] = [:]

        func put(_ file: URL, at wanted: URL, skipSameSize: Bool) throws -> (url: URL, copied: Bool) {
            let fm = FileManager.default
            let folder = wanted.deletingLastPathComponent()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let size = skipSameSize ? try fm.attributesOfItem(atPath: file.path)[.size] as? Int : nil
            if let size, let match = matches[wanted]?[size],
               (try? fm.attributesOfItem(atPath: match.path)[.size] as? Int) == size {
                return (match, false)
            }
            let stem = wanted.deletingPathExtension().lastPathComponent, ext = wanted.pathExtension
            var index = next[wanted, default: 0]
            while true {
                let suffix = skipSameSize ? " \(index + 1)" : "_\(index)"
                let name = stem + suffix + (ext.isEmpty ? "" : "." + ext)
                let target = index == 0 ? wanted : folder.appendingPathComponent(name, isDirectory: false)
                if !fm.fileExists(atPath: target.path) {
                    try FilmLabCopier.install(file, at: target)
                    if let size { matches[wanted, default: [:]][size] = target }
                    next[wanted] = index + 1
                    return (target, true)
                }
                index += 1
                if let size, let there = try? fm.attributesOfItem(atPath: target.path)[.size] as? Int {
                    matches[wanted, default: [:]][there] = target
                    if there == size {
                        next[wanted] = index
                        return (target, false)
                    }
                }
            }
        }
    }

    static func copyOne(_ file: URL, to wanted: URL, names: Names = Names()) -> Outcome {
        do { return try names.put(file, at: wanted, skipSameSize: true).copied ? .copied : .skipped }
        catch { return .failed(error.localizedDescription) }
    }

    static func copyJobs(_ jobs: [(URL, URL)], stopped: () -> Bool, installed: (URL) -> Void = { _ in }, completed: (Bool) -> Void)
        -> (copied: Int, skipped: Int, failure: String?) {
        let names = Names()
        var copied = 0, skipped = 0
        for (file, dest) in jobs {
            if stopped() { break }
            do {
                let result = try names.put(file, at: dest, skipSameSize: true)
                if result.copied {
                    copied += 1
                    installed(result.url)
                } else { skipped += 1 }
                completed(result.copied)
            } catch { return (copied, skipped, error.localizedDescription) }
        }
        return (copied, skipped, nil)
    }
}
