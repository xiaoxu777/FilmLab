// Files move to the Trash only for what a receipt lists. No receipt (every older project) keeps everything;
// the UUID marker tells a lost receipt from a project that never had one, so a later import cannot adopt it.
import Foundation
import Darwin

struct FilmLabProjectDeleteManifest: Codable {
    let revision: String
    var folder: String
    var directoryID: String
    var copies: [String: String]? // nil for an in-place project; relative path -> identity at copy time

    static func resolved(_ url: URL) -> URL {
        guard let p = realpath(url.path, nil) else { return url.resolvingSymlinksInPath().standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    static func identity(_ url: URL) throws -> String {
        var s = stat()
        guard lstat(url.path, &s) == 0, s.st_ino != 0 else { throw CocoaError(.fileReadUnknown) }
        return "\(s.st_dev)/\(s.st_ino)/\(s.st_birthtimespec.tv_sec)/\(s.st_birthtimespec.tv_nsec)"
    }

    private static func receipt(_ id: UUID, _ support: URL) -> URL {
        support.appending(path: "MacLibrary/ProjectCopies/\(id.uuidString).json")
    }

    static func read(_ id: UUID, support: URL, defaults: UserDefaults = .standard) throws -> Self? {
        let marker = defaults.string(forKey: "filmlab.project.record.\(id)")
        do {
            let record = try JSONDecoder().decode(Self.self, from: Data(contentsOf: receipt(id, support)))
            guard record.revision == marker else { throw CocoaError(.fileReadCorruptFile) }
            return record
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile && marker == nil {
            return nil
        }
    }

    static func save(_ id: UUID, folder: URL, copies: [String: String]?, support: URL, defaults: UserDefaults = .standard) throws {
        let previous = Result { try read(id, support: support, defaults: defaults) }
        let revision = UUID().uuidString
        // A failed write must not authorize deletion with the previous receipt.
        defaults.set(revision, forKey: "filmlab.project.record.\(id)")
        let root = resolved(folder), directoryID = try identity(root)
        var record = Self(revision: revision, folder: root.path, directoryID: directoryID, copies: nil)
        switch previous {
        case .success(nil): record.copies = copies
        case .success(let old?):
            if old.folder == root.path, old.directoryID == directoryID, let known = old.copies, let copies {
                record.copies = known.merging(copies) { _, new in new }
            }
        case .failure: break // an import can continue; uncertain provenance stays in place
        }
        let url = receipt(id, support)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: url, options: .atomic)
    }
}
