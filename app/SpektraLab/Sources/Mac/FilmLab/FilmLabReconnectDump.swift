import CryptoKit
import Foundation

extension FilmLabReconnect {
    nonisolated private static let dumpQueue = DispatchQueue(label: "filmlab.reconnect.dump", qos: .utility)

    /// Keep the same keys for photos with no adopted frame, edits or flag.
    @propertyWrapper private struct Nullable<Value: Encodable>: Encodable {
        var wrappedValue: Value?
        init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }
        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(wrappedValue)
        }
    }

    private struct Dump: Encodable {
        struct Variant: Encodable {
            @Nullable var uuid: String?
            @Nullable var frameUUID: UUID?
            let rating: Int
            @Nullable var flag: String?
            @Nullable var editHash: String?
            @Nullable var filmEdge: FilmEdgeSettings?
            let historyCount: Int
        }
        let imageUUID: String
        let variantUUIDs: [String]
        @Nullable var frameUUID: UUID?
        let path: String
        let offline: Bool
        let rating: Int
        @Nullable var flag: String?
        @Nullable var editHash: String?
        @Nullable var filmEdge: FilmEdgeSettings?
        let historyCount: Int
        let variants: [Variant]
    }

    func dumpSelected() async {
        guard let path = FilmLabCheckArgs.value("--filmlab-source-dump"), let store = FilmLabSourceStatus.shared.store,
              let source = store.selectedSource, source.isHelperBacked, let model = store.model else { return }
        dumpGeneration &+= 1
        let generation = dumpGeneration
        do {
            let h = try await store.handle(source)
            var q = LibraryQuery()
            q.full = true; q.checkFiles = false; q.includeTrashed = true
            q = try await store.visibleQuery(q, source: source.id, handle: h)
            let photos = try await store.reconnectImages(h, q)
            store.refreshFrameIndex()
            FilmLabFlags.shared.attach(store)
            var output: [Dump] = []
            for photo in photos {
                var variants: [Dump.Variant] = []
                let list: [LibraryVariant?] = photo.variants.isEmpty ? [nil] : photo.variants.map(Optional.some)
                for (i, variant) in list.enumerated() {
                    let cell = store.row(photo, variant: variant, number: i + 1, source: source, many: list.count > 1)
                    let id = cell.develop?.frameID
                    let frame = model.library.frame(id)
                    var count = 0
                    if let id { count = try await model.history.ask("source dump") { try await $0.listing(id)?.steps.count ?? 0 } }
                    let hash = try await Task.detached(priority: .utility) {
                        try frame.map {
                            let encoder = JSONEncoder()
                            encoder.outputFormatting = [.sortedKeys]
                            return SHA256.hash(data: try encoder.encode($0.edit)).map { String(format: "%02x", $0) }.joined()
                        }
                    }.value
                    variants.append(.init(uuid: variant?.uuid, frameUUID: id, rating: cell.rating, flag: FilmLabFlags.shared.flag(cell)?.rawValue,
                                          editHash: hash, filmEdge: frame?.edit.filmEdge, historyCount: count))
                }
                let first = variants[0]
                output.append(.init(imageUUID: photo.uuid, variantUUIDs: photo.variants.map(\.uuid), frameUUID: first.frameUUID,
                                    path: photo.path, offline: store.sourceStatus.isOffline(photo.url), rating: first.rating, flag: first.flag,
                                    editHash: first.editHash, filmEdge: first.filmEdge, historyCount: first.historyCount, variants: variants))
            }
            guard generation == dumpGeneration, store.selectedSourceID == source.id else { return }
            let snapshot = output
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                Self.dumpQueue.async {
                    done.resume(with: Result {
                        let encoder = JSONEncoder()
                        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                        try encoder.encode(snapshot).write(to: URL(fileURLWithPath: path, isDirectory: false), options: .atomic)
                    })
                }
            }
        } catch { Log.warn(.library, "source dump failed", ["error": error.localizedDescription]) }
    }
}
