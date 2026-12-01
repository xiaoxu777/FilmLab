import CryptoKit
import UIKit

/// Only camera pictures live here. Developed previews keep their existing frame identity.
actor FilmLabSourceThumbs {
    static let shared = FilmLabSourceThumbs()
    private lazy var directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: Bundle.main.bundleIdentifier ?? "com.spektralab.mac").appending(path: "SourceThumbs")
    private let limit = 300 * 1024 * 1024
    private var bytes: Int?

    private func file(_ url: URL) -> URL {
        let key = url.standardizedFileURL.path
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: hash + ".jpg")
    }

    func read(_ url: URL) -> UIImage? {
        let path = file(url)
        guard let data = try? Data(contentsOf: path), let image = UIImage(data: data) else { return nil }
        // Modification date is our explicit last-use clock even on noatime volumes.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.path)
        return image
    }

    func save(_ image: UIImage, for url: URL) {
        let fm = FileManager.default, target = file(url)
        guard !fm.fileExists(atPath: target.path) else { return }
        let size = image.size, edge = max(size.width, size.height)
        guard edge > 0 else { return }
        let ratio = min(1, 512 / edge)
        let box = CGSize(width: max(1, (size.width * ratio).rounded()), height: max(1, (size.height * ratio).rounded()))
        guard let thumb = image.preparingThumbnail(of: box), let jpeg = thumb.jpegData(compressionQuality: 0.8) else { return }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try jpeg.write(to: target, options: .atomic)
            if let bytes { self.bytes = bytes + jpeg.count }
            if bytes.map({ $0 > limit }) ?? true { trim() }
        } catch { Log.warn(.library, "source thumbnail not cached", ["error": error.localizedDescription]) }
    }

    /// The old JPEG may be the only picture of a soft-removed row after a partial move.
    func reconnect(_ moves: [(URL, URL)]) {
        let fm = FileManager.default
        for (old, new) in moves where old != new {
            let from = file(old), to = file(new)
            if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) { try? fm.copyItem(at: from, to: to) }
        }
        trim()
    }

    private func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let items = files.compactMap { url -> (URL, Int, Date)? in
            guard let v = try? url.resourceValues(forKeys: keys), let size = v.fileSize else { return nil }
            return (url, size, v.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        if total > limit {
            for (url, size, _) in items.sorted(by: { $0.2 < $1.2 }) {
                if (try? FileManager.default.removeItem(at: url)) != nil { total -= size }
                if total <= limit { break }
            }
        }
        bytes = total
    }

    /// Home can recover its chosen cover without enumerating an unplugged project.
    func rememberCover(_ image: UIImage, original: URL, source: UUID) {
        save(image, for: original)
        let marker = directory.appending(path: source.uuidString + ".cover")
        let value = Data(original.path.utf8), previous = try? Data(contentsOf: marker)
        guard previous != value, (try? value.write(to: marker, options: .atomic)) != nil else { return }
        if let bytes { self.bytes = bytes + value.count - (previous?.count ?? 0) }
        if bytes.map({ $0 > limit }) ?? true { trim() }
    }
    func cover(_ source: UUID) -> (url: URL, image: UIImage)? {
        guard let path = try? String(contentsOf: directory.appending(path: source.uuidString + ".cover"), encoding: .utf8) else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: false)
        return read(url).map { (url, $0) }
    }
}
