import Foundation
import Observation

@MainActor @Observable
final class FilmLabSourceStatus {
    static let shared = FilmLabSourceStatus()

    struct Root: Codable, Equatable {
        var path: String
        var photoCount: Int
        var resolved: String?
        var online: Bool?
        var volumeMounted = true
        var key: String { FilmLabSourcePath.key(path) }
        var volumeName: String? { FilmLabSourcePath.volume(resolved ?? path) ?? FilmLabSourcePath.volume(path) }
        var reason: String { (!volumeMounted ? volumeName : nil) ?? (path as NSString).lastPathComponent }
    }
    private(set) var roots: [UUID: [Root]] = [:] { didSet { index = nil } }
    private struct Paths {
        var tracked = Set<String>(), offline = Set<String>(), online = Set<String>()
    }
    @ObservationIgnored private var index: Paths?
    private var paths: Paths {
        let snapshot = roots // register the observation even on a cache hit
        if let index { return index }
        var result = Paths()
        for list in snapshot.values {
            for root in list {
                let keys = [root.key, root.resolved].compactMap { $0 }
                result.tracked.formUnion(keys)
                if root.online == false { result.offline.formUnion(keys) }
                if root.online == true { result.online.formUnion(keys) }
            }
        }
        index = result
        return result
    }
    private(set) var justReconnected: String?
    private(set) var reconnectedSource: UUID?
    private(set) var pulse = 0
    private(set) var ready = false
    @ObservationIgnored weak var store: CatalogSourcesStore?
    @ObservationIgnored weak var library: FrameCatalog?
    @ObservationIgnored private let probe = FilmLabSourceStatusProbe()
    @ObservationIgnored private var lastActive = Date.distantPast
    @ObservationIgnored private var notice: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private let io = DispatchQueue(label: "filmlab.source.registry", qos: .utility)
    nonisolated private static let file = "MacLibrary/source-roots.json"
    private static let log = FilmLabCheckArgs.value("--filmlab-source-log")
    @ObservationIgnored private var logged: [UUID: [String: String]] = [:]

    var allOffline: [UUID: [Root]] { roots.mapValues { $0.filter { $0.online == false } }.filter { !$0.value.isEmpty } }
    func offlineRoots(_ source: MacSource) -> [Root] { roots[source.id]?.filter { $0.online == false } ?? [] }
    func isOffline(_ source: MacSource) -> Bool { roots[source.id]?.contains { $0.online == false } == true }
    func reasonName(_ source: MacSource) -> String { offlineRoots(source).first?.reason ?? source.name }

    private func contains(_ key: String, root: Root) -> Bool {
        FilmLabSourcePath.contains(key, in: root.key) || root.resolved.map { FilmLabSourcePath.contains(key, in: $0) } == true
    }
    func isOffline(_ url: URL?) -> Bool {
        guard let url else { return false }
        return FilmLabReconnectKept.shared.contains(url) || FilmLabSourcePath.matches(url, roots: paths.offline)
    }
    func availability(_ url: URL) -> Bool? {
        if isOffline(url) { return false }
        return FilmLabSourcePath.matches(url, roots: paths.online) ? true : nil
    }
    func isTracked(_ url: URL) -> Bool {
        FilmLabSourcePath.matches(url, roots: paths.tracked)
    }
    /// Photos left behind by a partial reconnect: still in the catalog, their files not found.
    func missingCount(_ id: UUID?) -> Int { id.flatMap { FilmLabReconnectKept.shared.bySource[$0]?.count } ?? 0 }
    func nudge() { pulse &+= 1 }

    func returned(_ id: UUID, name: String) {
        reconnectedSource = id
        justReconnected = name
        if FilmLabCheckArgs.value("--filmlab-source-dump") != nil { Task { await FilmLabReconnect.shared.dumpSelected() } }
        notice?.cancel()
        notice = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.justReconnected = nil }
        }
    }

    func start(store: CatalogSourcesStore, library: FrameCatalog?) async {
        self.store = store
        self.library = library
        try? await FilmLabReconnectKept.shared.load(store.sources.map(\.id))
        let kept = await Task.detached(priority: .utility) {
            let url = CatalogSourcesStore.root.appending(path: Self.file)
            return (try? JSONDecoder().decode([UUID: [Root]].self, from: Data(contentsOf: url))) ?? [:]
        }.value
        roots = kept.filter { id, _ in store.sources.contains { $0.id == id && $0.isHelperBacked } }
        for source in store.sources { track(source) }
        FilmLabReconnect.shared.checkLaunch()
        await checkAll("launch")
        library?.applySourceAvailability(self)
        ready = true
        Task { [weak library] in await library?.recheckLooseFiles() }
    }

    /// A folder project always tracks the directory FilmLab opened, regardless of how it landed.
    func track(_ source: MacSource, locations: [LibraryLocation]? = nil, watches: [String: Int] = [:]) {
        guard source.isHelperBacked else { return }
        var counts: [String: Int] = [:]
        if source.acceptsFolders {
            guard let locations else { return }
            let package = source.libraryPath.map(FilmLabSourcePath.key)
            let watched = watches.keys.filter { path in
                package.map { !FilmLabSourcePath.contains(FilmLabSourcePath.key(path), in: $0) } ?? true
            }
            for path in watched { counts[path] = watches[path] }
            for location in locations {
                guard location.base != "library", let path = location.path, path.hasPrefix("/"),
                      let count = location.imageCount, count > 0 else { continue }
                let key = FilmLabSourcePath.key(path)
                if let package, FilmLabSourcePath.contains(key, in: package) { continue }
                if !watched.contains(where: { FilmLabSourcePath.contains(key, in: FilmLabSourcePath.key($0)) }) {
                    counts[path, default: 0] += count
                }
            }
        } else if let path = source.path {
            counts[path] = source.imageCount ?? roots[source.id]?.first?.photoCount ?? 0
        }
        let previous = Dictionary(uniqueKeysWithValues: (roots[source.id] ?? []).map { ($0.path, $0) })
        let next = counts.keys.sorted().map { path in
            var root = previous[path] ?? Root(path: path, photoCount: 0)
            root.photoCount = counts[path] ?? 0
            return root
        }
        guard next != roots[source.id] else { return }
        roots[source.id] = next
        saveSoon()
        let added = next.filter { previous[$0.path] == nil }
        if ready, !added.isEmpty { Task { await check(added, "source") } }
    }

    func forget(_ id: UUID) { roots[id] = nil; saveSoon() }

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let snapshot = roots
            io.async {
                let url = CatalogSourcesStore.root.appending(path: Self.file)
                do {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
                } catch { Log.warn(.library, "source roots not saved", ["error": error.localizedDescription]) }
            }
        }
    }

    func active() async {
        guard Date().timeIntervalSince(lastActive) >= 2 else { return }
        lastActive = Date()
        await checkAll("active")
    }
    func volumesChanged() async { probe.invalidate(); await checkAll("volume") }
    private func checkAll(_ trigger: String) async { _ = await check(roots.values.flatMap { $0 }, trigger) }
    func maySync(_ source: MacSource) async -> Bool {
        // A first-time catalog needs a successful locations.list before any sweeping sync.
        guard let list = roots[source.id] else { return false }
        let safe = await check(list, "sync")
        return safe && roots[source.id]?.map(\.path) == list.map(\.path) && !isOffline(source)
    }
    @ObservationIgnored private var lastFailureProbe: [String: Date] = [:]
    @discardableResult func readFailed(_ url: URL, trigger: String) async -> Bool {
        let key = FilmLabSourcePath.key(url.path)
        let matches = roots.values.flatMap { $0 }.filter { contains(key, root: $0) }
        // Nested helper locations are independent roots. Only probe the closest containing one.
        if let root = matches.max(by: { matchedLength($0, key) < matchedLength($1, key) }) {
            if Date().timeIntervalSince(lastFailureProbe[root.path] ?? .distantPast) >= 0.5 {
                _ = await check([root], trigger)
                lastFailureProbe[root.path] = Date()
            }
        }
        return isOffline(url)
    }
    private func matchedLength(_ root: Root, _ key: String) -> Int {
        [root.key, root.resolved].compactMap { $0 }.filter { FilmLabSourcePath.contains(key, in: $0) }.map(\.count).max() ?? 0
    }

    func check(_ list: [Root], _ trigger: String) async -> Bool {
        let unique = Dictionary(list.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        guard !unique.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            var left = unique.count, safe = true
            for root in unique.values {
                probe.read(root.path, resolved: root.resolved, holdsPhotos: root.photoCount > 0) { [weak self] result in
                    self?.apply(result, path: root.path, trigger: trigger)
                    if result?.online != true { safe = false }
                    left -= 1
                    if left == 0 { continuation.resume(returning: safe) }
                }
            }
        }
    }

    @ObservationIgnored private var reconcile: Task<Void, Never>?
    private func reconcileSoon() {
        guard reconcile == nil else { return }
        reconcile = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard let self else { return }
            reconcile = nil
            library?.applySourceAvailability(self)
        }
    }

    func reconciled() async { await reconcile?.value }

    private func record(_ reading: FilmLabSourceStatusProbe.Reading?, source: UUID, path: String, trigger: String) {
        guard let log = Self.log else { return }
        let state = reading.map { $0.online ? "connected" : "offline" } ?? "unknown"
        guard logged[source]?[path] != state else { return }
        logged[source, default: [:]][path] = state
        let line = "\(Date().timeIntervalSince1970)\t\(source)\t\(path)\t\(state)\t\(trigger)\n"
        io.async {
            let url = URL(fileURLWithPath: log)
            if !FileManager.default.fileExists(atPath: log) { FileManager.default.createFile(atPath: log, contents: nil) }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    private func apply(_ result: FilmLabSourceStatusProbe.Reading?, path: String, trigger: String) {
        for (id, list) in roots {
            guard let i = list.firstIndex(where: { $0.path == path }) else { continue }
            record(result, source: id, path: path, trigger: trigger)
            guard let result else { continue }
            let old = list[i]
            var root = old
            root.online = result.online
            root.volumeMounted = result.mounted
            if let resolved = result.resolved { root.resolved = FilmLabSourcePath.key(resolved) }
            guard root != old else { continue }
            roots[id]?[i] = root
            reconcileSoon()
            saveSoon()
            if old.online != root.online || old.volumeMounted != root.volumeMounted {
                if old.online == false && result.online {
                    returned(id, name: old.reason)
                    store?.sourceAvailabilityChanged(id, root: root)
                } else if !result.online {
                    if reconnectedSource == id { notice?.cancel(); justReconnected = nil }
                    store?.sourceAvailabilityChanged(id, root: root)
                }
            }
        }
    }
}
